package ebpf

type GRPCAttachStats struct {
	Attached     uint64
	Failed       uint64
	RetryPending uint64
}
