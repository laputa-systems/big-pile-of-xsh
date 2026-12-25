package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protodesc"
	"google.golang.org/protobuf/reflect/protoreflect"
	"google.golang.org/protobuf/types/descriptorpb"
	"google.golang.org/protobuf/types/dynamicpb"
)

// shapesService reads the service of fixtures/typed/lane3.proto from the descriptor set RPC_SET.
func shapesService() protoreflect.ServiceDescriptor {
	data, err := os.ReadFile(os.Getenv("RPC_SET"))
	check(err == nil, "%v", err)
	set := &descriptorpb.FileDescriptorSet{}
	check(proto.Unmarshal(data, set) == nil, "the descriptor set is damaged")
	files, err := protodesc.NewFiles(set)
	check(err == nil, "%v", err)
	found, err := files.FindDescriptorByName("xgrpc.lane3.Shapes")
	check(err == nil, "%v", err)
	return found.(protoreflect.ServiceDescriptor)
}

func field(m protoreflect.Message, name protoreflect.Name) protoreflect.FieldDescriptor {
	return m.Descriptor().Fields().ByName(name)
}

// answers is what examples/shapes_server.xsh does, written against protoreflect.
func answers(method protoreflect.MethodDescriptor, inputs []*dynamicpb.Message) ([]*dynamicpb.Message, error) {
	shape := func(wish protoreflect.Message, name string) *dynamicpb.Message {
		made := dynamicpb.NewMessage(method.Output())
		made.Set(field(made, "name"), protoreflect.ValueOfString(name))
		if wish.Has(field(wish, "point")) {
			point := wish.Get(field(wish, "point"))
			made.Set(field(made, "center"), point)
			points := made.Mutable(field(made, "points")).List()
			for i := int64(0); i < wish.Get(field(wish, "implicit_int")).Int(); i++ {
				points.Append(point)
			}
		}
		return made
	}
	title := func(wish protoreflect.Message) (string, error) {
		if name := wish.Get(field(wish, "implicit_text")).String(); name != "" {
			return name, nil
		}
		return "", status.Error(codes.InvalidArgument, "implicit_text is missing")
	}
	switch method.Name() {
	case "Get":
		name, err := title(inputs[0])
		if err != nil {
			return nil, err
		}
		return []*dynamicpb.Message{shape(inputs[0], name)}, nil
	case "Watch":
		name, err := title(inputs[0])
		if err != nil {
			return nil, err
		}
		var out []*dynamicpb.Message
		for i := int64(0); i < inputs[0].Get(field(inputs[0], "explicit_int")).Int(); i++ {
			out = append(out, shape(inputs[0], fmt.Sprintf("%s %d", name, i)))
		}
		return out, nil
	case "Upload":
		made := dynamicpb.NewMessage(method.Output())
		total := 0
		for _, in := range inputs {
			count := in.Get(field(in, "points")).List().Len()
			total += count
			made.Mutable(field(made, "packed")).List().Append(protoreflect.ValueOfUint64(uint64(count)))
		}
		made.Set(field(made, "implicit_int"), protoreflect.ValueOfInt32(int32(total)))
		return []*dynamicpb.Message{made}, nil
	}
	return inputs, nil
}

// registerShapes adds the service. Its messages are typed, and the codec only moves bytes.
func registerShapes(server *grpc.Server) {
	service := shapesService()
	desc := &grpc.ServiceDesc{ServiceName: string(service.FullName()), HandlerType: (*any)(nil)}
	for i := 0; i < service.Methods().Len(); i++ {
		method := service.Methods().Get(i)
		desc.Streams = append(desc.Streams, grpc.StreamDesc{
			StreamName: string(method.Name()), ServerStreams: true, ClientStreams: true,
			Handler: func(_ any, s grpc.ServerStream) error {
				var inputs []*dynamicpb.Message
				for {
					var data []byte
					err := s.RecvMsg(&data)
					if errors.Is(err, io.EOF) {
						break
					}
					if err != nil {
						return err
					}
					in := dynamicpb.NewMessage(method.Input())
					if err := proto.Unmarshal(data, in); err != nil {
						return status.Error(codes.Internal, err.Error())
					}
					inputs = append(inputs, in)
				}
				out, err := answers(method, inputs)
				if err != nil {
					return err
				}
				for _, one := range out {
					data, err := proto.Marshal(one)
					if err != nil {
						return err
					}
					if err := s.SendMsg(&data); err != nil {
						return err
					}
				}
				return nil
			},
		})
	}
	server.RegisterService(desc, nil)
}

// callShapes makes every kind of typed call and compares the answers with its own.
func callShapes(conn *grpc.ClientConn) {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	service := shapesService()
	requests := map[protoreflect.Name][]string{
		"Get": {`{"implicitText":"tri","implicitInt":3,"point":{"x":-1,"y":2,"label":"é"}}`},
		"Watch": {`{"implicitText":"w","explicitInt":3,"implicitInt":2,"point":{"x":7,"y":0}}`},
		"Upload": {`{"name":"a","points":[{"x":1,"y":1},{"x":2,"y":2}]}`, `{"name":"b"}`, `{"name":"c","points":[{"x":0,"y":0}]}`},
		"Talk": {`{"explicitText":"","packed":["18446744073709551615"]}`, `{"child":{"implicitReal":0.5},"choiceState":"STATE_ON"}`, `{}`},
	}
	call := func(method protoreflect.MethodDescriptor, inputs []*dynamicpb.Message) ([]*dynamicpb.Message, error) {
		path := fmt.Sprintf("/%s/%s", service.FullName(), method.Name())
		s, err := conn.NewStream(ctx, &grpc.StreamDesc{ServerStreams: true, ClientStreams: true}, path)
		check(err == nil, "%s: %v", path, err)
		for _, in := range inputs {
			data, err := proto.Marshal(in)
			check(err == nil && s.SendMsg(&data) == nil, "%s: %v", path, err)
		}
		s.CloseSend()
		var out []*dynamicpb.Message
		for {
			var data []byte
			err := s.RecvMsg(&data)
			if errors.Is(err, io.EOF) {
				return out, nil
			}
			if err != nil {
				return nil, err
			}
			one := dynamicpb.NewMessage(method.Output())
			check(proto.Unmarshal(data, one) == nil, "%s: the answer is damaged", path)
			out = append(out, one)
		}
	}
	for name, texts := range requests {
		method := service.Methods().ByName(name)
		var inputs []*dynamicpb.Message
		for _, text := range texts {
			in := dynamicpb.NewMessage(method.Input())
			err := protojson.Unmarshal([]byte(text), in)
			check(err == nil, "%s: %v", name, err)
			inputs = append(inputs, in)
		}
		wanted, err := answers(method, inputs)
		check(err == nil, "%s: %v", name, err)
		got, err := call(method, inputs)
		check(err == nil && len(got) == len(wanted), "%s: %v, %d answers", name, err, len(got))
		for i := range wanted {
			check(proto.Equal(got[i], wanted[i]), "%s: answer %d is %v", name, i, got[i])
		}
	}
	get := service.Methods().ByName("Get")
	_, err := call(get, []*dynamicpb.Message{dynamicpb.NewMessage(get.Input())})
	check(status.Code(err) == codes.InvalidArgument && status.Convert(err).Message() == "implicit_text is missing", "no name: %v", err)
	fmt.Println("ok")
}
