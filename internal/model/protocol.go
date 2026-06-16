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

type SemanticResult uint32

const (
	SemanticResultUnknown SemanticResult = 0
	SemanticResultSuccess SemanticResult = 1
	SemanticResultError   SemanticResult = 2
)

var semanticProtocolOrder = []string{
	SemanticProtocolHTTP,
	SemanticProtocolGRPC,
	SemanticProtocolDNS,
	SemanticProtocolRedis,
	SemanticProtocolPostgreSQL,
	SemanticProtocolMySQL,
	SemanticProtocolKafka,
	SemanticProtocolAMQP,
	SemanticProtocolNATS,
	SemanticProtocolMongoDB,
	SemanticProtocolCassandra,
}

var bpfProtocolLabels = map[Protocol]string{
	ProtoHTTP:       SemanticProtocolHTTP,
	ProtoHTTP2:      SemanticProtocolGRPC,
	ProtoMySQL:      SemanticProtocolMySQL,
	ProtoCQL:        SemanticProtocolCassandra,
	ProtoPgSQL:      SemanticProtocolPostgreSQL,
	ProtoDNS:        SemanticProtocolDNS,
	ProtoRedis:      SemanticProtocolRedis,
	ProtoNATS:       SemanticProtocolNATS,
	ProtoMongo:      SemanticProtocolMongoDB,
	ProtoKafka:      SemanticProtocolKafka,
	ProtoAMQP:       SemanticProtocolAMQP,
	ProtoGRPCHeader: SemanticProtocolGRPC,
}

// SemanticProtocolLabels returns protocol labels in stable topology/API order.
func SemanticProtocolLabels() []string {
	out := make([]string, len(semanticProtocolOrder))
	copy(out, semanticProtocolOrder)
	return out
}

// SemanticProtocolLabel returns the product-level semantic label for a BPF protocol.
func SemanticProtocolLabel(protocol Protocol) string {
	return bpfProtocolLabels[protocol]
}

// IsSemanticProtocolLabel reports whether label is a known semantic protocol.
func IsSemanticProtocolLabel(label string) bool {
	for _, known := range semanticProtocolOrder {
		if label == known {
			return true
		}
	}
	return false
}
