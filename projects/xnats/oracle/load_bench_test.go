package oracle

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nats-io/nats.go"
)

// The same client program drives nats-server and then xnats. Linux only,
// because processor time and memory are read from /proc.
//
//	go test -run '^$' -bench Load -benchtime=1x

const loadBytes = 128

// brokerUse returns the processor time of every thread so far and the peak
// resident memory in bytes, split off for memory that no file backs.
func brokerUse(b *testing.B, broker brokerProcess) (cpu time.Duration, peak, anonymous float64) {
	b.Helper()
	threads, err := filepath.Glob(fmt.Sprintf("/proc/%d/task/*/schedstat", broker.pid))
	if err != nil || len(threads) == 0 {
		b.Fatal("no /proc: this benchmark needs Linux")
	}
	for _, thread := range threads {
		text, err := os.ReadFile(thread)
		if err != nil {
			b.Fatal(err)
		}
		ran, err := strconv.ParseInt(strings.Fields(string(text))[0], 10, 64)
		if err != nil {
			b.Fatal(err)
		}
		cpu += time.Duration(ran)
	}
	status, err := os.ReadFile(fmt.Sprintf("/proc/%d/status", broker.pid))
	if err != nil {
		b.Fatal(err)
	}
	read := func(name string) float64 {
		found := regexp.MustCompile(name + `:\s+(\d+) kB`).FindSubmatch(status)
		if found == nil {
			b.Fatalf("no %s", name)
		}
		size, _ := strconv.ParseFloat(string(found[1]), 64)
		return size * 1024
	}
	return cpu, read("VmHWM"), read("RssAnon")
}

func BenchmarkLoad(b *testing.B) {
	reference := referenceServer(b)
	for _, shape := range []struct {
		name          string
		plain, queues int // plain subscribers, and queue groups of four members
	}{{"one-to-one", 1, 0}, {"fan-out-8", 8, 0}, {"queue-4", 0, 1}, {"plain-4-queue-2x4", 4, 2}} {
		for _, name := range []string{"nats-server", "xnats"} {
			b.Run(shape.name+"/"+name, func(b *testing.B) {
				if b.N != 1 {
					b.Fatal("each sample starts one broker, use -benchtime=1x")
				}
				if name == "nats-server" {
					load(b, startBroker(b, reference, 64<<20, 10*time.Second), shape.plain, shape.queues)
				} else {
					load(b, startBroker(b, "", 64<<20, 10*time.Second), shape.plain, shape.queues)
				}
			})
		}
	}
}

type loadMember struct {
	seen  []byte
	delay []time.Duration
	last  int
}

// load sends a burst and then a paced stream from one connection to
// subscribers that each have their own, and checks every delivery: payload,
// order, and once for each plain subscriber and each queue group. The delay of a
// paced message counts from when it was due, and the publisher waits for
// nothing, so a broker that stops for a while delays every message due then.
func load(b *testing.B, broker brokerProcess, plain, queues int) {
	burst, paced, pace := 8000, 2000, 2500*time.Microsecond
	if n := os.Getenv("LOAD_BURST"); n != "" {
		burst, _ = strconv.Atoi(n)
	}
	total := burst + paced
	start := time.Now()
	var wrong, arrived atomic.Int64
	members := make([]*loadMember, plain+4*queues)
	for i := range members {
		member := &loadMember{seen: make([]byte, total), last: -1}
		members[i] = member
		handle := func(m *nats.Msg) {
			now := time.Since(start)
			index := int(binary.LittleEndian.Uint32(m.Data))
			if len(m.Data) != loadBytes || index >= total || index <= member.last || !bytes.Equal(m.Data[12:], loadFill(index)) || m.Subject != "load.x" {
				wrong.Add(1)
				return
			}
			member.last = index
			member.seen[index]++
			if index >= burst {
				member.delay = append(member.delay, now-time.Duration(binary.LittleEndian.Uint64(m.Data[4:])))
			}
			arrived.Add(1)
		}
		c := connect(b, broker)
		var err error
		if i < plain {
			_, err = c.Subscribe("load.*", handle)
		} else {
			_, err = c.QueueSubscribe("load.x", fmt.Sprint("group", (i-plain)/4), handle)
		}
		if err != nil {
			b.Fatal(err)
		}
		if err := c.Flush(); err != nil {
			b.Fatal(err)
		}
	}
	publisher := connect(b, broker)
	copies := int64(plain + queues)
	send := func(index int, due time.Time) {
		data := make([]byte, loadBytes)
		binary.LittleEndian.PutUint32(data, uint32(index))
		copy(data[12:], loadFill(index))
		binary.LittleEndian.PutUint64(data[4:], uint64(due.Sub(start)))
		if err := publisher.Publish("load.x", data); err != nil {
			b.Fatal(err)
		}
	}
	wait := func(count int) {
		b.Helper()
		for deadline := time.Now().Add(50 * time.Second); arrived.Load() < int64(count)*copies; time.Sleep(200 * time.Microsecond) {
			if wrong.Load() > 0 || time.Now().After(deadline) {
				b.Fatalf("%d of %d deliveries, %d wrong", arrived.Load(), int64(count)*copies, wrong.Load())
			}
		}
	}
	before, _, _ := brokerUse(b, broker)
	b.ResetTimer()
	for i := range burst {
		send(i, time.Now())
	}
	if err := publisher.Flush(); err != nil {
		b.Fatal(err)
	}
	wait(burst)
	b.StopTimer()
	took := b.Elapsed()
	after, _, _ := brokerUse(b, broker)
	next := time.Now()
	for i := burst; i < total; i++ {
		time.Sleep(time.Until(next))
		send(i, next)
		next = next.Add(pace)
	}
	wait(total)
	time.Sleep(20 * time.Millisecond)
	pacedCPU, peak, anonymous := brokerUse(b, broker)
	if wrong.Load() > 0 || arrived.Load() != int64(total)*copies {
		b.Fatalf("%d deliveries, want %d, %d wrong", arrived.Load(), int64(total)*copies, wrong.Load())
	}
	for index := range total {
		for i := range plain {
			if members[i].seen[index] != 1 {
				b.Fatalf("subscriber %d has message %d %d times", i, index, members[i].seen[index])
			}
		}
		for group := range queues {
			count := 0
			for _, member := range members[plain+4*group : plain+4*group+4] {
				count += int(member.seen[index])
			}
			if count != 1 {
				b.Fatalf("group %d has message %d %d times", group, index, count)
			}
		}
	}
	var delays []time.Duration
	for _, member := range members {
		delays = append(delays, member.delay...)
	}
	slices.Sort(delays)
	at := func(part float64) float64 { return float64(delays[int(part*float64(len(delays)-1))].Microseconds()) }
	b.ReportMetric(0, "ns/op")
	b.ReportMetric(float64(burst)/took.Seconds(), "msg/s")
	b.ReportMetric(float64(int64(burst)*copies)/took.Seconds(), "deliveries/s")
	b.ReportMetric(at(0.5), "p50-us")
	b.ReportMetric(at(0.99), "p99-us")
	b.ReportMetric(at(1), "max-us")
	b.ReportMetric(float64((after-before).Microseconds())/float64(burst), "cpu-us/msg")
	b.ReportMetric(float64((pacedCPU-after).Microseconds())/float64(paced), "paced-cpu-us/msg")
	b.ReportMetric(peak/1024, "peak-KiB")
	b.ReportMetric(anonymous/1024, "anon-KiB")
}

func loadFill(index int) []byte {
	return bytes.Repeat([]byte{byte(index), 0xff, '\r', '\n'}, (loadBytes-12)/4)
}

// BenchmarkIdle has connections that say nothing, and measures one quiet
// second and then the round trip of a PING on one of them.
func BenchmarkIdle(b *testing.B) {
	reference := referenceServer(b)
	for _, count := range []int{1, 16, 64, 256} {
		for _, name := range []string{"nats-server", "xnats"} {
			b.Run(fmt.Sprintf("connections-%d/%s", count, name), func(b *testing.B) {
				source := ""
				if name == "nats-server" {
					source = reference
				}
				broker := startBroker(b, source, 64<<20, 10*time.Second)
				var c *nats.Conn
				for range count {
					c = connect(b, broker)
				}
				time.Sleep(100 * time.Millisecond)
				before, _, _ := brokerUse(b, broker)
				time.Sleep(time.Second)
				after, peak, _ := brokerUse(b, broker)
				var trips []time.Duration
				for range 200 {
					start := time.Now()
					if err := c.Flush(); err != nil {
						b.Fatal(err)
					}
					trips = append(trips, time.Since(start))
				}
				slices.Sort(trips)
				b.ReportMetric(0, "ns/op")
				b.ReportMetric(float64((after-before).Microseconds())/1000, "idle-cpu-ms/s")
				b.ReportMetric(float64(trips[100].Microseconds()), "p50-us")
				b.ReportMetric(float64(trips[197].Microseconds()), "p99-us")
				b.ReportMetric(peak/1024, "peak-KiB")
			})
		}
	}
}
