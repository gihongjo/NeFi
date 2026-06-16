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

func TestProtocolSpecsAreImmutable(t *testing.T) {
	specs := ProtocolSpecs()
	if len(specs) == 0 {
		t.Fatal("ProtocolSpecs returned no entries")
	}
	specs[0].SemanticLabel = "changed"
	if got := ProtocolSpecs()[0].SemanticLabel; got != SemanticProtocolHTTP {
		t.Fatalf("ProtocolSpecs returned mutable backing array, got first label %q", got)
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

func TestProtocolAllowedUsesDefaultAndOptInGroups(t *testing.T) {
	defaults := map[ProtocolEnableGroup]bool{}
	for _, protocol := range []Protocol{ProtoHTTP, ProtoHTTP2, ProtoDNS, ProtoRedis, ProtoTLS, ProtoGRPCHeader} {
		if !ProtocolAllowed(protocol, defaults) {
			t.Fatalf("ProtocolAllowed(%s) = false, want true by default", protocol)
		}
	}
	for _, protocol := range []Protocol{ProtoPgSQL, ProtoMySQL, ProtoKafka, ProtoAMQP, ProtoNATS, ProtoMongo, ProtoCQL} {
		if ProtocolAllowed(protocol, defaults) {
			t.Fatalf("ProtocolAllowed(%s) = true, want false without opt-in", protocol)
		}
	}

	enabled := map[ProtocolEnableGroup]bool{
		ProtocolEnableGroupSQL:       true,
		ProtocolEnableGroupKafka:     true,
		ProtocolEnableGroupAMQP:      true,
		ProtocolEnableGroupNATS:      true,
		ProtocolEnableGroupMongo:     true,
		ProtocolEnableGroupCassandra: true,
	}
	for _, protocol := range []Protocol{ProtoPgSQL, ProtoMySQL, ProtoKafka, ProtoAMQP, ProtoNATS, ProtoMongo, ProtoCQL} {
		if !ProtocolAllowed(protocol, enabled) {
			t.Fatalf("ProtocolAllowed(%s) = false, want true with opt-in", protocol)
		}
	}
	if ProtocolAllowed(ProtoMux, enabled) || ProtocolAllowed(ProtoUnknown, enabled) {
		t.Fatalf("unknown/non-product protocols should not be allowed")
	}
}

func TestMainTracepointProtocolsExcludesUprobeOnlyProtocols(t *testing.T) {
	defaults := MainTracepointProtocols(nil)
	for _, protocol := range []Protocol{ProtoHTTP, ProtoHTTP2, ProtoDNS, ProtoRedis, ProtoTLS} {
		if !protocolSliceContains(defaults, protocol) {
			t.Fatalf("MainTracepointProtocols defaults missing %s: %v", protocol, defaults)
		}
	}
	for _, protocol := range []Protocol{ProtoPgSQL, ProtoMySQL, ProtoKafka, ProtoAMQP, ProtoNATS, ProtoMongo, ProtoCQL, ProtoGRPCHeader} {
		if protocolSliceContains(defaults, protocol) {
			t.Fatalf("MainTracepointProtocols defaults should not include %s: %v", protocol, defaults)
		}
	}

	sql := MainTracepointProtocols(map[ProtocolEnableGroup]bool{ProtocolEnableGroupSQL: true})
	if !protocolSliceContains(sql, ProtoPgSQL) || !protocolSliceContains(sql, ProtoMySQL) {
		t.Fatalf("SQL opt-in should enable PostgreSQL/MySQL in main BPF protocols: %v", sql)
	}
	if protocolSliceContains(sql, ProtoKafka) {
		t.Fatalf("SQL opt-in should not enable Kafka: %v", sql)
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

func protocolSliceContains(protocols []Protocol, want Protocol) bool {
	for _, protocol := range protocols {
		if protocol == want {
			return true
		}
	}
	return false
}

func TestSemanticResultWireValues(t *testing.T) {
	if SemanticResultUnknown != 0 || SemanticResultSuccess != 1 || SemanticResultError != 2 {
		t.Fatalf("semantic result wire values changed: unknown=%d success=%d error=%d",
			SemanticResultUnknown, SemanticResultSuccess, SemanticResultError)
	}
}
