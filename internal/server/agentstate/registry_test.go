package agentstate

import (
	"testing"

	nefiv1 "github.com/gihongjo/nefi/gen/go/nefi/v1"
)

func TestRegistryTracksConnectedAgentStream(t *testing.T) {
	r := New()

	id := r.Connect("10.0.0.1:12345")
	r.RecordEvent(id, &nefiv1.TraceEvent{NodeName: "node-a"})
	r.RecordEvent(id, &nefiv1.TraceEvent{NodeName: "node-a"})

	agents := r.Snapshot()
	if len(agents) != 1 {
		t.Fatalf("agents: got %d, want 1", len(agents))
	}
	if !agents[0].Connected {
		t.Fatal("agent should be connected")
	}
	if agents[0].NodeName != "node-a" {
		t.Fatalf("node_name: got %q, want node-a", agents[0].NodeName)
	}
	if agents[0].Received != 2 {
		t.Fatalf("received: got %d, want 2", agents[0].Received)
	}
}

func TestRegistryMarksDisconnectedStream(t *testing.T) {
	r := New()

	id := r.Connect("10.0.0.1:12345")
	r.RecordEvent(id, &nefiv1.TraceEvent{NodeName: "node-a"})
	r.Disconnect(id)

	agents := r.Snapshot()
	if len(agents) != 1 {
		t.Fatalf("agents: got %d, want 1", len(agents))
	}
	if agents[0].Connected {
		t.Fatal("agent should be disconnected")
	}
	if agents[0].DisconnectedAt.IsZero() {
		t.Fatal("disconnected_at should be set")
	}
}

func TestRegistryReplacesPreviousStreamForSameNode(t *testing.T) {
	r := New()

	oldID := r.Connect("10.0.0.1:12345")
	r.RecordEvent(oldID, &nefiv1.TraceEvent{NodeName: "node-a"})
	newID := r.Connect("10.0.0.1:23456")
	r.RecordEvent(newID, &nefiv1.TraceEvent{NodeName: "node-a"})

	agents := r.Snapshot()
	if len(agents) != 1 {
		t.Fatalf("agents: got %d, want 1", len(agents))
	}
	if agents[0].ID != newID {
		t.Fatalf("kept stream: got %s, want %s", agents[0].ID, newID)
	}
	if agents[0].PeerAddr != "10.0.0.1:23456" {
		t.Fatalf("peer_addr: got %q", agents[0].PeerAddr)
	}
}

func TestRegistryPrunesDisconnectedHistory(t *testing.T) {
	r := NewWithMaxEntries(2)

	id1 := r.Connect("10.0.0.1:1")
	r.Disconnect(id1)
	id2 := r.Connect("10.0.0.1:2")
	r.Disconnect(id2)
	id3 := r.Connect("10.0.0.1:3")

	agents := r.Snapshot()
	if len(agents) != 2 {
		t.Fatalf("agents: got %d, want 2", len(agents))
	}
	if agents[0].ID != id3 || !agents[0].Connected {
		t.Fatalf("newest connected stream should be kept first: %#v", agents[0])
	}
	if agents[1].ID != id2 {
		t.Fatalf("newest disconnected stream should be kept, got %s want %s", agents[1].ID, id2)
	}
}
