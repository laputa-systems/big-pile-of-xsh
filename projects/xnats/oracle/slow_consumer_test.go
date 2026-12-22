package oracle

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/nats-io/nats.go"
)

// Every check in this file runs against the pinned nats-server and against the
// XSH broker with the same limits, and expects the same result from both.

const slowPayload = 64 * 1024

type brokerProcess struct {
	port   int
	pid    int
	stderr string
}

func (b brokerProcess) url() string { return fmt.Sprintf("nats://127.0.0.1:%d", b.port) }

func (b brokerProcess) log(t testing.TB) string {
	t.Helper()
	text, err := os.ReadFile(b.stderr)
	if err != nil {
		t.Fatal(err)
	}
	return string(text)
}

// referenceServer returns the pinned nats-server. NATS_SERVER names one that is
// built already. The digest has to match the lock in either case.
func referenceServer(t testing.TB) string {
	t.Helper()
	raw, err := os.ReadFile("../reference.lock.json")
	if err != nil {
		t.Fatal(err)
	}
	var lock struct {
		References []struct {
			Name   string
			Digest string `json:"observed_binary_sha256"`
			Linux  struct {
				Binaries map[string]struct{ Sha256 string }
			} `json:"linux_build"`
		}
	}
	if err := json.Unmarshal(raw, &lock); err != nil {
		t.Fatal(err)
	}
	server := lock.References[0]
	want := server.Digest
	if runtime.GOOS == "linux" {
		arch := map[string]string{"amd64": "x86_64", "arm64": "aarch64"}[runtime.GOARCH]
		want = server.Linux.Binaries[arch+"-unknown-linux-gnu"].Sha256
	}
	binary := os.Getenv("NATS_SERVER")
	if binary == "" && runtime.GOOS == "darwin" {
		home, err := os.UserHomeDir()
		if err != nil {
			t.Fatal(err)
		}
		binary = filepath.Join(home, "go/bin/nats-server")
	}
	if binary == "" {
		binary = filepath.Join(t.TempDir(), "nats-server")
		build := exec.Command("go", "build", "-trimpath", "-buildvcs=false", "-o", binary, "github.com/nats-io/nats-server/v2")
		build.Dir = "server"
		build.Env = append(os.Environ(), "CGO_ENABLED=0")
		if out, err := build.CombinedOutput(); err != nil {
			t.Fatalf("building nats-server: %v\n%s", err, out)
		}
	}
	data, err := os.ReadFile(binary)
	if err != nil {
		t.Fatal(err)
	}
	sum := sha256.Sum256(data)
	if server.Name != "nats-server" || want == "" || hex.EncodeToString(sum[:]) != want {
		t.Fatalf("%s is not the pinned nats-server", binary)
	}
	return binary
}

func startBroker(t testing.TB, reference string, maxPending int, deadline time.Duration) brokerProcess {
	t.Helper()
	dir := t.TempDir()
	broker := brokerProcess{stderr: filepath.Join(dir, "stderr")}
	stderr, err := os.Create(broker.stderr)
	if err != nil {
		t.Fatal(err)
	}
	defer stderr.Close()
	ctx, cancel := context.WithTimeout(t.Context(), time.Minute)
	var cmd *exec.Cmd
	if reference != "" {
		config := filepath.Join(dir, "nats.conf")
		text := fmt.Sprintf("max_pending: %d\nwrite_deadline: \"%s\"\n", maxPending, deadline)
		if err := os.WriteFile(config, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
		cmd = exec.CommandContext(ctx, reference, "-c", config, "-a", "127.0.0.1", "-p", "-1")
	} else {
		source := os.Getenv("XNATS_SOURCE")
		if source == "" {
			source = "../src/server.xsh"
		}
		args := []string{source, "serve", "127.0.0.1", "0"}
		if os.Getenv("XNATS_NO_LIMITS") == "" {
			args = append(args, fmt.Sprintf("--max-pending=%d", maxPending), fmt.Sprintf("--write-deadline-ms=%d", deadline.Milliseconds()))
		}
		cmd = exec.CommandContext(ctx, "xsh", args...)
	}
	cmd.Stderr = stderr
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		cancel()
		_ = cmd.Wait()
	})
	broker.pid = cmd.Process.Pid
	if reference == "" {
		if _, err := fmt.Fscanf(bufio.NewReader(stdout), "READY %d\n", &broker.port); err != nil {
			t.Fatal(err)
		}
		return broker
	}
	listening := regexp.MustCompile(`client connections on 127\.0\.0\.1:(\d+)`)
	for range 500 {
		if found := listening.FindStringSubmatch(broker.log(t)); found != nil {
			fmt.Sscan(found[1], &broker.port)
			return broker
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("nats-server did not start:\n%s", broker.log(t))
	return broker
}

func onBothBrokers(t *testing.T, maxPending int, deadline time.Duration, check func(*testing.T, brokerProcess)) {
	reference := referenceServer(t)
	t.Run("nats-server", func(t *testing.T) { check(t, startBroker(t, reference, maxPending, deadline)) })
	t.Run("xnats", func(t *testing.T) { check(t, startBroker(t, "", maxPending, deadline)) })
}

func connect(t testing.TB, broker brokerProcess) *nats.Conn {
	t.Helper()
	c, err := nats.Connect(broker.url(), nats.NoReconnect())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(c.Close)
	return c
}

// stalledPeer subscribes to "load.>" on a raw socket and then does not read.
func stalledPeer(t testing.TB, broker brokerProcess) (net.Conn, *bufio.Reader) {
	t.Helper()
	conn, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", broker.port), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	if err := conn.(*net.TCPConn).SetReadBuffer(256 * 1024); err != nil {
		t.Fatal(err)
	}
	reader := bufio.NewReader(conn)
	if line, err := reader.ReadString('\n'); err != nil || !strings.HasPrefix(line, "INFO ") {
		t.Fatalf("unexpected greeting %q: %v", line, err)
	}
	if _, err := io.WriteString(conn, "CONNECT {\"verbose\":false}\r\nSUB load.> 1\r\nPING\r\n"); err != nil {
		t.Fatal(err)
	}
	if line, err := reader.ReadString('\n'); err != nil || line != "PONG\r\n" {
		t.Fatalf("subscription barrier %q: %v", line, err)
	}
	return conn, reader
}

func loadPayload(index int) []byte {
	data := bytes.Repeat([]byte{byte(index), byte(index >> 8), 0xff}, slowPayload/3+1)[:slowPayload]
	binary.LittleEndian.PutUint32(data, uint32(index))
	return data
}

// loadStream is the exact byte stream a "load.>" subscriber gets for messages 0 to count-1.
func loadStream(count int) []byte {
	var stream bytes.Buffer
	for i := range count {
		fmt.Fprintf(&stream, "MSG load.x 1 %d\r\n", slowPayload)
		stream.Write(loadPayload(i))
		stream.WriteString("\r\n")
	}
	return stream.Bytes()
}

// drain reads until the broker closes the connection. A reset counts as a close.
func drain(t *testing.T, conn net.Conn, reader *bufio.Reader) []byte {
	t.Helper()
	if err := conn.SetReadDeadline(time.Now().Add(10 * time.Second)); err != nil {
		t.Fatal(err)
	}
	got, err := io.ReadAll(reader)
	if timeout, ok := err.(net.Error); ok && timeout.Timeout() {
		t.Fatalf("the slow consumer is still connected after %d bytes", len(got))
	}
	return got
}

type arrival struct {
	index int
	at    time.Time
}

// collector checks each payload and records when it arrived.
func collector(t *testing.T, broker brokerProcess, queue string) (chan arrival, *nats.Conn) {
	t.Helper()
	c := connect(t, broker)
	got := make(chan arrival, 4096)
	receive := func(msg *nats.Msg) {
		now := time.Now()
		index := int(binary.LittleEndian.Uint32(msg.Data))
		if msg.Subject != "load.x" || !bytes.Equal(msg.Data, loadPayload(index)) {
			t.Errorf("wrong message %d on %s", index, msg.Subject)
		}
		got <- arrival{index, now}
	}
	var err error
	if queue == "" {
		_, err = c.Subscribe("load.x", receive)
	} else {
		_, err = c.QueueSubscribe("load.*", queue, receive)
	}
	if err != nil {
		t.Fatal(err)
	}
	if err := c.FlushTimeout(time.Second); err != nil {
		t.Fatal(err)
	}
	return got, c
}

func take(t *testing.T, from chan arrival) arrival {
	t.Helper()
	select {
	case a := <-from:
		return a
	case <-time.After(5 * time.Second):
		t.Fatal("a healthy subscriber missed a message")
		return arrival{}
	}
}

func TestHealthyPeersWhileOneIsStalled(t *testing.T) {
	const messages, maxPending, pace = 320, 4 << 20, 6 * time.Millisecond
	onBothBrokers(t, maxPending, 10*time.Second, func(t *testing.T, broker brokerProcess) {
		plain, _ := collector(t, broker, "")
		first, _ := collector(t, broker, "workers")
		second, _ := collector(t, broker, "workers")
		publisher := connect(t, broker)
		run := func(from int) (latencies []time.Duration) {
			sent := make([]time.Time, messages)
			// Each message has a fixed due time, and latency counts from it. A publisher
			// that waited for the broker would hide a stall between two messages.
			start := time.Now()
			for i := range messages {
				sent[i] = start.Add(time.Duration(i) * pace)
				time.Sleep(time.Until(sent[i]))
				if err := publisher.Publish("load.x", loadPayload(from+i)); err != nil {
					t.Fatal(err)
				}
			}
			if err := publisher.FlushTimeout(5 * time.Second); err != nil {
				t.Fatal(err)
			}
			for i := range messages {
				got := take(t, plain)
				if got.index != from+i {
					t.Fatalf("plain subscriber got %d, want %d", got.index, from+i)
				}
				latencies = append(latencies, got.at.Sub(sent[i]))
			}
			seen := make([]int, messages)
			last := []int{-1, -1}
			for range messages {
				var got arrival
				member := 0
				select {
				case got = <-first:
				case got = <-second:
					member = 1
				case <-time.After(5 * time.Second):
					t.Fatal("the queue group missed a message")
				}
				if got.index <= last[member] {
					t.Fatalf("queue member %d got %d after %d", member, got.index, last[member])
				}
				last[member] = got.index
				seen[got.index-from]++
				latencies = append(latencies, got.at.Sub(sent[got.index-from]))
			}
			for i, count := range seen {
				if count != 1 {
					t.Fatalf("the queue group got message %d %d times", from+i, count)
				}
			}
			slices.Sort(latencies)
			return latencies
		}
		report := func(name string, sorted []time.Duration) {
			t.Logf("%s: p50 %v, p99 %v, max %v", name, sorted[len(sorted)/2], sorted[len(sorted)*99/100], sorted[len(sorted)-1])
		}
		report("no stalled peer", run(messages))
		stalled, reader := stalledPeer(t, broker)
		during := run(0)
		report("one stalled peer", during)
		if worst := during[len(during)-1]; worst > 500*time.Millisecond {
			t.Errorf("a stalled peer delayed a healthy one by %v", worst)
		}
		got := drain(t, stalled, reader)
		want := loadStream(messages)
		if len(got) == 0 || len(got) >= len(want) || !bytes.Equal(got, want[:len(got)]) {
			t.Fatalf("the slow consumer got %d bytes that are not a proper prefix of %d", len(got), len(want))
		}
		t.Logf("slow consumer: %d of %d bytes, then closed", len(got), len(want))
		if text := strings.ToLower(broker.log(t)); strings.Count(text, "slow consumer") != 1 {
			t.Errorf("want one slow consumer report:\n%s", text)
		}
		for _, extra := range []chan arrival{plain, first, second} {
			if len(extra) != 0 {
				t.Errorf("%d extra deliveries", len(extra))
			}
		}
	})
}

// A peer that stalls below its limit has to get every byte once it reads again,
// which includes the rest of any frame the socket took only in part.
func TestStalledPeerThatReadsAgain(t *testing.T) {
	const messages = 256
	onBothBrokers(t, 32<<20, 10*time.Second, func(t *testing.T, broker brokerProcess) {
		stalled, reader := stalledPeer(t, broker)
		publisher := connect(t, broker)
		for i := range messages {
			if err := publisher.Publish("load.x", loadPayload(i)); err != nil {
				t.Fatal(err)
			}
		}
		if err := publisher.FlushTimeout(5 * time.Second); err != nil {
			t.Fatal(err)
		}
		if err := stalled.SetDeadline(time.Now().Add(10 * time.Second)); err != nil {
			t.Fatal(err)
		}
		want := append(loadStream(messages), "PONG\r\n"...)
		if _, err := io.WriteString(stalled, "PING\r\n"); err != nil {
			t.Fatal(err)
		}
		got := make([]byte, len(want))
		if n, err := io.ReadFull(reader, got); err != nil || !bytes.Equal(got, want) {
			t.Fatalf("got %d of %d bytes, equal %v: %v", n, len(want), bytes.Equal(got[:n], want[:n]), err)
		}
		t.Logf("%d bytes in order", len(got))
	})
}

func TestWriteDeadline(t *testing.T) {
	const messages = 256
	onBothBrokers(t, 32<<20, time.Second, func(t *testing.T, broker brokerProcess) {
		stalled, reader := stalledPeer(t, broker)
		publisher := connect(t, broker)
		for i := range messages {
			if err := publisher.Publish("load.x", loadPayload(i)); err != nil {
				t.Fatal(err)
			}
		}
		if err := publisher.FlushTimeout(5 * time.Second); err != nil {
			t.Fatal(err)
		}
		start := time.Now()
		for !strings.Contains(strings.ToLower(broker.log(t)), "slow consumer") {
			if time.Since(start) > 5*time.Second {
				t.Fatal("no slow consumer after the write deadline")
			}
			time.Sleep(20 * time.Millisecond)
		}
		t.Logf("dropped %v after the last publication", time.Since(start).Round(10*time.Millisecond))
		got := drain(t, stalled, reader)
		want := loadStream(messages)
		if len(got) == 0 || len(got) >= len(want) || !bytes.Equal(got, want[:len(got)]) {
			t.Fatalf("the slow consumer got %d bytes that are not a proper prefix of %d", len(got), len(want))
		}
	})
}

// BenchmarkStalledPeer publishes 1 KiB messages to one healthy subscriber, with
// and without a stalled peer whose queue grows all the while. The rate of the
// last quarter against the first shows what a long queue costs.
func BenchmarkStalledPeer(b *testing.B) {
	const messages, batch = 16384, 256
	reference := referenceServer(b)
	for _, name := range []string{"nats-server", "xnats"} {
		for _, stalls := range []bool{false, true} {
			b.Run(fmt.Sprintf("%s/stalled=%v", name, stalls), func(b *testing.B) {
				if b.N != 1 {
					b.Fatal("each sample starts one broker, use -benchtime=1x")
				}
				binary := ""
				if name == "nats-server" {
					binary = reference
				}
				broker := startBroker(b, binary, 64<<20, 30*time.Second)
				if stalls {
					stalledPeer(b, broker)
				}
				c := connect(b, broker)
				sub, err := c.SubscribeSync("load.x")
				if err != nil {
					b.Fatal(err)
				}
				payload := make([]byte, 1024)
				var quarters [4]time.Duration
				b.ResetTimer()
				for i := 0; i < messages; i += batch {
					start := time.Now()
					for range batch {
						if err := c.Publish("load.x", payload); err != nil {
							b.Fatal(err)
						}
					}
					if err := c.FlushTimeout(20 * time.Second); err != nil {
						b.Fatal(err)
					}
					quarters[i*4/messages] += time.Since(start)
				}
				b.StopTimer()
				if n, _, err := sub.Pending(); err != nil || n != messages {
					b.Fatalf("%d deliveries, error %v", n, err)
				}
				b.ReportMetric(messages/4/quarters[0].Seconds(), "first-msg/s")
				b.ReportMetric(messages/4/quarters[3].Seconds(), "last-msg/s")
			})
		}
	}
}
