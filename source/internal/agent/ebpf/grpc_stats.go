package ebpf

const grpcAttachTargetStatusLimit = 32

type GRPCAttachStats struct {
	Attached         uint64
	Failed           uint64
	RetryPending     uint64
	FailureReasons   map[string]uint64
	Targets          []GRPCAttachTargetStatus
	TargetsTruncated bool
}

type GRPCAttachTargetStatus struct {
	Target        string
	Status        string
	Reason        string
	Attempts      uint64
	NextRetryUnix int64
}
