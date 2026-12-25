package oracle

import (
	"bytes"
	"fmt"
	"io"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nats-io/nats.go"
)

// BenchmarkActivePeers sends every message to many subscribers that read, and
// in two of its three forms to eight more that do not. Those are dropped at the
// write deadline ("stalled"), or read again at the end and get every byte
// ("resumed"). Large messages come first and fill the sockets of the eight, then
// a burst of small ones, then a paced stream whose delay counts from when each
// message was due. nats-server takes no part, because it adds its own PINGs to
// the stream of a peer that is slow to answer.
//
//	go test -run '^$' -bench ActivePeers -benchtime=1x
func BenchmarkActivePeers(b *testing.B) {
	for _, readers := range []int{32, 128} {
		for _, form := range []struct {
			name     string
			blocked  int
			resume   bool
			deadline time.Duration
		}{{"active", 0, false, time.Minute}, {"stalled", 8, false, 2 * time.Second}, {"resumed", 8, true, time.Minute}} {
			b.Run(fmt.Sprintf("readers-%d/%s", readers, form.name), func(b *testing.B) {
				if b.N != 1 {
					b.Fatal("each sample starts one broker, use -benchtime=1x")
				}
				activePeers(b, startBroker(b, "", 64<<20, form.deadline), readers, form.blocked, form.resume)
			})
		}
	}
}

func activePeers(b *testing.B, broker brokerProcess, readers, blocked int, resume bool) {
	const large, burst, paced, pace = 256, 500, 200, 25 * time.Millisecond
	const total = large + burst + paced
	var payloads [total][]byte
	var stream bytes.Buffer
	for i := range payloads {
		payloads[i] = loadPayload(i)
		if i >= large {
			payloads[i] = payloads[i][:loadBytes]
		}
		fmt.Fprintf(&stream, "MSG load.x 1 %d\r\n%s\r\n", len(payloads[i]), payloads[i])
	}

	began := time.Now()
	var arrived, wrong, pacedFrom atomic.Int64
	delays := make([][]time.Duration, readers)
	for i := range readers {
		next := 0
		c := connect(b, broker)
		if _, err := c.Subscribe("load.x", func(m *nats.Msg) {
			now := time.Since(began)
			if next >= total || !bytes.Equal(m.Data, payloads[next]) {
				wrong.Add(1)
				return
			}
			if next >= large+burst {
				due := time.Duration(pacedFrom.Load()) + time.Duration(next-large-burst)*pace
				delays[i] = append(delays[i], now-due)
			}
			next++
			arrived.Add(1)
		}); err != nil {
			b.Fatal(err)
		}
		if err := c.Flush(); err != nil {
			b.Fatal(err)
		}
	}
	conns := make([]io.Reader, blocked)
	for i := range conns {
		conn, reader := stalledPeer(b, broker)
		if err := conn.SetReadDeadline(began.Add(50 * time.Second)); err != nil {
			b.Fatal(err)
		}
		conns[i] = reader
	}

	publisher := connect(b, broker)
	send := func(index int) {
		if err := publisher.Publish("load.x", payloads[index]); err != nil {
			b.Fatal(err)
		}
	}
	wait := func(count int) time.Duration {
		b.Helper()
		if err := publisher.FlushTimeout(30 * time.Second); err != nil {
			b.Fatal(err)
		}
		for arrived.Load() < int64(count*readers) {
			if wrong.Load() > 0 || time.Since(began) > 50*time.Second {
				b.Fatalf("%d of %d deliveries, %d wrong", arrived.Load(), count*readers, wrong.Load())
			}
			time.Sleep(200 * time.Microsecond)
		}
		cpu, _, _ := brokerUse(b, broker)
		return cpu
	}
	for i := range large {
		send(i)
	}
	filled := wait(large)
	b.ResetTimer()
	for i := large; i < large+burst; i++ {
		send(i)
	}
	sent := wait(large + burst)
	b.StopTimer()
	took := b.Elapsed()
	start := time.Now()
	pacedFrom.Store(int64(start.Sub(began)))
	for i := range paced {
		time.Sleep(time.Until(start.Add(time.Duration(i) * pace)))
		send(large + burst + i)
	}
	done := wait(total)
	_, peak, anonymous := brokerUse(b, broker)

	results := make(chan error, blocked)
	for _, reader := range conns {
		go func() {
			if resume {
				got := make([]byte, stream.Len())
				n, err := io.ReadFull(reader, got)
				if err == nil && !bytes.Equal(got, stream.Bytes()) {
					err = fmt.Errorf("the bytes differ")
				}
				if err != nil {
					err = fmt.Errorf("%d of %d bytes: %w", n, len(got), err)
				}
				results <- err
				return
			}
			got, err := io.ReadAll(reader)
			if len(got) == 0 || len(got) >= stream.Len() || !bytes.HasPrefix(stream.Bytes(), got) {
				results <- fmt.Errorf("%d bytes are not a proper prefix of %d: %v", len(got), stream.Len(), err)
				return
			}
			results <- nil
		}()
	}
	for range conns {
		if err := <-results; err != nil {
			b.Fatal(err)
		}
	}
	dropped := blocked
	if resume {
		dropped = 0
	}
	if text := strings.ToLower(broker.log(b)); strings.Count(text, "slow consumer") != dropped {
		b.Fatalf("want %d slow consumer reports:\n%s", dropped, text)
	}
	if arrived.Load() != int64(total*readers) || wrong.Load() != 0 {
		b.Fatalf("%d deliveries, want %d, %d wrong", arrived.Load(), total*readers, wrong.Load())
	}

	sorted := slices.Concat(delays...)
	slices.Sort(sorted)
	b.ReportMetric(0, "ns/op")
	b.ReportMetric(float64(burst*readers)/took.Seconds(), "deliveries/s")
	b.ReportMetric(float64((sent-filled).Nanoseconds())/1000/float64(burst*readers), "cpu-us/delivery")
	b.ReportMetric(float64((done-sent).Nanoseconds())/1000/float64(paced*readers), "paced-cpu-us/delivery")
	b.ReportMetric(float64(sorted[len(sorted)*99/100].Microseconds()), "p99-us")
	b.ReportMetric(peak/1024, "peak-KiB")
	b.ReportMetric(anonymous/1024, "anon-KiB")
}
