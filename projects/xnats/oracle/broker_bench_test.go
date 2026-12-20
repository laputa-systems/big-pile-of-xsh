package oracle

import (
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"os"
	"os/exec"
	"runtime"
	"syscall"
	"testing"
	"time"

	"github.com/nats-io/nats.go"
)

func BenchmarkBroker(b *testing.B) {
	for _, messages := range []int{0, 256, 2048} {
		b.Run(fmt.Sprintf("messages=%d", messages), func(b *testing.B) {
			if b.N != 1 {
				b.Fatal("each sample starts one broker, use -benchtime=1x")
			}
			ctx, cancel := context.WithTimeout(b.Context(), 20*time.Second)
			defer cancel()
			source := os.Getenv("XNATS_SOURCE")
			if source == "" {
				source = "../src/server.xsh"
			}
			cmd := exec.CommandContext(ctx, "xsh", source, "serve", "127.0.0.1", "0")
			cmd.Stderr = os.Stderr
			out, err := cmd.StdoutPipe()
			if err != nil {
				b.Fatal(err)
			}
			start := time.Now()
			if err := cmd.Start(); err != nil {
				b.Fatal(err)
			}
			defer func() {
				err := cmd.Process.Kill()
				wait := cmd.Wait()
				if err != nil || ctx.Err() != nil || cmd.ProcessState.Sys().(syscall.WaitStatus).Signal() != syscall.SIGKILL {
					b.Fatalf("unexpected broker termination: %v, %v", err, wait)
				}
				state := cmd.ProcessState
				usage := state.SysUsage().(*syscall.Rusage)
				rss := usage.Maxrss
				if runtime.GOOS == "linux" {
					rss *= 1024
				}
				b.ReportMetric(float64(rss), "peak-B")
				b.ReportMetric((state.UserTime()+state.SystemTime()).Seconds(), "cpu-s")
				b.ReportMetric(float64(usage.Nvcsw+usage.Nivcsw), "switches")
			}()
			var port int
			if _, err := fmt.Fscanf(bufio.NewReader(out), "READY %d\n", &port); err != nil {
				b.Fatal(err)
			}
			ready := time.Since(start)
			client, err := nats.Connect(fmt.Sprintf("nats://127.0.0.1:%d", port), nats.NoReconnect())
			if err != nil {
				b.Fatal(err)
			}
			defer client.Close()
			sub, err := client.SubscribeSync("bench")
			if err != nil {
				b.Fatal(err)
			}
			if err := client.FlushTimeout(time.Second); err != nil {
				b.Fatal(err)
			}
			payload := make([]byte, 32)
			b.ResetTimer()
			if messages == 0 {
				time.Sleep(time.Second)
			}
			for i := range messages {
				binary.LittleEndian.PutUint32(payload, uint32(i))
				if err := client.Publish("bench", payload); err != nil {
					b.Fatal(err)
				}
			}
			if err := client.FlushTimeout(10 * time.Second); err != nil {
				b.Fatal(err)
			}
			for i := range messages {
				msg, err := sub.NextMsg(time.Second)
				binary.LittleEndian.PutUint32(payload, uint32(i))
				if err != nil || msg.Subject != "bench" || !bytes.Equal(msg.Data, payload) {
					b.Fatalf("delivery %d failed: %v", i, err)
				}
			}
			b.StopTimer()
			if n, _, err := sub.Pending(); err != nil || n != 0 {
				b.Fatalf("extra deliveries %d, error %v", n, err)
			}
			b.ReportMetric(ready.Seconds(), "startup-s")
			if messages > 0 {
				b.ReportMetric(float64(messages)/b.Elapsed().Seconds(), "msg/s")
			}
		})
	}
}
