// Inspect kernel BTF without loading a BPF program or contacting Kubernetes.
package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"

	"github.com/cilium/ebpf/btf"
)

const maxBTFBytes = 64 << 20

type function struct {
	Name       string `json:"name"`
	Parameters int    `json:"parameters"`
	SocketArg  string `json:"socket_arg"`
	MessageArg string `json:"message_arg"`
	Return     string `json:"return"`
}

type inventory struct {
	SHA256    string     `json:"sha256"`
	Bytes     int        `json:"bytes"`
	Functions []function `json:"functions"`
	Error     string     `json:"error,omitempty"`
}

func main() {
	r, err := inspect(os.Stdin)
	if err != nil {
		r.Error = err.Error()
	}
	if err := json.NewEncoder(os.Stdout).Encode(r); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	if err != nil {
		os.Exit(1)
	}
}

func inspect(input io.Reader) (inventory, error) {
	r := inventory{}
	data, err := io.ReadAll(io.LimitReader(input, maxBTFBytes+1))
	if err != nil {
		return r, err
	}
	if len(data) > maxBTFBytes {
		return r, fmt.Errorf("BTF exceeds %d byte limit", maxBTFBytes)
	}
	sum := sha256.Sum256(data)
	r.SHA256, r.Bytes = hex.EncodeToString(sum[:]), len(data)
	spec, err := btf.LoadSpecFromReader(bytes.NewReader(data))
	if err != nil {
		return r, fmt.Errorf("parse BTF: %w", err)
	}
	for _, name := range []string{"tcp_sendmsg", "tcp_recvmsg"} {
		var f *btf.Func
		if err := spec.TypeByName(name, &f); err != nil {
			return r, fmt.Errorf("find %s: %w", name, err)
		}
		item, err := inspectFunction(f)
		if err != nil {
			return r, err
		}
		r.Functions = append(r.Functions, item)
	}
	return r, nil
}

func inspectFunction(f *btf.Func) (function, error) {
	r := function{Name: f.Name}
	p, ok := btf.UnderlyingType(f.Type).(*btf.FuncProto)
	if !ok || len(p.Params) < 3 {
		return r, fmt.Errorf("%s: expected I/O function prototype with at least 3 parameters", f.Name)
	}
	if !pointerToStruct(p.Params[0].Type, "sock") || !pointerToStruct(p.Params[1].Type, "msghdr") {
		return r, fmt.Errorf("%s: expected arg0 struct sock* and arg1 struct msghdr*", f.Name)
	}
	ret, ok := btf.UnderlyingType(p.Return).(*btf.Int)
	if !ok || ret.Size != 4 || ret.Encoding != btf.Signed {
		return r, fmt.Errorf("%s: expected signed 32-bit I/O return value", f.Name)
	}
	r.Parameters = len(p.Params)
	r.SocketArg, r.MessageArg, r.Return = "struct sock*", "struct msghdr*", "signed int32"
	return r, nil
}

func pointerToStruct(t btf.Type, name string) bool {
	p, ok := btf.UnderlyingType(t).(*btf.Pointer)
	if !ok {
		return false
	}
	s, ok := btf.UnderlyingType(p.Target).(*btf.Struct)
	return ok && s.Name == name && s.Size > 0
}
