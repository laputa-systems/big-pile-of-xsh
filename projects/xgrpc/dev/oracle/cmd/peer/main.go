// Command peer is an independent gRPC peer for xgrpc: `peer serve` runs the echo
// service and the typed Shapes service with grpc-go, `peer call PORT` checks a server that
// claims to be the first, and `peer shapes PORT` one that claims to be the second.
// `peer load PORT COUNT` times calls to the first.
package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/encoding/gzip"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

// raw passes message bytes through, so that only the transport is compared.
type raw struct{}

func (raw) Marshal(v any) ([]byte, error)      { return *v.(*[]byte), nil }
func (raw) Unmarshal(data []byte, v any) error { *v.(*[]byte) = append([]byte(nil), data...); return nil }
func (raw) Name() string                       { return "proto" }

func unary(_ any, ctx context.Context, dec func(any) error, _ grpc.UnaryServerInterceptor) (any, error) {
	var in []byte
	if err := dec(&in); err != nil {
		return nil, err
	}
	md, _ := metadata.FromIncomingContext(ctx)
	grpc.SetHeader(ctx, metadata.Pairs("x-seen", strings.Join(md.Get("x-sent"), ",")))
	grpc.SetTrailer(ctx, metadata.Pairs("x-size", fmt.Sprint(len(in))))
	switch string(in) {
	case "fail":
		return nil, status.Error(codes.NotFound, "no such thing: 100% gone, naïve")
	case "sleep":
		<-ctx.Done()
		return nil, ctx.Err()
	}
	return &in, nil
}

func download(_ any, s grpc.ServerStream) error {
	var in []byte
	if err := s.RecvMsg(&in); err != nil {
		return err
	}
	for i := 0; i < 100; i++ {
		out := []byte(strings.Repeat(string(in), i))
		if err := s.SendMsg(&out); err != nil {
			return err
		}
	}
	return nil
}

func upload(_ any, s grpc.ServerStream) error {
	total := 0
	for {
		var in []byte
		err := s.RecvMsg(&in)
		if errors.Is(err, io.EOF) {
			out := []byte(fmt.Sprint(total))
			return s.SendMsg(&out)
		}
		if err != nil {
			return err
		}
		total += len(in)
	}
}

func chat(_ any, s grpc.ServerStream) error {
	for {
		var in []byte
		err := s.RecvMsg(&in)
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
		if err := s.SendMsg(&in); err != nil {
			return err
		}
	}
}

func check(ok bool, format string, args ...any) {
	if !ok {
		fmt.Printf("FAILED "+format+"\n", args...)
		os.Exit(1)
	}
}

// load does what fixtures/rpc_load.xsh does: PORT is followed by the number of calls.
func load(conn *grpc.ClientConn) {
	count, err := strconv.Atoi(os.Args[3])
	check(err == nil && count > 0, "how many calls: %v", err)
	in, out := []byte(strings.Repeat("x", 100)), []byte(nil)
	times := make([]time.Duration, count)
	for i := range times {
		begun := time.Now()
		err := conn.Invoke(context.Background(), "/echo.Echo/Unary", &in, &out)
		times[i] = time.Since(begun)
		check(err == nil && len(out) == 100, "call %d: %v", i, err)
	}
	slices.Sort(times)
	fmt.Println(times[count/2].Microseconds(), times[count*99/100].Microseconds())
}

func file(name string) string { return os.Getenv("RPC_FILES") + "/" + name }

func main() {
	secure := os.Getenv("RPC_TLS") == "1"
	if os.Args[1] == "serve" {
		options := []grpc.ServerOption{grpc.ForceServerCodec(raw{})}
		if secure {
			creds, err := credentials.NewServerTLSFromFile(file("leaf.pem"), file("leaf.key"))
			check(err == nil, "%v", err)
			options = append(options, grpc.Creds(creds))
		}
		server := grpc.NewServer(options...)
		server.RegisterService(&grpc.ServiceDesc{
			ServiceName: "echo.Echo", HandlerType: (*any)(nil),
			Methods: []grpc.MethodDesc{{MethodName: "Unary", Handler: unary}},
			Streams: []grpc.StreamDesc{
				{StreamName: "Download", Handler: download, ServerStreams: true},
				{StreamName: "Upload", Handler: upload, ClientStreams: true},
				{StreamName: "Chat", Handler: chat, ServerStreams: true, ClientStreams: true},
			},
		}, nil)
		registerShapes(server)
		listener, err := net.Listen("tcp", "127.0.0.1:0")
		check(err == nil, "%v", err)
		fmt.Println(listener.Addr().(*net.TCPAddr).Port)
		server.Serve(listener)
		return
	}
	creds := insecure.NewCredentials()
	if secure {
		pem, err := os.ReadFile(file("ca.pem"))
		check(err == nil, "%v", err)
		roots := x509.NewCertPool()
		roots.AppendCertsFromPEM(pem)
		creds = credentials.NewTLS(&tls.Config{RootCAs: roots, ServerName: "localhost"})
	}
	conn, err := grpc.NewClient("passthrough:///127.0.0.1:"+os.Args[2], grpc.WithTransportCredentials(creds), grpc.WithDefaultCallOptions(grpc.ForceCodec(raw{})))
	check(err == nil, "%v", err)
	if os.Args[1] == "load" {
		load(conn)
		conn.Close()
		return
	}
	if os.Args[1] == "shapes" {
		callShapes(conn)
		conn.Close()
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()

	for _, size := range []int{0, 1, 5, 70000, 3000000} {
		in, out := []byte(strings.Repeat("x", size)), []byte(nil)
		var head, tail metadata.MD
		err := conn.Invoke(metadata.AppendToOutgoingContext(ctx, "x-sent", "yes"), "/echo.Echo/Unary", &in, &out, grpc.Header(&head), grpc.Trailer(&tail))
		check(err == nil && len(out) == size, "unary of %d: %v, %d bytes", size, err, len(out))
		check(fmt.Sprint(head.Get("x-seen")) == "[yes]" && fmt.Sprint(tail.Get("x-size")) == fmt.Sprintf("[%d]", size), "metadata %v %v", head, tail)
	}
	in, out := []byte("fail"), []byte(nil)
	err = conn.Invoke(ctx, "/echo.Echo/Unary", &in, &out)
	check(status.Code(err) == codes.NotFound && status.Convert(err).Message() == "no such thing: 100% gone, naïve", "status %v", err)
	err = conn.Invoke(ctx, "/echo.Echo/Nothing", &in, &out)
	check(status.Code(err) == codes.Unimplemented, "unknown method: %v", err)
	in = []byte("sleep")
	short, stop := context.WithTimeout(ctx, 100*time.Millisecond)
	err = conn.Invoke(short, "/echo.Echo/Unary", &in, &out)
	stop()
	check(status.Code(err) == codes.DeadlineExceeded, "deadline: %v", err)

	// The server takes no compressed messages and says so.
	in = []byte("squeeze me")
	err = conn.Invoke(ctx, "/echo.Echo/Unary", &in, &out, grpc.UseCompressor(gzip.Name))
	check(status.Code(err) == codes.Unimplemented && strings.Contains(err.Error(), "gzip"), "compressed: %v", err)

	in = []byte("ab")
	s, err := conn.NewStream(ctx, &grpc.StreamDesc{ServerStreams: true}, "/echo.Echo/Download")
	check(err == nil && s.SendMsg(&in) == nil && s.CloseSend() == nil, "download: %v", err)
	for i := 0; i < 100; i++ {
		err := s.RecvMsg(&out)
		check(err == nil && len(out) == 2*i, "download %d: %v, %d bytes", i, err, len(out))
	}
	check(errors.Is(s.RecvMsg(&out), io.EOF), "download end")

	s, err = conn.NewStream(ctx, &grpc.StreamDesc{ClientStreams: true}, "/echo.Echo/Upload")
	check(err == nil, "upload: %v", err)
	in = []byte(strings.Repeat("u", 30000))
	for i := 0; i < 100; i++ {
		check(s.SendMsg(&in) == nil, "upload %d", i)
	}
	s.CloseSend()
	err = s.RecvMsg(&out)
	check(err == nil && string(out) == "3000000", "upload: %v %s", err, out)

	// Many two-way calls at once on the one connection.
	var all sync.WaitGroup
	for c := 0; c < 20; c++ {
		all.Add(1)
		go func() {
			defer all.Done()
			s, err := conn.NewStream(ctx, &grpc.StreamDesc{ServerStreams: true, ClientStreams: true}, "/echo.Echo/Chat")
			check(err == nil, "chat: %v", err)
			for i := 0; i < 20; i++ {
				in, out := []byte(fmt.Sprintf("%d-%d", c, i)), []byte(nil)
				check(s.SendMsg(&in) == nil, "chat send")
				err := s.RecvMsg(&out)
				check(err == nil && string(out) == string(in), "chat %d %d: %v %s", c, i, err, out)
			}
			s.CloseSend()
			var out []byte
			check(errors.Is(s.RecvMsg(&out), io.EOF), "chat end")
		}()
	}
	all.Wait()
	// A cancelled two-way call leaves the connection usable.
	gone, cancelled := context.WithCancel(ctx)
	s, err = conn.NewStream(gone, &grpc.StreamDesc{ServerStreams: true, ClientStreams: true}, "/echo.Echo/Chat")
	check(err == nil && s.SendMsg(&in) == nil && s.RecvMsg(&out) == nil, "chat before cancel: %v", err)
	cancelled()
	check(status.Code(s.RecvMsg(&out)) == codes.Canceled, "cancel")
	in = []byte("after")
	err = conn.Invoke(ctx, "/echo.Echo/Unary", &in, &out)
	check(err == nil && string(out) == "after", "after cancel: %v", err)
	conn.Close()
	fmt.Println("ok")
}
