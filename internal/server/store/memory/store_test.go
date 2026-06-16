package memory

import (
	"testing"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
	servermetrics "github.com/gihongjo/nefi/internal/server/metrics"
)

func TestStoreCountsSubscriberDrops(t *testing.T) {
	metrics := servermetrics.New()
	s := New(10, metrics)
	defer s.Close()

	_ = s.Subscribe()
	for i := 0; i < subscriberChanSize+1; i++ {
		s.Add(&nefiv1.TraceEvent{Pid: uint32(i)})
	}

	if got := metrics.Snapshot().StoreSubscriberDrops; got != 1 {
		t.Fatalf("store subscriber drops = %d, want 1", got)
	}
}

func TestStoreSubscriberDropWithoutMetricsDoesNotPanic(t *testing.T) {
	s := New(10)
	defer s.Close()

	_ = s.Subscribe()
	for i := 0; i < subscriberChanSize+1; i++ {
		s.Add(&nefiv1.TraceEvent{Pid: uint32(i)})
	}
}
