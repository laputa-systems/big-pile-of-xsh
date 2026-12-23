package oracle

import (
	"bufio"
	"bytes"
	"context"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"math/rand"
	"net"
	"os/exec"
	"slices"
	"strings"
	"testing"
	"time"
	"unicode/utf8"

	"github.com/nats-io/nats.go"
)

// Everything here drives the XSH client of src/session.xsh and nats.go through
// the same events and compares what each sends, receives or refuses.

// client is what both have in common.
type client interface {
	do(t *testing.T, command string) string
}

// xshClient speaks to fixtures/session_driver.xsh.
type xshClient struct {
	in  *bufio.Writer
	out *bufio.Reader
}

func (c *xshClient) do(t *testing.T, command string) string {
	t.Helper()
	fmt.Fprintln(c.in, command)
	if err := c.in.Flush(); err != nil {
		t.Fatal(err)
	}
	line, err := c.out.ReadString('\n')
	if err != nil {
		t.Fatalf("%s: %v", command, err)
	}
	return strings.TrimSpace(line)
}

func openXsh(t *testing.T, port, wait, attempts, buffer int) client {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), time.Minute)
	cmd := exec.CommandContext(ctx, "xsh", "../fixtures/session_driver.xsh", fmt.Sprint(port), fmt.Sprintf("--wait-ms=%d", wait),
		fmt.Sprintf("--max-reconnects=%d", attempts), fmt.Sprintf("--buffer=%d", buffer))
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	in, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	c := &xshClient{bufio.NewWriter(in), bufio.NewReader(out)}
	t.Cleanup(func() {
		cancel()
		_ = cmd.Wait()
		if t.Failed() && stderr.Len() > 0 {
			t.Log(stderr.String())
		}
	})
	if line, err := c.out.ReadString('\n'); err != nil || line != "open\n" {
		t.Fatalf("%q, %v", line, err)
	}
	return c
}

// goClient gives nats.go the same commands.
type goClient struct {
	*nats.Conn
	subs []*nats.Subscription
	got  chan *nats.Msg
}

func openGo(t *testing.T, port, wait, attempts, buffer int) client {
	t.Helper()
	c, err := nats.Connect(fmt.Sprintf("nats://127.0.0.1:%d", port), nats.ReconnectWait(time.Duration(wait)*time.Millisecond),
		nats.ReconnectJitter(0, 0), nats.MaxReconnects(attempts), nats.ReconnectBufSize(buffer), nats.DrainTimeout(5*time.Second))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(c.Close)
	return &goClient{Conn: c, got: make(chan *nats.Msg, 1000)}
}

func (c *goClient) do(t *testing.T, command string) string {
	t.Helper()
	words := append(strings.Split(command, " "), "", "", "", "")
	var number int
	fmt.Sscan(words[1], &number)
	wait := time.Duration(number) * time.Millisecond
	var err error
	switch words[0] {
	case "sub":
		var sub *nats.Subscription
		if words[2] == "" {
			sub, err = c.ChanSubscribe(words[1], c.got)
		} else {
			sub, err = c.ChanQueueSubscribe(words[1], words[2], c.got)
		}
		if err == nil {
			c.subs = append(c.subs, sub)
		}
	case "unsub":
		var limit int
		fmt.Sscan(words[2], &limit)
		if limit == 0 {
			err = c.subs[number-1].Unsubscribe()
		} else {
			err = c.subs[number-1].AutoUnsubscribe(limit)
		}
	case "pub":
		err = c.Publish(words[1], []byte(words[2]))
	case "fill":
		var size int
		fmt.Sscan(words[2], &size)
		err = c.Publish(words[1], bytes.Repeat([]byte("z"), size))
	case "hpub":
		message := nats.NewMsg(words[1])
		message.Data = []byte(words[2])
		message.Header.Set(words[3], words[4])
		err = c.PublishMsg(message)
	case "next":
		select {
		case m := <-c.got:
			reply, header := "-", "-"
			if m.Reply != "" {
				reply = m.Reply
			}
			if len(m.Header) > 0 {
				header = "header"
			}
			data := "-"
			if len(m.Data) > 0 {
				data = hex.EncodeToString(m.Data)
			}
			return fmt.Sprintf("MSG %d %s %s %s %s", slices.Index(c.subs, m.Sub)+1, m.Subject, reply, header, data)
		case <-time.After(wait):
			return "none"
		}
	case "flush":
		if c.FlushTimeout(wait) != nil {
			return "late"
		}
	case "request":
		fmt.Sscan(words[3], &number)
		answer, err := c.Request(words[1], []byte(words[2]), time.Duration(number)*time.Millisecond)
		switch {
		case errors.Is(err, nats.ErrNoResponders):
			return "nobody"
		case errors.Is(err, nats.ErrTimeout):
			return "timeout"
		case err != nil:
			return err.Error()
		}
		return "answer " + hex.EncodeToString(answer.Data)
	case "status":
		return strings.ToLower(c.Status().String())
	default:
		t.Fatalf("unknown command %s", command)
	}
	if err != nil {
		return "error " + strings.TrimPrefix(err.Error(), "nats: ")
	}
	return "ok"
}

type opener struct {
	name string
	open func(t *testing.T, port, wait, attempts, buffer int) client
}

var openers = []opener{{"nats.go", openGo}, {"xsh", openXsh}}

// scriptedServer answers a handshake and then hands the connection over.
type scriptedServer struct {
	listener net.Listener
	port     int
}

func newScriptedServer(t *testing.T) scriptedServer {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	return scriptedServer{listener, listener.Addr().(*net.TCPAddr).Port}
}

func (s scriptedServer) accept(t *testing.T) (net.Conn, *bufio.Reader) {
	t.Helper()
	s.listener.(*net.TCPListener).SetDeadline(time.Now().Add(10 * time.Second))
	conn, err := s.listener.Accept()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	fmt.Fprintf(conn, "INFO {\"server_id\":\"x\",\"version\":\"2.0.0\",\"proto\":1,\"headers\":true,\"max_payload\":1048576}\r\n")
	reader := bufio.NewReader(conn)
	line, err := reader.ReadString('\n')
	if err != nil || !strings.HasPrefix(line, "CONNECT ") || !strings.Contains(line, "\"headers\":true") || !strings.Contains(line, "\"no_responders\":true") {
		t.Fatalf("%q, %v", line, err)
	}
	if line, err := reader.ReadString('\n'); err != nil || line != "PING\r\n" {
		t.Fatalf("%q, %v", line, err)
	}
	fmt.Fprint(conn, "PONG\r\n")
	return conn, reader
}

func readUntil(t *testing.T, reader *bufio.Reader, last string) []string {
	t.Helper()
	var lines []string
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			t.Fatalf("after %q: %v", lines, err)
		}
		// nats.go writes two spaces where a queue name would be.
		line = strings.ReplaceAll(strings.TrimSpace(line), "  ", " ")
		if line != "PING" {
			lines = append(lines, line)
		}
		if line == last {
			return lines
		}
	}
}

// dial opens a client while the script answers its handshake.
func dial(t *testing.T, s scriptedServer, open opener, wait, attempts, buffer int) (client, net.Conn, *bufio.Reader) {
	t.Helper()
	opened := make(chan client, 1)
	go func() { opened <- open.open(t, s.port, wait, attempts, buffer) }()
	conn, reader := s.accept(t)
	return <-opened, conn, reader
}

// What a client tells a new connection: subscriptions with what is left of
// their limits, then what was published in between. A subscription that has had
// its limit is gone, and so is half a message.
func TestReconnectBytes(t *testing.T) {
	var sent []string
	for _, opener := range openers {
		s := newScriptedServer(t)
		c, conn, reader := dial(t, s, opener, 700, 5, 201)
		expect := func(command, want string) {
			t.Helper()
			if got := c.do(t, command); got != want {
				t.Fatalf("%s: %s gave %q, want %q", opener.name, command, got, want)
			}
		}
		for _, command := range []string{"sub a", "sub b workers", "sub c", "sub d", "sub e", "unsub 3 3", "unsub 4 1", "unsub 5 0", "pub x first"} {
			expect(command, "ok")
		}
		first := readUntil(t, reader, "first")
		fmt.Fprint(conn, "MSG c 3 1\r\nx\r\nMSG d 4 1\r\ny\r\nMSG a 1 100\r\nhalf")
		expect("next 2000", "MSG 3 c - - 78")
		expect("next 2000", "MSG 4 d - - 79")
		conn.Close()
		expect("next 200", "none")
		for i := range 4 {
			expect(fmt.Sprintf("pub offline.%d %s", i, strings.Repeat("p", 30)), "ok")
		}
		expect("sub f", "ok")
		expect("pub offline.4 "+strings.Repeat("p", 60), "ok")
		expect("pub offline.5 no", "error outbound buffer limit exceeded")
		type accepted struct {
			conn   net.Conn
			reader *bufio.Reader
		}
		next := make(chan accepted, 1)
		go func() { conn, reader := s.accept(t); next <- accepted{conn, reader} }()
		// The XSH client reconnects inside a call that waits.
		expect("next 1500", "none")
		again := <-next
		second := readUntil(t, again.reader, strings.Repeat("p", 60))
		fmt.Fprint(again.conn, "MSG f 6 r 1\r\nz\r\n")
		expect("next 2000", "MSG 6 f r - 7a")
		// nats.go resends subscriptions in no fixed order.
		order := func(lines []string) string {
			head := lines
			for i, line := range lines {
				if strings.HasPrefix(line, "PUB") {
					head = lines[:i]
					break
				}
			}
			rest := slices.Clone(lines[len(head):])
			slices.Sort(head)
			return strings.Join(append(slices.Clone(head), rest...), "\n")
		}
		sent = append(sent, order(first)+"\n--\n"+order(second))
	}
	if sent[0] != sent[1] {
		t.Errorf("nats.go:\n%s\n\nxsh:\n%s", sent[0], sent[1])
	}
	if !strings.Contains(sent[0], "UNSUB 3 2") || strings.Contains(strings.Split(sent[0], "--")[1], "SUB d") {
		t.Errorf("the scenario did not cover limits:\n%s", sent[0])
	}
}

// Both give up after the same number of failed attempts and then refuse work.
func TestReconnectGivesUp(t *testing.T) {
	for _, opener := range openers {
		t.Run(opener.name, func(t *testing.T) {
			s := newScriptedServer(t)
			c, conn, _ := dial(t, s, opener, 100, 3, 1000)
			attempts := make(chan int, 1)
			go func() {
				count := 0
				for {
					s.listener.(*net.TCPListener).SetDeadline(time.Now().Add(time.Second))
					again, err := s.listener.Accept()
					if err != nil {
						attempts <- count
						return
					}
					count++
					again.Close()
				}
			}()
			conn.Close()
			if got := c.do(t, "next 1500"); got != "none" {
				t.Error(got)
			}
			if got := <-attempts; got != 3 {
				t.Errorf("%d attempts", got)
			}
			if got := c.do(t, "status"); !strings.HasPrefix(got, "closed") {
				t.Error(got)
			}
			for _, command := range []string{"pub a x", "sub a"} {
				if got := c.do(t, command); got != "error connection closed" {
					t.Errorf("%s: %s", command, got)
				}
			}
		})
	}
}

// startOn runs a broker on one port and returns the function that stops it.
func startOn(t *testing.T, reference string, port int) func() {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	cmd := exec.CommandContext(ctx, "xsh", "../src/server.xsh", "serve", "127.0.0.1", fmt.Sprint(port))
	if reference != "" {
		cmd = exec.CommandContext(ctx, reference, "-a", "127.0.0.1", "-p", fmt.Sprint(port))
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	stop := func() {
		cancel()
		_ = cmd.Wait()
	}
	t.Cleanup(stop)
	for range 200 {
		if conn, err := net.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", port)); err == nil {
			conn.Close()
			return stop
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("the broker did not start")
	return stop
}

func freePort(t *testing.T) int {
	t.Helper()
	s := newScriptedServer(t)
	s.listener.Close()
	return s.port
}

// The broker is killed and comes back on its port: both clients, both brokers.
func TestBrokerRestart(t *testing.T) {
	reference := referenceServer(t)
	for _, broker := range []string{reference, ""} {
		for _, opener := range openers {
			name := opener.name + "-to-nats-server"
			if broker == "" {
				name = opener.name + "-to-xnats"
			}
			t.Run(name, func(t *testing.T) {
				port := freePort(t)
				stop := startOn(t, broker, port)
				c := opener.open(t, port, 100, 60, 1<<20)
				run := func(want string, commands ...string) {
					t.Helper()
					for _, command := range commands {
						if got := c.do(t, command); got != want {
							t.Fatalf("%s gave %q, want %q", command, got, want)
						}
					}
				}
				run("ok", "sub a.*", "sub a.q workers", "flush 2000", "pub a.1 one")
				run("MSG 1 a.1 - - 6f6e65", "next 2000")
				stop()
				run("none", "next 100")
				run("ok", "pub a.2 two", "pub a.3 three")
				startOn(t, broker, port)
				run("MSG 1 a.2 - - 74776f", "next 5000")
				run("MSG 1 a.3 - - 7468726565", "next 5000")
				run("ok", "flush 2000", "pub a.4 four", "flush 2000")
				run("MSG 1 a.4 - - 666f7572", "next 2000")
				run("none", "next 100")
			})
		}
	}
}

func TestRequests(t *testing.T) {
	onBothBrokers(t, 4<<20, 10*time.Second, func(t *testing.T, broker brokerProcess) {
		service := connect(t, broker)
		var late []*nats.Msg
		if _, err := service.Subscribe("slow", func(m *nats.Msg) { late = append(late, m) }); err != nil {
			t.Fatal(err)
		}
		if _, err := service.Subscribe("double", func(m *nats.Msg) {
			// The late answer comes first, on the same connection.
			for _, before := range late {
				before.Respond([]byte("late"))
			}
			m.Respond(append(m.Data, m.Data...))
			m.Respond([]byte("again"))
		}); err != nil {
			t.Fatal(err)
		}
		if err := service.Flush(); err != nil {
			t.Fatal(err)
		}
		for _, opener := range openers {
			c := opener.open(t, broker.port, 100, 5, 1000)
			for _, step := range [][2]string{
				{"sub other", "ok"},
				{"request nobody x 3000", "nobody"},
				{"request slow x 200", "timeout"},
				{"pub other kept", "ok"},
				{"request double ab 3000", "answer 61626162"},
				{"request double cd 3000", "answer 63646364"},
				{"next 1000", "MSG 1 other - - 6b657074"},
				{"next 100", "none"},
			} {
				if got := c.do(t, step[0]); got != step[1] {
					t.Errorf("%s: %s gave %q, want %q", opener.name, step[0], got, step[1])
				}
			}
			late = nil
		}
	})
}

// A drained XSH client has every message sent before the drain took effect, and
// a queue partner has the rest. What nats.go refuses while it drains is checked
// against it in the same words.
func TestDrain(t *testing.T) {
	onBothBrokers(t, 4<<20, 10*time.Second, func(t *testing.T, broker brokerProcess) {
		partner := connect(t, broker)
		c := openXsh(t, broker.port, 100, 5, 1000)
		run := func(command string) string { return c.do(t, command) }
		if run("sub jobs workers") != "ok" || run("flush 2000") != "ok" {
			t.Fatal("no subscription")
		}
		rest, err := partner.QueueSubscribeSync("jobs", "workers")
		if err != nil {
			t.Fatal(err)
		}
		answers, err := partner.SubscribeSync("done")
		if err != nil {
			t.Fatal(err)
		}
		const count = 200
		publish := func(from, to int) {
			t.Helper()
			for i := from; i < to; i++ {
				if err := partner.Publish("jobs", []byte{byte(i)}); err != nil {
					t.Fatal(err)
				}
			}
			if err := partner.Flush(); err != nil {
				t.Fatal(err)
			}
		}
		publish(0, count/2)
		if got := run("drain 3000"); got != "ok" {
			t.Fatal(got)
		}
		publish(count/2, count)
		seen := make([]int, count)
		for {
			got := run("next 0")
			if got == "none" {
				break
			}
			var index int
			if _, err := fmt.Sscanf(got, "MSG 1 jobs - - %x", &index); err != nil {
				t.Fatalf("%q: %v", got, err)
			}
			seen[index]++
			if got := run("pub done x"); got != "ok" {
				t.Fatal(got)
			}
		}
		mine := 0
		for _, n := range seen {
			mine += n
		}
		if got := run("sub more"); got != "error connection draining" {
			t.Error(got)
		}
		if got := run("close 3000"); got != "ok" {
			t.Error(got)
		}
		if got := run("pub done x"); got != "error connection closed" {
			t.Error(got)
		}
		for range count - mine {
			m, err := rest.NextMsg(2 * time.Second)
			if err != nil {
				t.Fatalf("after %d of its own: %v", mine, err)
			}
			seen[m.Data[0]]++
		}
		for i, n := range seen {
			if n != 1 {
				t.Errorf("job %d was delivered %d times", i, n)
			}
		}
		if err := partner.Flush(); err != nil {
			t.Fatal(err)
		}
		if n, _, _ := answers.Pending(); n != mine || mine == 0 || mine == count {
			t.Errorf("%d answers for %d jobs", n, mine)
		}

		// nats.go, held in its drain by a callback that has not returned.
		official := connect(t, broker)
		hold := make(chan struct{})
		if _, err := official.Subscribe("hold", func(*nats.Msg) { <-hold }); err != nil {
			t.Fatal(err)
		}
		official.Publish("hold", nil)
		official.Flush()
		if err := official.Drain(); err != nil {
			t.Fatal(err)
		}
		if _, err := official.SubscribeSync("more"); err != nats.ErrConnectionDraining {
			t.Error(err)
		}
		if err := official.Publish("done", nil); err != nil {
			t.Error(err)
		}
		close(hold)
	})
}

func TestRefusals(t *testing.T) {
	onBothBrokers(t, 4<<20, 10*time.Second, func(t *testing.T, broker brokerProcess) {
		var answers [2][]string
		for i, opener := range openers {
			c := opener.open(t, broker.port, 100, 5, 1000)
			for _, command := range []string{
				"sub a", "unsub 1 0", "unsub 1 0", "sub a..b", "sub a. q", "pub .a x", "pub a. x", "fill a 1048576", "fill a 1048577",
				"hpub a x Key value", "hpub a x Bad:Key value", "sub b", "hpub b x Key value", "flush 2000",
			} {
				answers[i] = append(answers[i], command+": "+c.do(t, command))
			}
			if got := c.do(t, "next 2000"); !strings.HasSuffix(got, " 78") || !strings.HasPrefix(got, "MSG 2 b - ") {
				t.Errorf("%s: %s", opener.name, got)
			}
		}
		// The words for a bad header name differ.
		for i := range answers {
			if got := answers[i][10]; !strings.Contains(got, ": error ") {
				t.Error(got)
			}
			answers[i][10] = ""
		}
		if !slices.Equal(answers[0], answers[1]) {
			t.Errorf("nats.go %q\nxsh     %q", answers[0], answers[1])
		}
	})
}

// headerWriter returns what nats.go sends as the header block of a message.
func headerWriter(t *testing.T) func(*nats.Msg) string {
	t.Helper()
	s := newScriptedServer(t)
	opened := make(chan *nats.Conn, 1)
	go func() {
		c, err := nats.Connect(fmt.Sprintf("nats://127.0.0.1:%d", s.port))
		if err != nil {
			t.Error(err)
		}
		opened <- c
	}()
	conn, reader := s.accept(t)
	c := <-opened
	if c == nil {
		t.FailNow()
	}
	t.Cleanup(c.Close)
	return func(m *nats.Msg) string {
		t.Helper()
		conn.SetDeadline(time.Now().Add(10 * time.Second))
		if err := c.PublishMsg(m); err != nil {
			t.Fatal(err)
		}
		line, err := reader.ReadString('\n')
		var head, total int
		if _, scanned := fmt.Sscanf(line, "HPUB x %d %d\r\n", &head, &total); err != nil || scanned != nil || head != total {
			t.Fatalf("%q, %v, %v", line, err, scanned)
		}
		block := make([]byte, total+2)
		if _, err := io.ReadFull(reader, block); err != nil {
			t.Fatal(err)
		}
		return string(block[:total])
	}
}

func TestHeaderCodec(t *testing.T) {
	written := headerWriter(t)
	blocks := []string{
		"NATS/1.0\r\n\r\n", "NATS/1.0\r\nA: b\r\n\r\n", "NATS/1.0\nA:b\nA: c \n\n", "NATS/1.0 503\r\n\r\n",
		"NATS/1.0 100 Idle Heartbeat\r\nX:\r\n\r\n", "NATS/1.0\t404\r\n\r\n", "NATS/1.0 50\r\n\r\n", "NATS/1.0503\r\n\r\n",
		"NATS/1.0 503No\r\n\r\n", "NATS/1.0 \r\n\r\n", "NATS/1.1\r\n\r\n", "NATS/1.", "", "\r\n", "NATS/1.0", "NATS/1.0\r\n",
		"NATS/1.0\r\nA\r\n\r\n", "NATS/1.0\r\n: x\r\nb: y\r\n\r\n", "NATS/1.0\r\nA b: x\r\n\r\n", "NATS/1.0\r\nA: b\r\n\r\nrest",
		"NATS/1.0\r\nA: b\r\n", "NATS/1.0\r\nA: \t b\tc \r\r\n\r\n", "NATS/1.0\r\nK\u00e9: v\r\n\r\n", "NATS/1.0\r\nK: v\u00e9:x\r\n\r\n",
	}
	random := rand.New(rand.NewSource(20261222))
	parts := []string{"NATS/1.0", "\r\n", "\r\n", "\n", "\r", ": ", ":", " ", "\t", "Key", "Other", "value", "503", "ü"}
	for range 2000 {
		block := ""
		if random.Intn(5) > 0 {
			block = "NATS/1.0"
		}
		for range random.Intn(12) {
			block += parts[random.Intn(len(parts))]
		}
		if random.Intn(3) > 0 {
			block += "\r\n\r\n"
		}
		blocks = append(blocks, block)
	}
	// Most of those have no header that can be written again, these all do.
	names := []string{"Key", "key", "Other", "X-1", "!~", "Nats-Msg-Id"}
	values := []string{" ", "\t", "\r", "a", "b c", ":", "ü", "\x00", "\u00a0", "\u0085", "\v", "503"}
	for range 500 {
		block := "NATS/1.0\r\n"
		for range 1 + random.Intn(4) {
			block += names[random.Intn(len(names))] + ":"
			for range random.Intn(6) {
				block += values[random.Intn(len(values))]
			}
			block += "\r\n"
		}
		blocks = append(blocks, block+"\r\n")
	}
	var in strings.Builder
	for _, block := range blocks {
		// An empty line ends the input, so the empty block is left to the native test.
		if block != "" {
			fmt.Fprintln(&in, hex.EncodeToString([]byte(block)))
		}
	}
	cmd := exec.CommandContext(t.Context(), "xsh", "../fixtures/header_codec.xsh")
	cmd.Stdin = strings.NewReader(in.String())
	out, err := cmd.Output()
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimSpace(string(out)), "\n")
	good, index, again := 0, 0, 0
	for _, block := range blocks {
		if block == "" {
			continue
		}
		got := lines[index]
		index++
		want, err := nats.DecodeHeadersMsg([]byte(block))
		if err != nil {
			if got != "error" {
				t.Errorf("%q: nats.go refuses it (%v), xsh gives %s", block, err, got)
			}
			continue
		}
		if !utf8.ValidString(fmt.Sprint(want)) {
			// A status is three bytes, which here end inside a character.
			if got != "error" {
				t.Errorf("%q: %s", block, got)
			}
			continue
		}
		good++
		pieces := strings.Split(got, ";")
		if len(pieces) != 4 {
			t.Errorf("%q: nats.go gives %v, xsh gives %s", block, want, got)
			continue
		}
		text := func(encoded string) string {
			raw, err := hex.DecodeString(encoded)
			if err != nil {
				t.Fatal(err)
			}
			return string(raw)
		}
		header := nats.Header{}
		if pieces[2] != "" {
			for _, field := range strings.Split(pieces[2], ",") {
				name, value, _ := strings.Cut(field, "=")
				header.Add(text(name), text(value))
			}
		}
		// nats.go encodes the fields alone, in no fixed order of names.
		message := &nats.Msg{Subject: "x", Header: nats.Header{}}
		for name, values := range header {
			message.Header[name] = slices.Clone(values)
		}
		valid := true
		for name := range header {
			for _, b := range []byte(name) {
				valid = valid && b > 32 && b < 127
			}
		}
		if status := text(pieces[0]); status != "" {
			header.Add("Status", status)
			if description := text(pieces[1]); description != "" {
				header.Add("Description", description)
			}
		}
		if fmt.Sprint(header) != fmt.Sprint(want) {
			t.Errorf("%q: nats.go gives %q, xsh gives %q", block, want, header)
		}
		if (pieces[3] == "bad") == valid {
			t.Errorf("%q: encoding again gave %s", block, pieces[3])
		} else if valid && len(message.Header) > 0 {
			// Names, values and the order of the values of one name.
			again++
			block, wanted := text(pieces[3]), written(message)
			mine, err := nats.DecodeHeadersMsg([]byte(block))
			if err != nil {
				t.Errorf("%q: nats.go refuses what xsh wrote: %v", block, err)
				continue
			}
			theirs, err := nats.DecodeHeadersMsg([]byte(wanted))
			if err != nil {
				t.Fatalf("%q: %v", wanted, err)
			}
			if fmt.Sprintf("%q", mine) != fmt.Sprintf("%q", theirs) || len(block) != len(wanted) {
				t.Errorf("xsh wrote %q, nats.go %q", block, wanted)
			}
		}
	}
	t.Logf("%d blocks, %d good, %d written again", index, good, again)
	if index != len(lines) || good < 250 || again < 500 {
		t.Errorf("%d lines for %d blocks, %d good, %d written again", len(lines), index, good, again)
	}
}
