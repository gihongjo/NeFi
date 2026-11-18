package main

import (
	"bytes"
	"strings"
	"testing"

	"github.com/cilium/ebpf/btf"
)

func fixture(name string, argc int) *btf.Func {
	p := &btf.FuncProto{Return: &btf.Int{Name: "int", Size: 4, Encoding: btf.Signed}}
	p.Params = append(p.Params,
		btf.FuncParam{Name: "sk", Type: &btf.Pointer{Target: &btf.Struct{Name: "sock", Size: 16}}},
		btf.FuncParam{Name: "msg", Type: &btf.Pointer{Target: &btf.Struct{Name: "msghdr", Size: 16}}},
	)
	for len(p.Params) < argc {
		p.Params = append(p.Params, btf.FuncParam{Type: &btf.Int{Name: "int", Size: 4, Encoding: btf.Signed}})
	}
	return &btf.Func{Name: name, Type: p, Linkage: btf.GlobalFunc}
}

func TestInspectBTFWithoutKernelAccess(t *testing.T) {
	b, err := btf.NewBuilder([]btf.Type{fixture("tcp_sendmsg", 3), fixture("tcp_recvmsg", 6)})
	if err != nil {
		t.Fatal(err)
	}
	data, err := b.Marshal(nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	r, err := inspect(bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	if len(r.SHA256) != 64 || r.Bytes != len(data) || len(r.Functions) != 2 || r.Functions[1].Parameters != 6 {
		t.Fatalf("unexpected inventory: %+v", r)
	}
	if _, err := inspect(strings.NewReader("not BTF")); err == nil {
		t.Fatal("accepted malformed input")
	}
}

func TestFunctionShapeIsNotAssumedFromName(t *testing.T) {
	for _, argc := range []int{5, 6} {
		if r, err := inspectFunction(fixture("tcp_recvmsg", argc)); err != nil || r.Parameters != argc {
			t.Fatalf("valid signature %d: %+v %v", argc, r, err)
		}
	}
	for _, name := range []string{"not-function", "short", "not-sock", "not-pointer", "forward-declaration", "unsigned-return"} {
		t.Run(name, func(t *testing.T) {
			f := fixture("tcp_sendmsg", 3)
			p := f.Type.(*btf.FuncProto)
			switch name {
			case "not-function":
				f.Type = &btf.Int{Size: 4}
			case "short":
				p.Params = p.Params[:1]
			case "not-sock":
				p.Params[0].Type = &btf.Pointer{Target: &btf.Struct{Name: "socket", Size: 16}}
			case "not-pointer":
				p.Params[0].Type = &btf.Int{Size: 8}
			case "forward-declaration":
				p.Params[0].Type = &btf.Pointer{Target: &btf.Fwd{Name: "sock"}}
			case "unsigned-return":
				p.Return = &btf.Int{Size: 4, Encoding: btf.Unsigned}
			}
			if _, err := inspectFunction(f); err == nil {
				t.Fatal("accepted incompatible I/O prototype")
			}
		})
	}
}
