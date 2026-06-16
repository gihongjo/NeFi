package model

import (
	"reflect"
	"testing"
)

func TestSemanticProtocolLabels(t *testing.T) {
	want := []string{
		"http",
		"grpc",
		"dns",
		"redis",
		"postgresql",
		"mysql",
		"kafka",
		"amqp",
		"nats",
		"mongodb",
		"cassandra",
	}
	if got := SemanticProtocolLabels(); !reflect.DeepEqual(got, want) {
		t.Fatalf("SemanticProtocolLabels() = %+v, want %+v", got, want)
	}

	labels := SemanticProtocolLabels()
	labels[0] = "changed"
	if got := SemanticProtocolLabels()[0]; got != SemanticProtocolHTTP {
		t.Fatalf("SemanticProtocolLabels returned mutable backing array, got first label %q", got)
	}
}

func TestSemanticProtocolLabel(t *testing.T) {
	tests := []struct {
		protocol Protocol
		want     string
	}{
		{ProtoHTTP, SemanticProtocolHTTP},
		{ProtoHTTP2, SemanticProtocolGRPC},
		{ProtoGRPCHeader, SemanticProtocolGRPC},
		{ProtoDNS, SemanticProtocolDNS},
		{ProtoRedis, SemanticProtocolRedis},
		{ProtoPgSQL, SemanticProtocolPostgreSQL},
		{ProtoMySQL, SemanticProtocolMySQL},
		{ProtoKafka, SemanticProtocolKafka},
		{ProtoAMQP, SemanticProtocolAMQP},
		{ProtoNATS, SemanticProtocolNATS},
		{ProtoMongo, SemanticProtocolMongoDB},
		{ProtoCQL, SemanticProtocolCassandra},
		{ProtoTLS, ""},
		{ProtoUnknown, ""},
	}
	for _, tc := range tests {
		if got := SemanticProtocolLabel(tc.protocol); got != tc.want {
			t.Fatalf("SemanticProtocolLabel(%s) = %q, want %q", tc.protocol, got, tc.want)
		}
	}
}

func TestIsSemanticProtocolLabel(t *testing.T) {
	for _, label := range SemanticProtocolLabels() {
		if !IsSemanticProtocolLabel(label) {
			t.Fatalf("IsSemanticProtocolLabel(%q) = false, want true", label)
		}
	}
	if IsSemanticProtocolLabel(SemanticProtocolTCP) {
		t.Fatalf("TCP should stay a connection hint label, not a semantic protocol")
	}
	if IsSemanticProtocolLabel("tls") {
		t.Fatalf("TLS should stay an observation path, not a semantic protocol")
	}
}

func TestSemanticResultWireValues(t *testing.T) {
	if SemanticResultUnknown != 0 || SemanticResultSuccess != 1 || SemanticResultError != 2 {
		t.Fatalf("semantic result wire values changed: unknown=%d success=%d error=%d",
			SemanticResultUnknown, SemanticResultSuccess, SemanticResultError)
	}
}
