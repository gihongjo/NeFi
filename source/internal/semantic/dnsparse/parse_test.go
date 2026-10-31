package dnsparse

import "testing"

func dnsQuery(id uint16, flags uint16, name string, qtype uint16) []byte {
	payload := make([]byte, 12, 64)
	payload[0] = byte(id >> 8)
	payload[1] = byte(id)
	payload[2] = byte(flags >> 8)
	payload[3] = byte(flags)
	payload[5] = 1
	for _, label := range splitDNSName(name) {
		payload = append(payload, byte(len(label)))
		payload = append(payload, []byte(label)...)
	}
	payload = append(payload, 0, byte(qtype>>8), byte(qtype), 0, 1)
	return payload
}

func splitDNSName(name string) []string {
	var labels []string
	start := 0
	for i := 0; i <= len(name); i++ {
		if i == len(name) || name[i] == '.' {
			labels = append(labels, name[start:i])
			start = i + 1
		}
	}
	return labels
}

func TestParseDNSQuery(t *testing.T) {
	got := Parse(dnsQuery(0x1234, 0, "API.Default.SVC.Cluster.Local", 1))
	if got == nil {
		t.Fatal("Parse() = nil")
	}
	if got.ID != 0x1234 || got.IsResponse {
		t.Fatalf("header = id=%x response=%v", got.ID, got.IsResponse)
	}
	if got.QueryName != "api.default.svc.cluster.local" || got.QTypeName != "A" {
		t.Fatalf("question = name=%q qtype=%q", got.QueryName, got.QTypeName)
	}
	if got.RCodeName != "NOERROR" || got.Truncated {
		t.Fatalf("rcode/truncated = %q/%v", got.RCodeName, got.Truncated)
	}
}

func TestParseDNSResponseRCode(t *testing.T) {
	got := Parse(dnsQuery(0x7, 0x8003, "missing.example.com", 28))
	if got == nil {
		t.Fatal("Parse() = nil")
	}
	if !got.IsResponse || got.RCode != 3 || got.RCodeName != "NXDOMAIN" {
		t.Fatalf("response = response=%v rcode=%d name=%q", got.IsResponse, got.RCode, got.RCodeName)
	}
	if got.QTypeName != "AAAA" {
		t.Fatalf("QTypeName = %q, want AAAA", got.QTypeName)
	}
}

func TestParseRejectsUnsupportedQuestionShape(t *testing.T) {
	multiQuestion := dnsQuery(0x7, 0, "example.com", 1)
	multiQuestion[5] = 2
	if got := Parse(multiQuestion); got != nil {
		t.Fatalf("Parse(multi-question) = %+v, want nil", got)
	}

	statusOpcode := dnsQuery(0x7, 0x0800, "example.com", 1)
	if got := Parse(statusOpcode); got != nil {
		t.Fatalf("Parse(non-query opcode) = %+v, want nil", got)
	}
}

func TestParseCapsLongQueryNames(t *testing.T) {
	got := Parse(dnsQuery(0x8, 0, "one.two.three.four.five.six.seven.eight.nine.example.com", 33))
	if got == nil {
		t.Fatal("Parse() = nil")
	}
	if got.QueryName != "*.five.six.seven.eight.nine.example.com" {
		t.Fatalf("QueryName = %q", got.QueryName)
	}
	if !got.Truncated {
		t.Fatal("Truncated = false, want true")
	}
	if got.QTypeName != "SRV" {
		t.Fatalf("QTypeName = %q, want SRV", got.QTypeName)
	}
}

func TestParseTruncatedQuestionKeepsPartialMetadata(t *testing.T) {
	payload := dnsQuery(0x9, 0x8002, "api.default.svc.cluster.local", 1)
	payload = payload[:len(payload)-3]

	got := Parse(payload)
	if got == nil {
		t.Fatal("Parse() = nil, want partial metadata")
	}
	if !got.IsResponse || got.ID != 0x9 {
		t.Fatalf("header = id=%x response=%v", got.ID, got.IsResponse)
	}
	if got.QueryName != "api.default.svc.cluster.local" {
		t.Fatalf("QueryName = %q", got.QueryName)
	}
	if got.QType != 0 || got.QTypeName != "" {
		t.Fatalf("qtype = %d/%q, want unavailable", got.QType, got.QTypeName)
	}
	if got.RCode != 2 || got.RCodeName != "SERVFAIL" {
		t.Fatalf("rcode = %d/%q, want SERVFAIL", got.RCode, got.RCodeName)
	}
	if !got.Truncated || !got.ParsePartial {
		t.Fatalf("truncated/partial = %v/%v, want true/true", got.Truncated, got.ParsePartial)
	}
}

func TestParseRejectsMalformedPacket(t *testing.T) {
	if got := Parse([]byte{0, 1, 2}); got != nil {
		t.Fatalf("Parse(short) = %+v, want nil", got)
	}

	payload := dnsQuery(0x9, 0, "example.com", 1)
	payload[12] = 0xc0
	payload[13] = 0xff
	if got := Parse(payload); got != nil {
		t.Fatalf("Parse(bad pointer) = %+v, want nil", got)
	}
}
