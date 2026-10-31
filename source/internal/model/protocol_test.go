package model

import (
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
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
	for _, spec := range specs {
		if len(spec.AttributeKeys) == 0 {
			continue
		}
		spec.AttributeKeys[0] = "changed"
		if got := SemanticProtocolAttributeKeys(spec.SemanticLabel)[0]; got == "changed" {
			t.Fatalf("ProtocolSpecs returned mutable attribute keys for %q", spec.SemanticLabel)
		}
		return
	}
	t.Fatal("ProtocolSpecs returned no protocol attribute keys to verify")
}

func TestProtocolSpecByBPFIsImmutable(t *testing.T) {
	spec, ok := ProtocolSpecByBPF(ProtoDNS)
	if !ok {
		t.Fatal("ProtocolSpecByBPF(ProtoDNS) not found")
	}
	spec.AttributeKeys[0] = "changed"
	got, ok := ProtocolSpecByBPF(ProtoDNS)
	if !ok {
		t.Fatal("ProtocolSpecByBPF(ProtoDNS) not found after mutation")
	}
	if got.AttributeKeys[0] == "changed" {
		t.Fatalf("ProtocolSpecByBPF returned mutable attribute keys: %+v", got.AttributeKeys)
	}
}

func TestProtocolSpecsSeparateDisplayAndFilterLabels(t *testing.T) {
	postgres := mustProtocolSpec(t, ProtoPgSQL)
	if postgres.DisplayLabel != "SQL" || postgres.FilterLabel != "PostgreSQL" {
		t.Fatalf("PostgreSQL labels = display %q filter %q, want SQL/PostgreSQL", postgres.DisplayLabel, postgres.FilterLabel)
	}
	mysql := mustProtocolSpec(t, ProtoMySQL)
	if mysql.DisplayLabel != "SQL" || mysql.FilterLabel != "MySQL" {
		t.Fatalf("MySQL labels = display %q filter %q, want SQL/MySQL", mysql.DisplayLabel, mysql.FilterLabel)
	}
	kafka := mustProtocolSpec(t, ProtoKafka)
	if kafka.DisplayLabel != "KAFKA" || kafka.FilterLabel != "" {
		t.Fatalf("Kafka labels = display %q filter %q, want KAFKA/empty", kafka.DisplayLabel, kafka.FilterLabel)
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
	for _, protocol := range []Protocol{ProtoHTTP, ProtoHTTP2, ProtoDNS, ProtoRedis} {
		if !ProtocolAllowed(protocol, defaults) {
			t.Fatalf("ProtocolAllowed(%s) = false, want true by default", protocol)
		}
	}
	for _, protocol := range []Protocol{ProtoPgSQL, ProtoMySQL, ProtoKafka, ProtoAMQP, ProtoNATS, ProtoMongo, ProtoCQL, ProtoTLS, ProtoGRPCHeader} {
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
	for _, protocol := range []Protocol{ProtoHTTP, ProtoHTTP2, ProtoDNS, ProtoRedis} {
		if !protocolSliceContains(defaults, protocol) {
			t.Fatalf("MainTracepointProtocols defaults missing %s: %v", protocol, defaults)
		}
	}
	for _, protocol := range []Protocol{ProtoPgSQL, ProtoMySQL, ProtoKafka, ProtoAMQP, ProtoNATS, ProtoMongo, ProtoCQL, ProtoTLS, ProtoGRPCHeader} {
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

func TestProtocolEnableMask(t *testing.T) {
	mask, err := ProtocolEnableMask([]Protocol{ProtoUnknown, ProtoHTTP, ProtoDNS})
	if err != nil {
		t.Fatalf("ProtocolEnableMask returned error: %v", err)
	}
	if maskHasProtocol(mask, ProtoUnknown) {
		t.Fatalf("ProtoUnknown should not set bit zero: mask=%#x", mask)
	}
	for _, protocol := range []Protocol{ProtoHTTP, ProtoDNS} {
		if !maskHasProtocol(mask, protocol) {
			t.Fatalf("ProtocolEnableMask missing %s in mask %#x", protocol, mask)
		}
	}
	if maskHasProtocol(mask, ProtoRedis) {
		t.Fatalf("ProtocolEnableMask unexpectedly enabled Redis in mask %#x", mask)
	}

	if _, err := ProtocolEnableMask([]Protocol{Protocol(64)}); err == nil {
		t.Fatalf("ProtocolEnableMask should reject protocols that do not fit in uint64")
	}
}

func TestMainTracepointProtocolMaskHonorsOptInGroups(t *testing.T) {
	defaultMask, err := ProtocolEnableMask(MainTracepointProtocols(nil))
	if err != nil {
		t.Fatalf("default ProtocolEnableMask returned error: %v", err)
	}
	for _, protocol := range []Protocol{ProtoHTTP, ProtoHTTP2, ProtoDNS, ProtoRedis} {
		if !maskHasProtocol(defaultMask, protocol) {
			t.Fatalf("default main tracepoint mask missing %s: %#x", protocol, defaultMask)
		}
	}
	for _, protocol := range []Protocol{ProtoPgSQL, ProtoMySQL, ProtoKafka, ProtoAMQP, ProtoNATS, ProtoMongo, ProtoCQL, ProtoTLS, ProtoGRPCHeader} {
		if maskHasProtocol(defaultMask, protocol) {
			t.Fatalf("default main tracepoint mask should not include %s: %#x", protocol, defaultMask)
		}
	}

	enabledMask, err := ProtocolEnableMask(MainTracepointProtocols(map[ProtocolEnableGroup]bool{
		ProtocolEnableGroupSQL:   true,
		ProtocolEnableGroupKafka: true,
	}))
	if err != nil {
		t.Fatalf("enabled ProtocolEnableMask returned error: %v", err)
	}
	for _, protocol := range []Protocol{ProtoPgSQL, ProtoMySQL, ProtoKafka} {
		if !maskHasProtocol(enabledMask, protocol) {
			t.Fatalf("enabled main tracepoint mask missing %s: %#x", protocol, enabledMask)
		}
	}
	for _, protocol := range []Protocol{ProtoAMQP, ProtoNATS, ProtoMongo, ProtoCQL, ProtoTLS, ProtoGRPCHeader} {
		if maskHasProtocol(enabledMask, protocol) {
			t.Fatalf("enabled main tracepoint mask unexpectedly includes %s: %#x", protocol, enabledMask)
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

func TestSemanticProtocolAttributeKeys(t *testing.T) {
	tests := []struct {
		protocol string
		want     []string
	}{
		{SemanticProtocolHTTP, nil},
		{SemanticProtocolGRPC, nil},
		{SemanticProtocolDNS, []string{"qtype", "rcode", "truncated"}},
		{SemanticProtocolRedis, []string{"command", "key_shape", "key_count", "status", "truncated"}},
		{SemanticProtocolPostgreSQL, []string{"operation", "command", "table", "status", "truncated"}},
		{SemanticProtocolMySQL, []string{"operation", "command", "table", "status", "truncated"}},
		{SemanticProtocolKafka, []string{"api", "direction", "topic", "status", "truncated"}},
		{SemanticProtocolAMQP, []string{"method", "direction", "exchange", "routing_key", "status", "status_code", "truncated"}},
		{SemanticProtocolNATS, []string{"command", "direction", "subject", "reply_to", "queue", "status", "truncated"}},
		{SemanticProtocolMongoDB, []string{"command", "database", "collection", "status", "truncated"}},
		{SemanticProtocolCassandra, []string{"operation", "keyspace", "table", "status", "truncated"}},
		{SemanticProtocolTCP, nil},
		{"unknown", nil},
	}
	for _, tc := range tests {
		if got := SemanticProtocolAttributeKeys(tc.protocol); !reflect.DeepEqual(got, tc.want) {
			t.Fatalf("SemanticProtocolAttributeKeys(%q) = %+v, want %+v", tc.protocol, got, tc.want)
		}
	}

	keys := SemanticProtocolAttributeKeys(SemanticProtocolDNS)
	keys[0] = "changed"
	if got := SemanticProtocolAttributeKeys(SemanticProtocolDNS)[0]; got != "qtype" {
		t.Fatalf("SemanticProtocolAttributeKeys returned mutable backing array, got first key %q", got)
	}
}

func TestSemanticProtocolParserAndRedactionPolicy(t *testing.T) {
	tests := []struct {
		protocol        Protocol
		parserPackage   string
		redactionPolicy ProtocolRedactionPolicy
	}{
		{ProtoHTTP, "internal/semantic/httpparse", ProtocolRedactionPathOnly},
		{ProtoHTTP2, "internal/semantic/http2parse", ProtocolRedactionPathOnly},
		{ProtoGRPCHeader, "internal/semantic/grpcparse", ProtocolRedactionPathOnly},
		{ProtoDNS, "internal/semantic/dnsparse", ProtocolRedactionMetadataOnly},
		{ProtoRedis, "internal/semantic/redisparse", ProtocolRedactionMetadataOnly},
		{ProtoPgSQL, "internal/semantic/pgsqlparse", ProtocolRedactionMetadataOnly},
		{ProtoMySQL, "internal/semantic/mysqlparse", ProtocolRedactionMetadataOnly},
		{ProtoKafka, "internal/semantic/kafkaparse", ProtocolRedactionMetadataOnly},
		{ProtoAMQP, "internal/semantic/amqpparse", ProtocolRedactionMetadataOnly},
		{ProtoNATS, "internal/semantic/natsparse", ProtocolRedactionMetadataOnly},
		{ProtoMongo, "internal/semantic/mongoparse", ProtocolRedactionMetadataOnly},
		{ProtoCQL, "internal/semantic/cqlparse", ProtocolRedactionMetadataOnly},
		{ProtoTLS, "", ""},
	}
	for _, tc := range tests {
		spec := mustProtocolSpec(t, tc.protocol)
		if spec.ParserPackage != tc.parserPackage {
			t.Fatalf("ProtocolSpecByBPF(%s).ParserPackage = %q, want %q", tc.protocol, spec.ParserPackage, tc.parserPackage)
		}
		if spec.RedactionPolicy != tc.redactionPolicy {
			t.Fatalf("ProtocolSpecByBPF(%s).RedactionPolicy = %q, want %q", tc.protocol, spec.RedactionPolicy, tc.redactionPolicy)
		}
	}

	helperTests := []struct {
		label           string
		parserPackage   string
		redactionPolicy ProtocolRedactionPolicy
	}{
		{SemanticProtocolHTTP, "internal/semantic/httpparse", ProtocolRedactionPathOnly},
		{SemanticProtocolGRPC, "internal/semantic/http2parse", ProtocolRedactionPathOnly},
		{SemanticProtocolDNS, "internal/semantic/dnsparse", ProtocolRedactionMetadataOnly},
		{SemanticProtocolRedis, "internal/semantic/redisparse", ProtocolRedactionMetadataOnly},
		{SemanticProtocolPostgreSQL, "internal/semantic/pgsqlparse", ProtocolRedactionMetadataOnly},
		{SemanticProtocolMySQL, "internal/semantic/mysqlparse", ProtocolRedactionMetadataOnly},
		{SemanticProtocolKafka, "internal/semantic/kafkaparse", ProtocolRedactionMetadataOnly},
		{SemanticProtocolAMQP, "internal/semantic/amqpparse", ProtocolRedactionMetadataOnly},
		{SemanticProtocolNATS, "internal/semantic/natsparse", ProtocolRedactionMetadataOnly},
		{SemanticProtocolMongoDB, "internal/semantic/mongoparse", ProtocolRedactionMetadataOnly},
		{SemanticProtocolCassandra, "internal/semantic/cqlparse", ProtocolRedactionMetadataOnly},
		{SemanticProtocolTCP, "", ""},
		{"tls", "", ""},
		{"unknown", "", ""},
	}
	for _, tc := range helperTests {
		if got := SemanticProtocolParserPackage(tc.label); got != tc.parserPackage {
			t.Fatalf("SemanticProtocolParserPackage(%q) = %q, want %q", tc.label, got, tc.parserPackage)
		}
		if got := SemanticProtocolRedactionPolicy(tc.label); got != tc.redactionPolicy {
			t.Fatalf("SemanticProtocolRedactionPolicy(%q) = %q, want %q", tc.label, got, tc.redactionPolicy)
		}
	}
}

func TestSemanticProtocolSpecsHaveRequiredPolicies(t *testing.T) {
	for _, spec := range ProtocolSpecs() {
		if spec.SemanticLabel == "" {
			continue
		}
		if spec.ParserPackage == "" {
			t.Fatalf("%s semantic protocol %q is missing parser package", spec.Protocol, spec.SemanticLabel)
		}
		if spec.RedactionPolicy == "" {
			t.Fatalf("%s semantic protocol %q is missing redaction policy", spec.Protocol, spec.SemanticLabel)
		}
		if spec.OperationResourceKeyLimit != SemanticOperationResourceKeyLimit {
			t.Fatalf("%s semantic protocol %q key limit = %d, want %d", spec.Protocol, spec.SemanticLabel, spec.OperationResourceKeyLimit, SemanticOperationResourceKeyLimit)
		}
		switch spec.RedactionPolicy {
		case ProtocolRedactionPathOnly:
			if spec.SemanticLabel != SemanticProtocolHTTP && spec.SemanticLabel != SemanticProtocolGRPC {
				t.Fatalf("%s semantic protocol %q uses path-only redaction outside HTTP/gRPC", spec.Protocol, spec.SemanticLabel)
			}
		case ProtocolRedactionMetadataOnly:
			if spec.SemanticLabel == SemanticProtocolHTTP || spec.SemanticLabel == SemanticProtocolGRPC {
				t.Fatalf("%s semantic protocol %q should stay path-only, got metadata-only", spec.Protocol, spec.SemanticLabel)
			}
		default:
			t.Fatalf("%s semantic protocol %q has unknown redaction policy %q", spec.Protocol, spec.SemanticLabel, spec.RedactionPolicy)
		}
	}
}

func TestSemanticProtocolParserPackagesExist(t *testing.T) {
	_, filename, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("runtime.Caller failed")
	}
	repoRoot := filepath.Clean(filepath.Join(filepath.Dir(filename), "..", ".."))

	for _, spec := range ProtocolSpecs() {
		if spec.ParserPackage == "" {
			continue
		}
		parserDir := filepath.Join(repoRoot, filepath.FromSlash(spec.ParserPackage))
		info, err := os.Stat(parserDir)
		if err != nil {
			t.Fatalf("%s parser package %q does not exist at %s: %v", spec.Protocol, spec.ParserPackage, parserDir, err)
		}
		if !info.IsDir() {
			t.Fatalf("%s parser package %q is not a directory: %s", spec.Protocol, spec.ParserPackage, parserDir)
		}

		entries, err := os.ReadDir(parserDir)
		if err != nil {
			t.Fatalf("read parser package %q: %v", spec.ParserPackage, err)
		}
		hasProductGo := false
		for _, entry := range entries {
			if entry.IsDir() {
				continue
			}
			name := entry.Name()
			if strings.HasSuffix(name, ".go") && !strings.HasSuffix(name, "_test.go") {
				hasProductGo = true
				break
			}
		}
		if !hasProductGo {
			t.Fatalf("%s parser package %q has no non-test Go files", spec.Protocol, spec.ParserPackage)
		}
	}
}

func TestSemanticProtocolOperationResourceKeyLimit(t *testing.T) {
	for _, label := range SemanticProtocolLabels() {
		if got := SemanticProtocolOperationResourceKeyLimit(label); got != SemanticOperationResourceKeyLimit {
			t.Fatalf("SemanticProtocolOperationResourceKeyLimit(%q) = %d, want %d", label, got, SemanticOperationResourceKeyLimit)
		}
	}

	for _, protocol := range []Protocol{
		ProtoHTTP,
		ProtoHTTP2,
		ProtoDNS,
		ProtoRedis,
		ProtoPgSQL,
		ProtoMySQL,
		ProtoKafka,
		ProtoAMQP,
		ProtoNATS,
		ProtoMongo,
		ProtoCQL,
		ProtoGRPCHeader,
	} {
		spec := mustProtocolSpec(t, protocol)
		if spec.OperationResourceKeyLimit != SemanticOperationResourceKeyLimit {
			t.Fatalf("ProtocolSpecByBPF(%s).OperationResourceKeyLimit = %d, want %d", protocol, spec.OperationResourceKeyLimit, SemanticOperationResourceKeyLimit)
		}
	}

	tls := mustProtocolSpec(t, ProtoTLS)
	if tls.OperationResourceKeyLimit != 0 {
		t.Fatalf("TLS operation/resource key limit = %d, want 0", tls.OperationResourceKeyLimit)
	}
	for _, label := range []string{SemanticProtocolTCP, "tls", "unknown"} {
		if got := SemanticProtocolOperationResourceKeyLimit(label); got != 0 {
			t.Fatalf("SemanticProtocolOperationResourceKeyLimit(%q) = %d, want 0", label, got)
		}
	}
}

func TestRangeSemanticProtocolAttributeKeys(t *testing.T) {
	var got []string
	ok := RangeSemanticProtocolAttributeKeys(SemanticProtocolKafka, func(key string) bool {
		got = append(got, key)
		return true
	})
	want := []string{"api", "direction", "topic", "status", "truncated"}
	if !ok || !reflect.DeepEqual(got, want) {
		t.Fatalf("RangeSemanticProtocolAttributeKeys(kafka) ok=%v keys=%+v, want %+v", ok, got, want)
	}

	calls := 0
	ok = RangeSemanticProtocolAttributeKeys(SemanticProtocolKafka, func(key string) bool {
		calls++
		return false
	})
	if !ok || calls != 1 {
		t.Fatalf("RangeSemanticProtocolAttributeKeys stop ok=%v calls=%d, want ok=true calls=1", ok, calls)
	}

	if RangeSemanticProtocolAttributeKeys(SemanticProtocolHTTP, func(string) bool { return true }) {
		t.Fatalf("HTTP has no protocol-specific attribute allowlist")
	}
	if RangeSemanticProtocolAttributeKeys("unknown", func(string) bool { return true }) {
		t.Fatalf("unknown protocol should not have attribute keys")
	}
	if RangeSemanticProtocolAttributeKeys(SemanticProtocolKafka, nil) {
		t.Fatalf("nil callback should not be accepted")
	}
}

func TestFilterSemanticProtocolAttributes(t *testing.T) {
	longTopic := strings.Repeat("orders-", 30)
	got := FilterSemanticProtocolAttributes(SemanticProtocolKafka, map[string]string{
		"api":       " PRODUCE ",
		"topic":     longTopic,
		"payload":   "secret-record",
		"key":       "secret-key",
		"direction": "",
	})
	if got["api"] != "PRODUCE" {
		t.Fatalf("api = %q, want trimmed PRODUCE in %+v", got["api"], got)
	}
	if _, ok := got["payload"]; ok {
		t.Fatalf("payload key should be filtered: %+v", got)
	}
	if _, ok := got["key"]; ok {
		t.Fatalf("key should be filtered for kafka: %+v", got)
	}
	if _, ok := got["direction"]; ok {
		t.Fatalf("empty direction should be filtered: %+v", got)
	}
	if len(got["topic"]) <= SemanticAttributeValueLimit || !strings.HasSuffix(got["topic"], "...") {
		t.Fatalf("topic was not capped: len=%d value=%q", len(got["topic"]), got["topic"])
	}

	got["api"] = "changed"
	if again := FilterSemanticProtocolAttributes(SemanticProtocolKafka, map[string]string{"api": "PRODUCE"}); again["api"] != "PRODUCE" {
		t.Fatalf("FilterSemanticProtocolAttributes returned mutable state: %+v", again)
	}
	if got := FilterSemanticProtocolAttributes(SemanticProtocolHTTP, map[string]string{"body": "secret"}); got != nil {
		t.Fatalf("HTTP semantic attributes should be filtered by default: %+v", got)
	}

	redis := FilterSemanticProtocolAttributes(SemanticProtocolRedis, map[string]string{
		"command":   "GET",
		"key":       "tenant:raw-key",
		"key_shape": "key:len<=16",
		"key_count": "1",
		"value":     "secret-value",
	})
	if redis["command"] != "GET" || redis["key_shape"] != "key:len<=16" || redis["key_count"] != "1" {
		t.Fatalf("redis allowed attributes were not preserved: %+v", redis)
	}
	if _, ok := redis["key"]; ok {
		t.Fatalf("redis raw key should be filtered: %+v", redis)
	}
	if _, ok := redis["value"]; ok {
		t.Fatalf("redis value should be filtered: %+v", redis)
	}

	nats := FilterSemanticProtocolAttributes(SemanticProtocolNATS, map[string]string{
		"command":  "REQUEST",
		"subject":  "svc.lookup",
		"reply_to": "_INBOX.reply.1",
		"status":   "OK",
		"body":     "secret-value",
	})
	if nats["status"] != "OK" || nats["reply_to"] != "_INBOX.reply.1" {
		t.Fatalf("nats allowed attributes were not preserved: %+v", nats)
	}
	if _, ok := nats["body"]; ok {
		t.Fatalf("nats body should be filtered: %+v", nats)
	}

	metadataOnlyCases := []struct {
		name      string
		protocol  string
		attrs     map[string]string
		wantAttrs map[string]string
		forbidden []string
	}{
		{
			name:     "kafka",
			protocol: SemanticProtocolKafka,
			attrs: map[string]string{
				"api":       "PRODUCE",
				"direction": "producer",
				"topic":     "orders",
				"status":    "OK",
				"payload":   "secret-record",
				"key":       "raw-key",
			},
			wantAttrs: map[string]string{"api": "PRODUCE", "direction": "producer", "topic": "orders", "status": "OK"},
			forbidden: []string{"payload", "key"},
		},
		{
			name:     "amqp",
			protocol: SemanticProtocolAMQP,
			attrs: map[string]string{
				"method":      "PUBLISH",
				"direction":   "producer",
				"exchange":    "events",
				"routing_key": "orders.created",
				"status":      "ACK",
				"status_code": "0",
				"body":        "secret-body",
				"headers":     "token",
				"channel":     "1",
			},
			wantAttrs: map[string]string{"method": "PUBLISH", "direction": "producer", "exchange": "events", "routing_key": "orders.created", "status": "ACK", "status_code": "0"},
			forbidden: []string{"body", "headers", "channel"},
		},
		{
			name:     "mongodb",
			protocol: SemanticProtocolMongoDB,
			attrs: map[string]string{
				"command":    "FIND",
				"database":   "shop",
				"collection": "orders",
				"status":     "OK",
				"document":   "secret-document",
				"filter":     "token",
			},
			wantAttrs: map[string]string{"command": "FIND", "database": "shop", "collection": "orders", "status": "OK"},
			forbidden: []string{"document", "filter"},
		},
		{
			name:     "cassandra",
			protocol: SemanticProtocolCassandra,
			attrs: map[string]string{
				"operation": "SELECT",
				"keyspace":  "shop",
				"table":     "orders",
				"status":    "OK",
				"query":     "SELECT secret",
			},
			wantAttrs: map[string]string{"operation": "SELECT", "keyspace": "shop", "table": "orders", "status": "OK"},
			forbidden: []string{"query"},
		},
	}
	for _, tc := range metadataOnlyCases {
		got := FilterSemanticProtocolAttributes(tc.protocol, tc.attrs)
		for key, want := range tc.wantAttrs {
			if got[key] != want {
				t.Fatalf("%s attribute %s = %q, want %q in %+v", tc.name, key, got[key], want, got)
			}
		}
		for _, key := range tc.forbidden {
			if _, ok := got[key]; ok {
				t.Fatalf("%s forbidden attribute %s should be filtered: %+v", tc.name, key, got)
			}
		}
	}
}

func TestFilterSemanticFieldValue(t *testing.T) {
	if got := FilterSemanticFieldValue("  topic:orders  "); got != "topic:orders" {
		t.Fatalf("FilterSemanticFieldValue trimmed value = %q, want topic:orders", got)
	}
	if got := FilterSemanticFieldValue("   "); got != "" {
		t.Fatalf("FilterSemanticFieldValue whitespace = %q, want empty", got)
	}

	longValue := strings.Repeat("segment-", 80)
	got := FilterSemanticFieldValue(longValue)
	if len(got) <= SemanticFieldValueLimit || !strings.HasSuffix(got, "...") {
		t.Fatalf("FilterSemanticFieldValue did not cap long value: len=%d value=%q", len(got), got)
	}
}

func TestFilterHTTPPath(t *testing.T) {
	if got := FilterHTTPPath(" /api/users?token=secret "); got != "/api/users" {
		t.Fatalf("FilterHTTPPath query = %q, want /api/users", got)
	}
	if got := FilterHTTPPath("http://example.com/api/users?token=secret"); got != "/api/users" {
		t.Fatalf("FilterHTTPPath absolute-form = %q, want /api/users", got)
	}
	if got := FilterHTTPPath("?token=secret"); got != "/" {
		t.Fatalf("FilterHTTPPath empty query target = %q, want /", got)
	}
	longValue := "/" + strings.Repeat("segment-", 80)
	got := FilterHTTPPath(longValue + "?token=secret")
	if len(got) <= SemanticFieldValueLimit || !strings.HasSuffix(got, "...") {
		t.Fatalf("FilterHTTPPath did not cap long path: len=%d value=%q", len(got), got)
	}
	if strings.Contains(got, "secret") {
		t.Fatalf("FilterHTTPPath leaked query: %q", got)
	}
}

func TestFilterGRPCPath(t *testing.T) {
	if got := FilterGRPCPath(" /pkg.Service/Call?token=secret "); got != "/pkg.Service/Call" {
		t.Fatalf("FilterGRPCPath query = %q, want /pkg.Service/Call", got)
	}
	if got := FilterGRPCPath("pkg.Service/Call"); got != "" {
		t.Fatalf("FilterGRPCPath relative = %q, want empty", got)
	}
	longValue := "/" + strings.Repeat("segment-", 80)
	got := FilterGRPCPath(longValue + "?token=secret")
	if len(got) <= SemanticFieldValueLimit || !strings.HasSuffix(got, "...") {
		t.Fatalf("FilterGRPCPath did not cap long path: len=%d value=%q", len(got), got)
	}
	if strings.Contains(got, "secret") {
		t.Fatalf("FilterGRPCPath leaked query: %q", got)
	}
}

func TestIsValidGRPCStatus(t *testing.T) {
	for _, status := range []int32{0, 1, 14, 16} {
		if !IsValidGRPCStatus(status) {
			t.Fatalf("IsValidGRPCStatus(%d) = false, want true", status)
		}
	}
	for _, status := range []int32{-1, 17, 18} {
		if IsValidGRPCStatus(status) {
			t.Fatalf("IsValidGRPCStatus(%d) = true, want false", status)
		}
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

func maskHasProtocol(mask uint64, protocol Protocol) bool {
	if protocol >= 64 {
		return false
	}
	return mask&(uint64(1)<<uint(protocol)) != 0
}

func mustProtocolSpec(t *testing.T, protocol Protocol) ProtocolSpec {
	t.Helper()
	spec, ok := ProtocolSpecByBPF(protocol)
	if !ok {
		t.Fatalf("ProtocolSpecByBPF(%s) not found", protocol)
	}
	return spec
}

func TestSemanticResultWireValues(t *testing.T) {
	if SemanticResultUnknown != 0 || SemanticResultSuccess != 1 || SemanticResultError != 2 || SemanticResultObserved != 3 {
		t.Fatalf("semantic result wire values changed: unknown=%d success=%d error=%d observed=%d",
			SemanticResultUnknown, SemanticResultSuccess, SemanticResultError, SemanticResultObserved)
	}
}

func TestIsKnownSemanticResult(t *testing.T) {
	for _, value := range []uint32{
		uint32(SemanticResultUnknown),
		uint32(SemanticResultSuccess),
		uint32(SemanticResultError),
		uint32(SemanticResultObserved),
	} {
		if !IsKnownSemanticResult(value) {
			t.Fatalf("IsKnownSemanticResult(%d) = false, want true", value)
		}
	}
	for _, value := range []uint32{4, 99, 1<<31 - 1} {
		if IsKnownSemanticResult(value) {
			t.Fatalf("IsKnownSemanticResult(%d) = true, want false", value)
		}
	}
}

func TestOnlyConfirmedSemanticResultsAreCompleted(t *testing.T) {
	for _, value := range []uint32{0, 1, 2, 3, 4, 99} {
		if got := IsCompletedSemanticResult(value); got != (value == 1 || value == 2) {
			t.Fatalf("IsCompletedSemanticResult(%d)=%v", value, got)
		}
	}
}
