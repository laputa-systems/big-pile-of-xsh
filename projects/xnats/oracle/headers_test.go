package oracle

import (
	"encoding/json"
	"fmt"
	"math/rand"
	"strings"
	"testing"
	"time"

	"github.com/nats-io/nats.go"
)

const withHeaders = "CONNECT {\"verbose\":false,\"headers\":true,\"no_responders\":true}\r\n"

// hpub writes one HPUB whose sizes fit its parts. reply is "" or ends in a space.
func hpub(subject, reply, header, payload string) string {
	return fmt.Sprintf("HPUB %s %s%d %d\r\n%s%s\r\n", subject, reply, len(header), len(header)+len(payload), header, payload)
}

func compareBytes(t *testing.T, nats, xnats brokerProcess, sent string) {
	t.Helper()
	want, wantClosed := exchange(t, nats, sent, 1)
	got, closed := exchange(t, xnats, sent, len(want))
	if got != want || closed != wantClosed {
		t.Errorf("%s\nnats-server %s, closed %v\nxnats       %s, closed %v", shortened(sent), shortened(want), wantClosed, shortened(got), closed)
	}
}

func TestHeaderBytes(t *testing.T) {
	nats, xnats := bothProtocols(t)
	one := "NATS/1.0\r\nKey: value\r\n\r\n"
	sub := withHeaders + "SUB a 1\r\nSUB a q x2\r\n"
	room := 1048576 - len(one)
	for _, sent := range []string{
		sub + hpub("a", "", one, "payload") + "PING\r\n",
		sub + hpub("a", "r ", one, "\x00\r\n\xff") + "PING\r\n",
		sub + hpub("a", "", one, "") + "PING\r\n",
		sub + hpub("a", "", "", "x") + hpub("a", "r ", "", "") + "PING\r\n",
		sub + "hpub\ta  024 \t 0025\r\n" + one + "x\r\nPING\r\n",
		sub + hpub("a", "", "not a header block", "x") + hpub("a", "", "\xff\xfe", "\xfd") + "PING\r\n",
		sub + hpub("a", "", one, strings.Repeat("z", room)) + "PING\r\n",
		sub + hpub("a", "", one, strings.Repeat("z", room+1)) + "PING\r\n",
		"CONNECT {\"headers\":true}\r\nSUB a 1\r\n" + hpub("a", "", one, "x") + "PING\r\n",
		"CONNECT {\"headers\":true}\r\n" + hpub("a.*", "", one, "x") + hpub("a..b", "", one, "x") + "PING\r\n",
		"CONNECT {\"verbose\":false,\"echo\":false,\"headers\":true}\r\nSUB a 1\r\n" + hpub("a", "", one, "x") + "PING\r\n",
		// The same client with its headers taken away, then given back.
		sub + "CONNECT {\"no_responders\":false,\"headers\":false}\r\nSUB a 3\r\nPUB a 1\r\nx\r\nCONNECT {\"headers\":true}\r\nSUB a 4\r\n" + hpub("a", "", one, "x") + "PING\r\n",
		sub + "CONNECT {\"headers\":false}\r\nPING\r\n",
		sub + "UNSUB 1 2\r\n" + hpub("a", "", one, "x") + "PUB a 1\r\ny\r\n" + hpub("a", "", one, "z") + "PING\r\n",
		// Refused.
		withHeaders + "HPUB\r\n",
		withHeaders + "HPUB a\r\n",
		withHeaders + "HPUB a 1\r\nx\r\n",
		withHeaders + "HPUB a 2 1\r\nx\r\n",
		withHeaders + "HPUB a -1 1\r\nx\r\n",
		withHeaders + "HPUB a 1 -1\r\nx\r\n",
		withHeaders + "HPUB a x 1\r\nx\r\n",
		withHeaders + "HPUB a 0000000001 1\r\nx\r\n",
		withHeaders + "HPUB a 1 1048577\r\nx\r\n",
		withHeaders + "HPUB a 1048577 1048577\r\nx\r\n",
		withHeaders + "HPUB a 1 2\r\nxyz\r\n",
		withHeaders + "HPUB a 1 2\r\nxy\nPING\r\n",
		withHeaders + "HMSG a 1 1 1\r\nx\r\n",
	} {
		compareBytes(t, nats, xnats, sent)
	}
	// Both close here, and only xnats says why.
	for sent, reason := range map[string]string{
		hpub("a", "", one, "x"):                              "message headers not supported",
		quietly + hpub("a", "", one, "x"):                    "message headers not supported",
		withHeaders + "HPUB a r s 1 1\r\nx\r\n" + "PING\r\n": "HPUB needs a subject, an optional reply and two sizes",
	} {
		if got, closed := exchange(t, nats, sent, 1); got != "" || !closed {
			t.Errorf("nats-server, %s: got %s, closed %v", shortened(sent), shortened(got), closed)
		}
		if got, closed := exchange(t, xnats, sent, 1); got != "-ERR '"+reason+"'\r\n" || !closed {
			t.Errorf("xnats, %s: got %s, closed %v", shortened(sent), shortened(got), closed)
		}
	}
}

func TestNoRespondersBytes(t *testing.T) {
	nats, xnats := bothProtocols(t)
	one := "NATS/1.0\r\n\r\n"
	for _, sent := range []string{
		withHeaders + "SUB in.* 7\r\nPUB no.one in.box 1\r\nx\r\nPING\r\n",
		withHeaders + "SUB in.> x\r\n" + hpub("no.one", "in.box ", one, "x") + "PING\r\n",
		withHeaders + "SUB in.box 7\r\nPUB in.box in.box 1\r\nx\r\nPING\r\n",
		withHeaders + "SUB in.box q 7\r\nPUB no.one in.box 1\r\nx\r\nPING\r\n",
		withHeaders + "SUB in.box 7\r\nPUB no.one 1\r\nx\r\nPUB no.one other 1\r\nx\r\nPING\r\n",
		withHeaders + "SUB in.box 7\r\nSUB svc q 8\r\nPUB svc in.box 1\r\nx\r\nPING\r\n",
		withHeaders + "SUB in.box 7\r\nUNSUB 7 1\r\nPUB no.one in.box 1\r\nx\r\nPUB no.one in.box 1\r\nx\r\nPUB in.box 1\r\ny\r\nPUB in.box 1\r\nz\r\nPING\r\n",
		withHeaders + "SUB > 7\r\nPUB a..b in.box 1\r\nx\r\nPING\r\n",
		withHeaders + "SUB in.box 7\r\nPUB a.* in.box 1\r\nx\r\nPUB a..b in.box 1\r\nx\r\nPUB no.one in..box 1\r\nx\r\nPING\r\n",
		"CONNECT {\"headers\":true,\"no_responders\":true}\r\nSUB in.box 7\r\nPUB no.one in.box 1\r\nx\r\nPING\r\n",
		"CONNECT {\"verbose\":false,\"echo\":false,\"headers\":true,\"no_responders\":true}\r\nSUB in.box 7\r\nSUB svc 8\r\nPUB svc in.box 1\r\nx\r\nPING\r\n",
		"CONNECT {\"verbose\":false,\"headers\":true}\r\nSUB in.box 7\r\nPUB no.one in.box 1\r\nx\r\nPING\r\n",
		"CONNECT {\"no_responders\":true}\r\nPING\r\n",
		"CONNECT {\"no_responders\":true,\"headers\":false}\r\nPING\r\n",
	} {
		compareBytes(t, nats, xnats, sent)
	}
}

// Random sessions from a fixed seed. Every line is one that both accept or
// both refuse with the same bytes; the reference decides which.
func TestRandomSessions(t *testing.T) {
	nats, xnats := bothProtocols(t)
	random := rand.New(rand.NewSource(20261222))
	pick := func(from ...string) string { return from[random.Intn(len(from))] }
	subject := func() string { return pick("a", "b", "a.b", "a.c", "a.b.c", "in.x", "a..b", "a.*") }
	for range 60 {
		sent := "CONNECT {\"verbose\":" + pick("true", "false") + ",\"echo\":" + pick("true", "true", "false") +
			",\"headers\":true,\"no_responders\":" + pick("true", "false") + ",\"pedantic\":" + pick("true", "false") + "}\r\n"
		// One plain and one queue subscription at most match any subject, so
		// that the order nats-server delivers in is defined.
		sent += "SUB " + pick("a", "a.b", "a.*", "a.>", ">", "*.b.>", "a.>.b") + " 1\r\n"
		sent += "SUB " + pick("b", "a.c", "a.*") + " q s2\r\nSUB in.x 3\r\n"
		for range 1 + random.Intn(12) {
			body := strings.Repeat("p", random.Intn(20))
			reply := pick("", "", "in.x ", "r ")
			switch random.Intn(10) {
			case 0, 1, 2, 3:
				sent += fmt.Sprintf("PUB %s %s%d\r\n%s\r\n", subject(), reply, len(body), body)
			case 4, 5, 6:
				sent += hpub(subject(), reply, pick("NATS/1.0\r\n\r\n", "NATS/1.0\r\nA: b\r\nA: c\r\n\r\n", "", "x"), body)
			case 7:
				sent += fmt.Sprintf("UNSUB %s %s\r\n", pick("1", "s2", "3", "9"), pick("", "0", "1", "2", "3", "x"))
			case 8:
				sent += pick("PING", "PONG", "ping", "PINGX", "+OK") + "\r\n"
			case 9:
				if random.Intn(8) == 0 {
					sent += pick("BOGUS", "HPUB a 9 1", "PUB a", "SUB", "", "MSG a 1 1") + "\r\n"
				}
			}
		}
		// With `>` the third subscription overlaps, so leave those sessions out.
		if strings.Contains(sent, "SUB > 1") && strings.Contains(sent, " in.x ") && strings.Contains(sent, "PUB in.x") {
			continue
		}
		compareBytes(t, nats, xnats, sent+"PING\r\n")
	}
}

// What the second INFO says. Its other fields differ between the brokers.
func TestInfo(t *testing.T) {
	onBothBrokers(t, 4<<20, 10*time.Second, func(t *testing.T, broker brokerProcess) {
		answer, closed := exchange(t, broker, "CONNECT {\"verbose\":false,\"protocol\":1}\r\nPING\r\nPING\r\n", 60)
		lines := strings.SplitAfter(answer, "\r\n")
		if closed || len(lines) != 4 || lines[0] != "PONG\r\n" || lines[2] != "PONG\r\n" || !strings.HasPrefix(lines[1], "INFO ") {
			t.Fatalf("closed %v, %q", closed, answer)
		}
		var info struct {
			Headers     bool   `json:"headers"`
			ConnectInfo bool   `json:"connect_info"`
			Account     string `json:"remote_account"`
			MaxPayload  int    `json:"max_payload"`
		}
		if err := json.Unmarshal([]byte(lines[1][5:]), &info); err != nil {
			t.Fatal(err)
		}
		if !info.Headers || !info.ConnectInfo || info.Account != "$G" || info.MaxPayload != 1048576 {
			t.Errorf("%+v", info)
		}
		for _, sent := range []string{"PING\r\nPING\r\n", "CONNECT {\"verbose\":false}\r\nPING\r\nPING\r\n"} {
			if answer, _ := exchange(t, broker, sent, 12); answer != "PONG\r\nPONG\r\n" {
				t.Errorf("%q gave %q", sent, answer)
			}
		}
	})
}

// The official client with headers, against both brokers.
func TestClientHeaders(t *testing.T) {
	onBothBrokers(t, 4<<20, 10*time.Second, func(t *testing.T, broker brokerProcess) {
		c, bare := connect(t, broker), connect(t, broker)
		if !c.HeadersSupported() {
			t.Fatal("headers are not offered")
		}
		sub, err := c.SubscribeSync("h.*")
		if err != nil {
			t.Fatal(err)
		}
		_, err = bare.Subscribe("h.svc", func(m *nats.Msg) {
			answer := nats.NewMsg(m.Reply)
			answer.Header.Set("Echo", m.Header.Get("Ask"))
			answer.Data = m.Data
			if err := m.RespondMsg(answer); err != nil {
				t.Error(err)
			}
		})
		if err != nil {
			t.Fatal(err)
		}
		if err := bare.Flush(); err != nil {
			t.Fatal(err)
		}
		ask := nats.NewMsg("h.svc")
		ask.Header.Add("Ask", "first")
		ask.Header.Add("Ask", "zweite ü")
		ask.Data = []byte{0, 255}
		answer, err := c.RequestMsg(ask, 2*time.Second)
		if err != nil || answer.Header.Get("Echo") != "first" || string(answer.Data) != "\x00\xff" {
			t.Fatalf("%v, %v", answer, err)
		}
		heard, err := sub.NextMsg(time.Second)
		if err != nil || fmt.Sprint(heard.Header) != "map[Ask:[first zweite ü]]" || string(heard.Data) != "\x00\xff" {
			t.Fatalf("%v, %v", heard, err)
		}
		start := time.Now()
		if _, err := c.Request("nobody.home", nil, 5*time.Second); err != nats.ErrNoResponders || time.Since(start) > time.Second {
			t.Fatalf("%v after %v", err, time.Since(start))
		}
	})
}
