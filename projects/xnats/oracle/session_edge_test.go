package oracle

import (
	"bufio"
	"bytes"
	"context"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/nats-io/nats.go"
)

// The events that a review found wrong in src/session.xsh, given to nats.go and
// to the XSH client.

// answers runs the commands and returns what each gave.
func answers(t *testing.T, c client, commands ...string) []string {
	t.Helper()
	var all []string
	for _, command := range commands {
		all = append(all, command+": "+c.do(t, command))
	}
	return all
}

// alike runs one scenario on each client and compares the answers.
func alike(t *testing.T, scenario func(t *testing.T, open opener) []string) []string {
	t.Helper()
	var all [][]string
	for _, open := range openers {
		all = append(all, scenario(t, open))
	}
	if !slices.Equal(all[0], all[1]) {
		t.Errorf("nats.go %.2000q\nxsh     %.2000q", all[0], all[1])
	}
	return all[0]
}

// startReference runs nats-server with a configuration file.
func startReference(t *testing.T, configuration string) int {
	t.Helper()
	file := filepath.Join(t.TempDir(), "server.conf")
	if err := os.WriteFile(file, []byte(configuration), 0o600); err != nil {
		t.Fatal(err)
	}
	port := freePort(t)
	ctx, cancel := context.WithCancel(t.Context())
	cmd := exec.CommandContext(ctx, referenceServer(t), "-a", "127.0.0.1", "-p", fmt.Sprint(port), "-c", file)
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		cancel()
		_ = cmd.Wait()
	})
	for range 200 {
		if conn, err := net.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", port)); err == nil {
			conn.Close()
			return port
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("nats-server did not start")
	return 0
}

// The server says in INFO how large a message may be. A publish above that is
// refused, and what other clients send up to it arrives.
func TestMaxPayload(t *testing.T) {
	for _, limit := range []int{1000, 4000000} {
		t.Run(fmt.Sprint(limit), func(t *testing.T) {
			port := startReference(t, fmt.Sprintf("max_payload: %d", limit))
			large := bytes.Repeat([]byte("large\r\n"), limit/7)
			got := alike(t, func(t *testing.T, open opener) []string {
				c := open.open(t, port, 100, 5, 8<<20)
				all := answers(t, c, "sub a", "flush 2000")
				other, err := nats.Connect(fmt.Sprintf("nats://127.0.0.1:%d", port))
				if err != nil {
					t.Fatal(err)
				}
				defer other.Close()
				other.Publish("a", large)
				other.Publish("a", []byte("after"))
				if err := other.Flush(); err != nil {
					t.Fatal(err)
				}
				return append(all, answers(t, c, "next 3000", "next 3000", fmt.Sprintf("fill b %d", limit),
					fmt.Sprintf("fill b %d", limit+1), "flush 3000", "pub a end", "next 3000")...)
			})
			if want := fmt.Sprintf("next 3000: MSG 1 a - - %x", large); got[2] != want ||
				!strings.HasSuffix(got[5], "error maximum payload exceeded") || got[6] != "flush 3000: ok" {
				t.Errorf("%.300q", got)
			}
		})
	}
}

// A later INFO replaces the limit.
func TestInfoChanges(t *testing.T) {
	alike(t, func(t *testing.T, open opener) []string {
		s := newScriptedServer(t)
		c, conn, reader := dial(t, s, open, 100, 5, 1000)
		all := answers(t, c, "sub a", "fill a 11")
		fmt.Fprint(conn, "INFO {\"server_id\":\"x\",\"version\":\"2.0.0\",\"proto\":1,\"headers\":false,\"max_payload\":10}\r\nMSG a 1 1\r\nx\r\n")
		all = append(all, answers(t, c, "next 2000", "fill a 11", "fill a 10", "hpub a x K v")...)
		go io.Copy(io.Discard, reader)
		return all
	})
}

// A listener that accepts and says nothing holds an attempt for two seconds, so
// that the third connection comes about four seconds after the second.
func TestSilentServer(t *testing.T) {
	for _, open := range openers {
		t.Run(open.name, func(t *testing.T) {
			t.Parallel()
			s := newScriptedServer(t)
			c, conn, _ := dial(t, s, open, 100, 9, 1000)
			var came []time.Time
			done := make(chan bool)
			go func() {
				defer close(done)
				for range 3 {
					s.listener.(*net.TCPListener).SetDeadline(time.Now().Add(20 * time.Second))
					silent, err := s.listener.Accept()
					if err != nil {
						return
					}
					defer silent.Close()
					came = append(came, time.Now())
				}
			}()
			conn.Close()
			for range 3 {
				c.do(t, "next 2500")
			}
			<-done
			if len(came) != 3 {
				t.Fatalf("%d attempts", len(came))
			}
			if took := came[2].Sub(came[0]); took < 4*time.Second || took > 6500*time.Millisecond {
				t.Errorf("two attempts took %v", took)
			}
		})
	}
}

// The second connection dies while it is given the buffer. Nobody can tell what
// the server had of it, so nats.go does not send it to the third.
func TestBufferIsSentOnce(t *testing.T) {
	alike(t, func(t *testing.T, open opener) []string {
		s := newScriptedServer(t)
		c, conn, _ := dial(t, s, open, 300, 10, 8<<20)
		conn.Close()
		all := answers(t, c, "next 100", "pub small first")
		for range 7 {
			all = append(all, answers(t, c, "fill big 1000000")...)
		}
		type third struct {
			conn   net.Conn
			reader *bufio.Reader
		}
		next := make(chan third, 1)
		go func() {
			second, reader := s.accept(t)
			readUntil(t, reader, "first")
			second.(*net.TCPConn).SetLinger(0)
			second.Close()
			conn, reader := s.accept(t)
			next <- third{conn, reader}
		}()
		all = append(all, answers(t, c, "next 2500")...)
		again := <-next
		go func() {
			time.Sleep(200 * time.Millisecond)
			fmt.Fprint(again.conn, "PONG\r\nPONG\r\n")
		}()
		all = append(all, answers(t, c, "pub small second")...)
		return append(all, readUntil(t, again.reader, "second")...)
	})
}

// The server reads a message and closes before it answers the PING.
func TestFlushOfALostMessage(t *testing.T) {
	got := alike(t, func(t *testing.T, open opener) []string {
		s := newScriptedServer(t)
		c, conn, reader := dial(t, s, open, 100, 10, 8<<20)
		done := make(chan []string, 1)
		go func() {
			for {
				if line, err := reader.ReadString('\n'); err != nil || line == "PING\r\n" {
					break
				}
			}
			conn.Close()
			second, reader := s.accept(t)
			var lines []string
			for {
				line, err := reader.ReadString('\n')
				if err != nil {
					break
				}
				if line == "PING\r\n" {
					fmt.Fprint(second, "PONG\r\n")
					continue
				}
				lines = append(lines, line)
				if line == "kept\r\n" {
					break
				}
			}
			done <- lines
		}()
		all := answers(t, c, "pub a lost", "flush 3000", "pub a kept", "next 500")
		return append(all, <-done...)
	})
	if got[1] != "flush 3000: late" {
		t.Errorf("%q", got)
	}
}

// A request that is refused leaves the client as it was, also when it is the
// first and a message is waiting to be read.
func TestRefusedRequest(t *testing.T) {
	port := startReference(t, "max_payload: 100")
	alike(t, func(t *testing.T, open opener) []string {
		c := open.open(t, port, 100, 5, 1000)
		all := answers(t, c, "sub a", "flush 2000", "pub a one")
		time.Sleep(200 * time.Millisecond)
		for _, command := range []string{"request  x 100", "request a " + strings.Repeat("x", 101) + " 100"} {
			// nats.go names itself in what it gives for a request.
			all = append(all, strings.Replace(c.do(t, command), "nats: ", "error ", 1))
		}
		return append(all, answers(t, c, "sub b", "pub b two", "next 2000", "next 2000", "next 50")...)
	})
}

// The end of the connection waits behind more than one read. What is published
// then goes to the next connection.
func TestEndBehindUnread(t *testing.T) {
	alike(t, func(t *testing.T, open opener) []string {
		s := newScriptedServer(t)
		c, conn, reader := dial(t, s, open, 300, 10, 8<<20)
		all := answers(t, c, "sub a")
		reader.ReadString('\n')
		fmt.Fprintf(conn, "MSG a 1 500000\r\n%s\r\n", strings.Repeat("y", 500000))
		conn.Close()
		time.Sleep(100 * time.Millisecond)
		done := make(chan []string, 1)
		go func() {
			_, reader := s.accept(t)
			done <- readUntil(t, reader, "two")
		}()
		all = append(all, answers(t, c, "pub a one", "pub a two", "next 1000", "next 1000")...)
		return append(all, <-done...)
	})
}

// Waiting for something else keeps every message, in order, and the work for
// each does not grow with their number.
func TestManyKept(t *testing.T) {
	port := startReference(t, "")
	c := openXsh(t, port, 100, 5, 1000)
	answers(t, c, "sub a", "flush 2000")
	other, err := nats.Connect(fmt.Sprintf("nats://127.0.0.1:%d", port))
	if err != nil {
		t.Fatal(err)
	}
	defer other.Close()
	index := 0
	round := func(count int) time.Duration {
		t.Helper()
		for i := range count {
			other.Publish("a", fmt.Appendf(nil, "%d", index+i))
		}
		if err := other.Flush(); err != nil {
			t.Fatal(err)
		}
		start := time.Now()
		if got := c.do(t, "flush 30000"); got != "ok" {
			t.Fatal(got)
		}
		if got := c.do(t, "status"); !strings.HasSuffix(got, fmt.Sprintf(" kept=%d", count)) {
			t.Fatal(got)
		}
		for range count {
			if got, want := c.do(t, "next 0"), fmt.Sprintf("MSG 1 a - - %x", fmt.Sprint(index)); got != want {
				t.Fatalf("%q, want %q", got, want)
			}
			index++
		}
		if got := c.do(t, "next 0"); got != "none" {
			t.Fatal(got)
		}
		return time.Since(start)
	}
	few, many := round(1000), round(16000)
	t.Logf("1,000 messages in %v, 16,000 in %v", few, many)
	if many > 40*few {
		t.Errorf("16 times the messages took %.0f times as long", many.Seconds()/few.Seconds())
	}
}
