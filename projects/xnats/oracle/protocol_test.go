package oracle

import (
	"bufio"
	"fmt"
	"net"
	"strings"
	"testing"
	"time"
)

// exchange sends raw bytes on a new connection. It returns what comes back
// after INFO and whether the broker closed the connection. It waits up to three
// seconds for each part of the first length bytes, then briefly for any more.
func exchange(t *testing.T, broker brokerProcess, sent string, length int) (string, bool) {
	t.Helper()
	conn, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", broker.port), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	reader := bufio.NewReader(conn)
	if line, err := reader.ReadString('\n'); err != nil || !strings.HasPrefix(line, "INFO ") {
		t.Fatalf("unexpected greeting %q: %v", line, err)
	}
	// A broker that refuses a message can close while the rest is on its way.
	// The write fails then, which macOS reports more often, and the reader says
	// what came before and that the connection is closed.
	go conn.Write([]byte(sent))
	var got []byte
	part := make([]byte, 64*1024)
	for {
		patience := 3 * time.Second
		if len(got) >= length {
			patience = 100 * time.Millisecond
		}
		conn.SetReadDeadline(time.Now().Add(patience))
		n, err := reader.Read(part)
		got = append(got, part[:n]...)
		if timeout, ok := err.(net.Error); ok && timeout.Timeout() {
			return string(got), false
		}
		if err != nil {
			return string(got), true
		}
	}
}

const (
	quietly = "CONNECT {\"verbose\":false}\r\n"
	roundUp = "SUB a 1\r\nPUB a 1\r\nx\r\nPING\r\n"
)

func bothProtocols(t *testing.T) (nats, xnats brokerProcess) {
	t.Helper()
	return startBroker(t, referenceServer(t), 4<<20, 10*time.Second), startBroker(t, "", 4<<20, 10*time.Second)
}

func shortened(text string) string {
	if len(text) > 120 {
		return fmt.Sprintf("%q... of %d bytes", text[:80], len(text))
	}
	return fmt.Sprintf("%q", text)
}

// The reference decides: xnats has to send the same bytes and keep or close the
// connection as it does.
func TestSameBytes(t *testing.T) {
	nats, xnats := bothProtocols(t)
	full := "PUB a 1048576\r\n" + strings.Repeat("z", 1048576) + "\r\n"
	for _, sent := range []string{
		roundUp,
		"CONNECT {}\r\n" + roundUp,
		"CONNECT { } \r\n" + roundUp,
		"CONNECT null\r\n" + roundUp,
		"CONNECT\t{\"verbose\": false, \"pedantic\": true, \"name\": \"one two three four five six\"}\r\n" + roundUp,
		"CONNECT {\"verbose\":true}\r\n" + roundUp,
		"CONNECT {\"verbose\":null}\r\n" + roundUp,
		"CONNECT {\"VERBOSE\":false}\r\n" + roundUp,
		"CONNECT {\"echo\":false}\r\n" + roundUp,
		"CONNECT {\"echo\":false,\"verbose\":false}\r\n" + roundUp,
		"CONNECT {\"echo\":false}\r\n" + quietly + roundUp,
		"CONNECT {\"user\":\"u\",\"pass\":\"p\",\"other\":[1]}\r\n" + roundUp,
		"CONNECT {\"tls_required\":true}\r\n" + roundUp,
		"CONNECT {\"verbose\":false,\"headers\":true}\r\n" + roundUp,
		"CONNECT {\"protocol\":2}\r\n" + roundUp,
		"CONNECT {\"protocol\":-1}\r\n" + roundUp,
		"CONNECT {\"account\":\"x\"}\r\n" + roundUp,
		"CONNECT {\"new_account\":true}\r\n" + roundUp,
		"CONNECT {\"no_responders\":true}\r\n" + roundUp,
		quietly + "SUB a 1\r\n" + quietly + "PUB a 1\r\nx\r\nPING\r\n",
		"SUB a 1\r\n" + quietly + "PUB a 1\r\nx\r\nPING\r\n",
		"SUB a 1\r\nSUB a 1\r\nUNSUB 1 2\r\nUNSUB 9\r\nPUB a 1\r\nx\r\nPING\r\n",
		"CONNECT {\"echo\":false,\"verbose\":false}\r\nSUB a q 1\r\nUNSUB 1 1\r\nPUB a 1\r\nx\r\nCONNECT {\"echo\":true}\r\n" + roundUp,
		quietly + "SUB a..b 1\r\nPUB a..b 1\r\nx\r\nPING\r\n",
		quietly + "SUB . 1\r\nSUB a. 2\r\nSUB >.a 3\r\nSUB a.>.b 4\r\nSUB *a 5\r\nPUB *a 1\r\nx\r\nPING\r\n",
		quietly + "SUB a 1\r\nSUB a..b 1\r\nSUB a..b q 2\r\nPING\r\n",
		quietly + "SUB > 1\r\nPUB a..b 1\r\nx\r\nPUB a.* 1\r\ny\r\nPUB a.> 1\r\nz\r\nPUB .a 1\r\nx\r\nPUB a.*b 1\r\nx\r\nPING\r\n",
		"CONNECT {\"pedantic\":false}\r\nSUB > 1\r\nPUB a..b 1\r\nx\r\nPUB a.* 1\r\ny\r\nPING\r\n",
		quietly + "sub a 1\r\nPub\ta\t1\r\nx\r\nPONG\r\nping\r\n",
		quietly + "SUB a 1\r\nPUB a 0\r\n\r\nPING\r\n",
		quietly + "UNSUB x\r\nPING x\r\n",
		quietly + "PUB 1\r\n",
		quietly + "PUB a\r\n",
		quietly + "PUB a -1\r\n",
		quietly + "PUB a +1\r\n",
		quietly + "PUB a 0000000001\r\nx\r\nPING\r\n",
		quietly + "PUB a 1048577\r\n",
		quietly + "MSG a 1 1\r\nx\r\n",
		quietly + "HMSG a 1 1\r\nx\r\n",
		quietly + "BOGUS\r\nPING\r\n",
		"SUB b x1\r\nSUB c +1\r\nSUB d 007\r\nSUB e 0\r\n" + quietly + "PUB b 1\r\nx\r\nPUB c 1\r\nx\r\nPUB d 1\r\nx\r\nUNSUB 7\r\nPUB d 1\r\ny\r\nUNSUB 007\r\nPUB d 1\r\nz\r\nUNSUB 0 1\r\nPUB e 1\r\ny\r\nPUB e 1\r\nz\r\nPING\r\n",
		quietly + "+OK\r\n+ok x\r\nINFO {}\r\nINFO null\r\nINFO {\"a\": 1, \"b\": 2}\r\nPINGX\r\nPONGX\r\nPING y z\r\n",
		"CONNECT {\"verbose\":false}\nSUB a 1\nPUB a 1\nx\r\nPING\nPING\r\n",
		quietly + "PUB a 1\r\nx\nPING\r\n",
		quietly + "SUB " + strings.Repeat("a", 4094) + " 1\r\nPUB " + strings.Repeat("a", 4094) + " 1\r\nx\r\nPING\r\n",
		quietly + "SUB a 1\r\n" + full + full + "PING\r\n",
	} {
		want, wantClosed := exchange(t, nats, sent, 1)
		got, closed := exchange(t, xnats, sent, len(want))
		if got != want || closed != wantClosed {
			t.Errorf("%s\nnats-server %s, closed %v\nxnats       %s, closed %v", shortened(sent), shortened(want), wantClosed, shortened(got), closed)
		}
	}
}

// Both close. xnats says why where nats-server mostly does not.
func TestBothRefuse(t *testing.T) {
	nats, xnats := bothProtocols(t)
	for _, line := range []string{
		"CONNECT", "CONNECT ", "CONNECT 5", "CONNECT []", "CONNECT \"x\"", "CONNECT {", "CONNECT {} x",
		"CONNECT {\"verbose\":1}", "CONNECT {\"name\":5}", "CONNECT {\"protocol\":1.0}", "CONNECT {\"import\":5}",
		"CONNECT " + strings.Repeat("[", 60000),
		"", "  PING", "SUB", "SUB a", "SUB a b c 1", "UNSUB", "UNSUB 1 2 3", "PUB", "PUB a 1\r\nxyz", "PUB a r s t 1\r\nx",
		"HPUB a 12 12\r\nNATS/1.0\r\n\r\n", "-ERR 'x'",
		"MSG a", "INFO", "INFO 5", "INFO [", "+O", "PIN", "PUB " + strings.Repeat("a", 4095) + " 1\r\nx",
		"SUB " + strings.Repeat("a", 4095) + " 1", "HPUB a 1 1\r\nx",
	} {
		for _, broker := range []brokerProcess{nats, xnats} {
			got, closed := exchange(t, broker, line+"\r\n"+roundUp, 1<<20)
			if !closed || (got != "" && (!strings.HasPrefix(got, "-ERR '") || strings.Count(got, "\r\n") != 1)) {
				t.Errorf("%s: got %s, closed %v", shortened(line), shortened(got), closed)
			}
		}
	}
}

// The differences that PARITY.md lists. nats-server goes on and xnats refuses.
func TestOnlyXnatsRefuses(t *testing.T) {
	nats, xnats := bothProtocols(t)
	for _, line := range []string{
		"SUB \xff 2", "PING \xff", "PING a\rb",
		"CONNECT {\"verbose\":true,\"verbose\":false}",
		"CONNECT {\"verbose\":false,\"import\":{}}",
		"CONNECT {\"verbose\":false,\"name\":\"\xff\"}",
		"CONNECT {\"verbose\":false,\"name\":\"\\ud800\"}",
	} {
		sent := quietly + line + "\r\n" + roundUp
		if got, closed := exchange(t, nats, sent, 1); closed || !strings.HasSuffix(got, "MSG a 1 1\r\nx\r\nPONG\r\n") {
			t.Errorf("nats-server, %s: got %s, closed %v", shortened(line), shortened(got), closed)
		}
		if got, closed := exchange(t, xnats, sent, 1<<20); !closed || strings.Contains(got, "MSG") {
			t.Errorf("xnats, %s: got %s, closed %v", shortened(line), shortened(got), closed)
		}
	}
}
