package model

const (
	SemanticProtocolHTTP       = "http"
	SemanticProtocolGRPC       = "grpc"
	SemanticProtocolDNS        = "dns"
	SemanticProtocolRedis      = "redis"
	SemanticProtocolPostgreSQL = "postgresql"
	SemanticProtocolMySQL      = "mysql"
	SemanticProtocolKafka      = "kafka"
	SemanticProtocolAMQP       = "amqp"
	SemanticProtocolNATS       = "nats"
	SemanticProtocolMongoDB    = "mongodb"
	SemanticProtocolCassandra  = "cassandra"
	SemanticProtocolTCP        = "tcp"
)

type ProtocolCategory string

const (
	ProtocolCategoryHTTP     ProtocolCategory = "http"
	ProtocolCategoryGRPC     ProtocolCategory = "grpc"
	ProtocolCategoryDNS      ProtocolCategory = "dns"
	ProtocolCategoryCache    ProtocolCategory = "cache"
	ProtocolCategoryDatabase ProtocolCategory = "database"
	ProtocolCategoryQueue    ProtocolCategory = "queue"
	ProtocolCategoryDocument ProtocolCategory = "document"
	ProtocolCategoryTLS      ProtocolCategory = "tls"
)

type ProtocolEnableGroup string

const (
	ProtocolEnableGroupSQL       ProtocolEnableGroup = "sql"
	ProtocolEnableGroupKafka     ProtocolEnableGroup = "kafka"
	ProtocolEnableGroupAMQP      ProtocolEnableGroup = "amqp"
	ProtocolEnableGroupNATS      ProtocolEnableGroup = "nats"
	ProtocolEnableGroupMongo     ProtocolEnableGroup = "mongo"
	ProtocolEnableGroupCassandra ProtocolEnableGroup = "cassandra"
)

type ProtocolSpec struct {
	Protocol       Protocol
	SemanticLabel  string
	DisplayLabel   string
	Category       ProtocolCategory
	MainTracepoint bool
	DefaultEnabled bool
	EnableGroup    ProtocolEnableGroup
}

type SemanticResult uint32

const (
	SemanticResultUnknown SemanticResult = 0
	SemanticResultSuccess SemanticResult = 1
	SemanticResultError   SemanticResult = 2
)

var protocolRegistry = []ProtocolSpec{
	{Protocol: ProtoHTTP, SemanticLabel: SemanticProtocolHTTP, DisplayLabel: "HTTP", Category: ProtocolCategoryHTTP, MainTracepoint: true, DefaultEnabled: true},
	{Protocol: ProtoHTTP2, SemanticLabel: SemanticProtocolGRPC, DisplayLabel: "GRPC", Category: ProtocolCategoryGRPC, MainTracepoint: true, DefaultEnabled: true},
	{Protocol: ProtoDNS, SemanticLabel: SemanticProtocolDNS, DisplayLabel: "DNS", Category: ProtocolCategoryDNS, MainTracepoint: true, DefaultEnabled: true},
	{Protocol: ProtoRedis, SemanticLabel: SemanticProtocolRedis, DisplayLabel: "REDIS", Category: ProtocolCategoryCache, MainTracepoint: true, DefaultEnabled: true},
	{Protocol: ProtoPgSQL, SemanticLabel: SemanticProtocolPostgreSQL, DisplayLabel: "POSTGRESQL", Category: ProtocolCategoryDatabase, MainTracepoint: true, EnableGroup: ProtocolEnableGroupSQL},
	{Protocol: ProtoMySQL, SemanticLabel: SemanticProtocolMySQL, DisplayLabel: "MYSQL", Category: ProtocolCategoryDatabase, MainTracepoint: true, EnableGroup: ProtocolEnableGroupSQL},
	{Protocol: ProtoKafka, SemanticLabel: SemanticProtocolKafka, DisplayLabel: "KAFKA", Category: ProtocolCategoryQueue, MainTracepoint: true, EnableGroup: ProtocolEnableGroupKafka},
	{Protocol: ProtoAMQP, SemanticLabel: SemanticProtocolAMQP, DisplayLabel: "AMQP", Category: ProtocolCategoryQueue, MainTracepoint: true, EnableGroup: ProtocolEnableGroupAMQP},
	{Protocol: ProtoNATS, SemanticLabel: SemanticProtocolNATS, DisplayLabel: "NATS", Category: ProtocolCategoryQueue, MainTracepoint: true, EnableGroup: ProtocolEnableGroupNATS},
	{Protocol: ProtoMongo, SemanticLabel: SemanticProtocolMongoDB, DisplayLabel: "MONGO", Category: ProtocolCategoryDocument, MainTracepoint: true, EnableGroup: ProtocolEnableGroupMongo},
	{Protocol: ProtoCQL, SemanticLabel: SemanticProtocolCassandra, DisplayLabel: "CQL", Category: ProtocolCategoryDatabase, MainTracepoint: true, EnableGroup: ProtocolEnableGroupCassandra},
	{Protocol: ProtoTLS, DisplayLabel: "TLS", Category: ProtocolCategoryTLS, MainTracepoint: true, DefaultEnabled: true},
	{Protocol: ProtoGRPCHeader, SemanticLabel: SemanticProtocolGRPC, DisplayLabel: "GRPC_HDR", Category: ProtocolCategoryGRPC, DefaultEnabled: true},
}

var protocolSpecByBPF = func() map[Protocol]ProtocolSpec {
	out := make(map[Protocol]ProtocolSpec, len(protocolRegistry))
	for _, spec := range protocolRegistry {
		out[spec.Protocol] = spec
	}
	return out
}()

var semanticProtocolLabels, semanticProtocolLabelSet = buildSemanticProtocolLabels(protocolRegistry)

func buildSemanticProtocolLabels(registry []ProtocolSpec) ([]string, map[string]struct{}) {
	labels := make([]string, 0, len(registry))
	set := make(map[string]struct{}, len(registry))
	for _, spec := range registry {
		if spec.SemanticLabel == "" {
			continue
		}
		if _, ok := set[spec.SemanticLabel]; ok {
			continue
		}
		set[spec.SemanticLabel] = struct{}{}
		labels = append(labels, spec.SemanticLabel)
	}
	return labels, set
}

// ProtocolSpecs returns the product protocol registry in stable topology/API order.
func ProtocolSpecs() []ProtocolSpec {
	out := make([]ProtocolSpec, len(protocolRegistry))
	copy(out, protocolRegistry)
	return out
}

// ProtocolSpecByBPF returns registry metadata for a Pixie-compatible BPF protocol id.
func ProtocolSpecByBPF(protocol Protocol) (ProtocolSpec, bool) {
	spec, ok := protocolSpecByBPF[protocol]
	return spec, ok
}

// SemanticProtocolLabels returns protocol labels in stable topology/API order.
func SemanticProtocolLabels() []string {
	out := make([]string, len(semanticProtocolLabels))
	copy(out, semanticProtocolLabels)
	return out
}

// SemanticProtocolLabel returns the product-level semantic label for a BPF protocol.
func SemanticProtocolLabel(protocol Protocol) string {
	spec, ok := ProtocolSpecByBPF(protocol)
	if !ok {
		return ""
	}
	return spec.SemanticLabel
}

// IsSemanticProtocolLabel reports whether label is a known semantic protocol.
func IsSemanticProtocolLabel(label string) bool {
	_, ok := semanticProtocolLabelSet[label]
	return ok
}

// ProtocolAllowed reports whether a protocol should be accepted by the agent
// under the given opt-in groups.
func ProtocolAllowed(protocol Protocol, enabledGroups map[ProtocolEnableGroup]bool) bool {
	spec, ok := ProtocolSpecByBPF(protocol)
	if !ok {
		return false
	}
	if spec.DefaultEnabled {
		return true
	}
	return spec.EnableGroup != "" && enabledGroups[spec.EnableGroup]
}

// MainTracepointProtocols returns BPF protocols enabled in the main syscall
// tracepoint program for the given opt-in groups.
func MainTracepointProtocols(enabledGroups map[ProtocolEnableGroup]bool) []Protocol {
	out := make([]Protocol, 0, len(protocolRegistry))
	for _, spec := range protocolRegistry {
		if !spec.MainTracepoint {
			continue
		}
		if ProtocolAllowed(spec.Protocol, enabledGroups) {
			out = append(out, spec.Protocol)
		}
	}
	return out
}
