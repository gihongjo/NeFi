package kafkaparse

import (
	"encoding/binary"
	"strings"
	"testing"
)

func kafkaFrame(body []byte) []byte {
	payload := make([]byte, 4+len(body))
	binary.BigEndian.PutUint32(payload[:4], uint32(len(body)))
	copy(payload[4:], body)
	return payload
}

func kafkaString(s string) []byte {
	out := make([]byte, 2+len(s))
	binary.BigEndian.PutUint16(out[:2], uint16(len(s)))
	copy(out[2:], s)
	return out
}

func kafkaNullableString(s string) []byte {
	return kafkaString(s)
}

func kafkaUnsignedVarint(n uint64) []byte {
	out := make([]byte, 0, 5)
	for {
		b := byte(n & 0x7f)
		n >>= 7
		if n == 0 {
			out = append(out, b)
			return out
		}
		out = append(out, b|0x80)
	}
}

func kafkaCompactString(s string) []byte {
	out := kafkaUnsignedVarint(uint64(len(s) + 1))
	out = append(out, []byte(s)...)
	return out
}

func kafkaCompactNullableString(s string) []byte {
	if s == "" {
		return []byte{0}
	}
	return kafkaCompactString(s)
}

func kafkaCompactArrayLen(count int) []byte {
	return kafkaUnsignedVarint(uint64(count + 1))
}

func produceRequest(correlationID int32, topic string) []byte {
	body := make([]byte, 0, 64)
	body = binary.BigEndian.AppendUint16(body, uint16(APIProduce))
	body = binary.BigEndian.AppendUint16(body, 2)
	body = binary.BigEndian.AppendUint32(body, uint32(correlationID))
	body = append(body, kafkaNullableString("client-a")...)
	body = binary.BigEndian.AppendUint16(body, 1)    // required_acks
	body = binary.BigEndian.AppendUint32(body, 1000) // timeout_ms
	body = binary.BigEndian.AppendUint32(body, 1)    // topic_data count
	body = append(body, kafkaString(topic)...)       // topic
	body = binary.BigEndian.AppendUint32(body, 0)    // partition_data count
	body = append(body, []byte("record-payload")...) // parser must ignore trailing record data
	return kafkaFrame(body)
}

func flexibleProduceRequest(correlationID int32, topic string) []byte {
	body := make([]byte, 0, 64)
	body = binary.BigEndian.AppendUint16(body, uint16(APIProduce))
	body = binary.BigEndian.AppendUint16(body, 9)
	body = binary.BigEndian.AppendUint32(body, uint32(correlationID))
	body = append(body, kafkaCompactNullableString("client-a")...)
	body = append(body, 0) // request header tagged fields
	body = append(body, kafkaCompactNullableString("")...)
	body = binary.BigEndian.AppendUint16(body, 1)    // required_acks
	body = binary.BigEndian.AppendUint32(body, 1000) // timeout_ms
	body = append(body, kafkaCompactArrayLen(1)...)
	body = append(body, kafkaCompactString(topic)...)
	body = append(body, []byte("record-payload")...) // parser must ignore trailing record data
	return kafkaFrame(body)
}

func produceResponse(correlationID int32, topic string, errorCode int16) []byte {
	body := make([]byte, 0, 64)
	body = binary.BigEndian.AppendUint32(body, uint32(correlationID))
	body = binary.BigEndian.AppendUint32(body, 1) // responses count
	body = append(body, kafkaString(topic)...)    // topic
	body = binary.BigEndian.AppendUint32(body, 1) // partition responses count
	body = binary.BigEndian.AppendUint32(body, 0) // partition
	body = binary.BigEndian.AppendUint16(body, uint16(errorCode))
	body = binary.BigEndian.AppendUint64(body, 123) // base_offset
	return kafkaFrame(body)
}

func flexibleProduceResponse(correlationID int32, topic string, errorCode int16) []byte {
	body := make([]byte, 0, 64)
	body = binary.BigEndian.AppendUint32(body, uint32(correlationID))
	body = append(body, 0)                        // response header tagged fields
	body = binary.BigEndian.AppendUint32(body, 0) // throttle_time_ms
	body = append(body, kafkaCompactArrayLen(1)...)
	body = append(body, kafkaCompactString(topic)...)
	body = append(body, kafkaCompactArrayLen(1)...)
	body = binary.BigEndian.AppendUint32(body, 0) // partition_index
	body = binary.BigEndian.AppendUint16(body, uint16(errorCode))
	body = append(body, []byte("record-payload")...) // parser must ignore trailing response data
	return kafkaFrame(body)
}

func fetchRequest(correlationID int32, topic string) []byte {
	body := make([]byte, 0, 64)
	body = binary.BigEndian.AppendUint16(body, uint16(APIFetch))
	body = binary.BigEndian.AppendUint16(body, 2)
	body = binary.BigEndian.AppendUint32(body, uint32(correlationID))
	body = append(body, kafkaNullableString("client-a")...)
	body = binary.BigEndian.AppendUint32(body, 0xffffffff) // replica_id
	body = binary.BigEndian.AppendUint32(body, 1000)       // max_wait_ms
	body = binary.BigEndian.AppendUint32(body, 1)          // min_bytes
	body = binary.BigEndian.AppendUint32(body, 1)          // topics count
	body = append(body, kafkaString(topic)...)
	body = binary.BigEndian.AppendUint32(body, 0) // partitions count
	return kafkaFrame(body)
}

func flexibleFetchRequest(correlationID int32, topic string) []byte {
	body := make([]byte, 0, 64)
	body = binary.BigEndian.AppendUint16(body, uint16(APIFetch))
	body = binary.BigEndian.AppendUint16(body, 12)
	body = binary.BigEndian.AppendUint32(body, uint32(correlationID))
	body = append(body, kafkaCompactNullableString("client-a")...)
	body = append(body, 0)                                 // request header tagged fields
	body = binary.BigEndian.AppendUint32(body, 0xffffffff) // replica_id
	body = binary.BigEndian.AppendUint32(body, 1000)       // max_wait_ms
	body = binary.BigEndian.AppendUint32(body, 1)          // min_bytes
	body = binary.BigEndian.AppendUint32(body, 1048576)    // max_bytes
	body = append(body, 0)                                 // isolation_level
	body = binary.BigEndian.AppendUint32(body, 0)          // session_id
	body = binary.BigEndian.AppendUint32(body, 0)          // session_epoch
	body = append(body, kafkaCompactArrayLen(1)...)
	body = append(body, kafkaCompactString(topic)...)
	body = append(body, kafkaCompactArrayLen(0)...) // partitions
	body = append(body, 0)                          // fetch topic tagged fields
	body = append(body, kafkaCompactArrayLen(0)...) // forgotten_topics_data
	body = append(body, kafkaCompactString("")...)  // rack_id
	body = append(body, 0)                          // request tagged fields
	return kafkaFrame(body)
}

func flexibleFetchRequestV13(correlationID int32, topicID []byte) []byte {
	body := make([]byte, 0, 64)
	body = binary.BigEndian.AppendUint16(body, uint16(APIFetch))
	body = binary.BigEndian.AppendUint16(body, 13)
	body = binary.BigEndian.AppendUint32(body, uint32(correlationID))
	body = append(body, kafkaCompactNullableString("client-a")...)
	body = append(body, 0)                                 // request header tagged fields
	body = binary.BigEndian.AppendUint32(body, 0xffffffff) // replica_id
	body = binary.BigEndian.AppendUint32(body, 1000)       // max_wait_ms
	body = binary.BigEndian.AppendUint32(body, 1)          // min_bytes
	body = binary.BigEndian.AppendUint32(body, 1048576)    // max_bytes
	body = append(body, 0)                                 // isolation_level
	body = binary.BigEndian.AppendUint32(body, 0)          // session_id
	body = binary.BigEndian.AppendUint32(body, 0)          // session_epoch
	body = append(body, kafkaCompactArrayLen(1)...)
	body = append(body, topicID...)
	body = append(body, kafkaCompactArrayLen(0)...) // partitions
	body = append(body, 0)                          // fetch topic tagged fields
	body = append(body, kafkaCompactArrayLen(0)...) // forgotten_topics_data
	body = append(body, kafkaCompactString("")...)  // rack_id
	body = append(body, 0)                          // request tagged fields
	return kafkaFrame(body)
}

func metadataRequest(correlationID int32, topic string) []byte {
	body := make([]byte, 0, 64)
	body = binary.BigEndian.AppendUint16(body, uint16(APIMetadata))
	body = binary.BigEndian.AppendUint16(body, 2)
	body = binary.BigEndian.AppendUint32(body, uint32(correlationID))
	body = append(body, kafkaNullableString("client-a")...)
	body = binary.BigEndian.AppendUint32(body, 1)
	body = append(body, kafkaString(topic)...)
	return kafkaFrame(body)
}

func apiVersionsRequest(correlationID int32) []byte {
	body := make([]byte, 0, 32)
	body = binary.BigEndian.AppendUint16(body, uint16(APIVersions))
	body = binary.BigEndian.AppendUint16(body, 2)
	body = binary.BigEndian.AppendUint32(body, uint32(correlationID))
	body = append(body, kafkaNullableString("client-a")...)
	return kafkaFrame(body)
}

func fetchResponse(correlationID int32, topic string, errorCode int16) []byte {
	body := make([]byte, 0, 64)
	body = binary.BigEndian.AppendUint32(body, uint32(correlationID))
	body = binary.BigEndian.AppendUint32(body, 0) // throttle_time_ms
	body = binary.BigEndian.AppendUint32(body, 1) // responses count
	body = append(body, kafkaString(topic)...)
	body = binary.BigEndian.AppendUint32(body, 1) // partition responses count
	body = binary.BigEndian.AppendUint32(body, 0) // partition
	body = binary.BigEndian.AppendUint16(body, uint16(errorCode))
	body = binary.BigEndian.AppendUint64(body, 123) // high_watermark
	body = append(body, []byte("record-payload")...)
	return kafkaFrame(body)
}

func flexibleFetchResponse(correlationID int32, topic string, errorCode int16) []byte {
	body := make([]byte, 0, 64)
	body = binary.BigEndian.AppendUint32(body, uint32(correlationID))
	body = append(body, 0)                        // response header tagged fields
	body = binary.BigEndian.AppendUint32(body, 0) // throttle_time_ms
	body = binary.BigEndian.AppendUint16(body, 0) // top-level error_code
	body = binary.BigEndian.AppendUint32(body, 0) // session_id
	body = append(body, kafkaCompactArrayLen(1)...)
	body = append(body, kafkaCompactString(topic)...)
	body = append(body, kafkaCompactArrayLen(1)...)
	body = binary.BigEndian.AppendUint32(body, 0) // partition_index
	body = binary.BigEndian.AppendUint16(body, uint16(errorCode))
	body = append(body, []byte("record-payload")...)
	return kafkaFrame(body)
}

func flexibleFetchResponseV13(correlationID int32, topicID []byte, errorCode int16) []byte {
	body := make([]byte, 0, 64)
	body = binary.BigEndian.AppendUint32(body, uint32(correlationID))
	body = append(body, 0)                        // response header tagged fields
	body = binary.BigEndian.AppendUint32(body, 0) // throttle_time_ms
	body = binary.BigEndian.AppendUint16(body, 0) // top-level error_code
	body = binary.BigEndian.AppendUint32(body, 0) // session_id
	body = append(body, kafkaCompactArrayLen(1)...)
	body = append(body, topicID...)
	body = append(body, kafkaCompactArrayLen(1)...)
	body = binary.BigEndian.AppendUint32(body, 0) // partition_index
	body = binary.BigEndian.AppendUint16(body, uint16(errorCode))
	body = append(body, []byte("record-payload")...)
	return kafkaFrame(body)
}

func TestParseProduceRequest(t *testing.T) {
	msg := ParseRequest(produceRequest(42, "orders.secret-tenant"))
	if msg == nil {
		t.Fatal("ParseRequest() = nil")
	}
	if msg.APIKey != APIProduce || msg.APIVersion != 2 || msg.CorrelationID != 42 ||
		msg.Operation != "PRODUCE" || msg.Resource != "topic:orders.secret-tenant" ||
		msg.Topic != "orders.secret-tenant" {
		t.Fatalf("request = %+v", msg)
	}
	for _, forbidden := range []string{"record-payload", "client-a"} {
		if strings.Contains(msg.Resource, forbidden) {
			t.Fatalf("request resource leaked %q: %q", forbidden, msg.Resource)
		}
	}
}

func TestParseFlexibleProduceRequest(t *testing.T) {
	msg := ParseRequest(flexibleProduceRequest(42, "orders.secret-tenant"))
	if msg == nil {
		t.Fatal("ParseRequest() = nil")
	}
	if msg.APIKey != APIProduce || msg.APIVersion != 9 || msg.CorrelationID != 42 ||
		msg.Operation != "PRODUCE" || msg.Resource != "topic:orders.secret-tenant" ||
		msg.Topic != "orders.secret-tenant" {
		t.Fatalf("request = %+v", msg)
	}
	for _, forbidden := range []string{"record-payload", "client-a"} {
		if strings.Contains(msg.Resource, forbidden) {
			t.Fatalf("request resource leaked %q: %q", forbidden, msg.Resource)
		}
	}
}

func TestParseFetchRequest(t *testing.T) {
	msg := ParseRequest(fetchRequest(43, "orders.secret-tenant"))
	if msg == nil {
		t.Fatal("ParseRequest() = nil")
	}
	if msg.APIKey != APIFetch || msg.APIVersion != 2 || msg.CorrelationID != 43 ||
		msg.Operation != "FETCH" || msg.Resource != "topic:orders.secret-tenant" ||
		msg.Topic != "orders.secret-tenant" {
		t.Fatalf("request = %+v", msg)
	}
	for _, forbidden := range []string{"record-payload", "client-a"} {
		if strings.Contains(msg.Resource, forbidden) {
			t.Fatalf("request resource leaked %q: %q", forbidden, msg.Resource)
		}
	}
}

func TestParseFlexibleFetchRequest(t *testing.T) {
	msg := ParseRequest(flexibleFetchRequest(43, "orders.secret-tenant"))
	if msg == nil {
		t.Fatal("ParseRequest() = nil")
	}
	if msg.APIKey != APIFetch || msg.APIVersion != 12 || msg.CorrelationID != 43 ||
		msg.Operation != "FETCH" || msg.Resource != "topic:orders.secret-tenant" ||
		msg.Topic != "orders.secret-tenant" {
		t.Fatalf("request = %+v", msg)
	}
	for _, forbidden := range []string{"record-payload", "client-a"} {
		if strings.Contains(msg.Resource, forbidden) {
			t.Fatalf("request resource leaked %q: %q", forbidden, msg.Resource)
		}
	}
}

func TestParseFlexibleFetchRequestV13TopicID(t *testing.T) {
	topicID := []byte{
		0x00, 0x11, 0x22, 0x33,
		0x44, 0x55,
		0x66, 0x77,
		0x88, 0x99,
		0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff,
	}
	msg := ParseRequest(flexibleFetchRequestV13(44, topicID))
	if msg == nil {
		t.Fatal("ParseRequest() = nil")
	}
	wantTopic := "id:00112233-4455-6677-8899-aabbccddeeff"
	if msg.APIKey != APIFetch || msg.APIVersion != 13 || msg.CorrelationID != 44 ||
		msg.Operation != "FETCH" || msg.Resource != "topic:"+wantTopic ||
		msg.Topic != wantTopic {
		t.Fatalf("request = %+v", msg)
	}
	for _, forbidden := range []string{"record-payload", "client-a"} {
		if strings.Contains(msg.Resource, forbidden) {
			t.Fatalf("request resource leaked %q: %q", forbidden, msg.Resource)
		}
	}
}

func TestParseRequestSkipsUnsupportedSemanticAPIs(t *testing.T) {
	cases := map[string][]byte{
		"metadata":     metadataRequest(44, "orders.secret-tenant"),
		"api versions": apiVersionsRequest(45),
	}
	for name, payload := range cases {
		if msg := ParseRequest(payload); msg != nil {
			t.Fatalf("%s: ParseRequest() = %+v, want nil", name, msg)
		}
	}
}

func TestParseProduceResponseOK(t *testing.T) {
	msg := ParseResponse(produceResponse(77, "orders", 0), APIProduce)
	if msg == nil {
		t.Fatal("ParseResponse() = nil")
	}
	if msg.CorrelationID != 77 || msg.Topic != "orders" ||
		msg.Status != "OK" || msg.StatusCode != 0 || msg.Error {
		t.Fatalf("response = %+v", msg)
	}
}

func TestParseRequestPayloadResponseTopicDoesNotMatchRequestTopic(t *testing.T) {
	msg := ParseResponseWithVersion(produceRequest(2, "orders"), APIProduce, 2)
	if msg == nil {
		t.Fatal("ParseResponseWithVersion(request payload) = nil")
	}
	if msg.Topic == "orders" {
		t.Fatalf("request payload response topic = %q, want mismatch", msg.Topic)
	}
}

func TestParseFlexibleProduceResponseOK(t *testing.T) {
	msg := ParseResponseWithVersion(flexibleProduceResponse(77, "orders", 0), APIProduce, 9)
	if msg == nil {
		t.Fatal("ParseResponseWithVersion() = nil")
	}
	if msg.CorrelationID != 77 || msg.Topic != "orders" ||
		msg.Status != "OK" || msg.StatusCode != 0 || msg.Error {
		t.Fatalf("response = %+v", msg)
	}
}

func TestParseProduceResponseError(t *testing.T) {
	msg := ParseResponse(produceResponse(77, "orders", 3), APIProduce)
	if msg == nil {
		t.Fatal("ParseResponse() = nil")
	}
	if msg.CorrelationID != 77 || msg.Status != "ERROR_3" || msg.StatusCode != 3 || !msg.Error {
		t.Fatalf("response = %+v", msg)
	}
}

func TestParseFlexibleProduceResponseError(t *testing.T) {
	msg := ParseResponseWithVersion(flexibleProduceResponse(77, "orders", 3), APIProduce, 9)
	if msg == nil {
		t.Fatal("ParseResponseWithVersion() = nil")
	}
	if msg.CorrelationID != 77 || msg.Status != "ERROR_3" || msg.StatusCode != 3 || !msg.Error {
		t.Fatalf("response = %+v", msg)
	}
}

func TestParseResponseRejectsImpossibleKafkaErrorCode(t *testing.T) {
	if msg := ParseResponse(produceResponse(77, "orders", 26925), APIProduce); msg != nil {
		t.Fatalf("ParseResponse() = %+v, want nil", msg)
	}
}

func TestParseFetchResponseOK(t *testing.T) {
	msg := ParseResponseWithVersion(fetchResponse(78, "orders", 0), APIFetch, 2)
	if msg == nil {
		t.Fatal("ParseResponseWithVersion() = nil")
	}
	if msg.CorrelationID != 78 || msg.Status != "OK" || msg.StatusCode != 0 || msg.Error {
		t.Fatalf("response = %+v", msg)
	}
}

func TestParseFlexibleFetchResponseError(t *testing.T) {
	msg := ParseResponseWithVersion(flexibleFetchResponse(78, "orders", 7), APIFetch, 12)
	if msg == nil {
		t.Fatal("ParseResponseWithVersion() = nil")
	}
	if msg.CorrelationID != 78 || msg.Status != "ERROR_7" || msg.StatusCode != 7 || !msg.Error {
		t.Fatalf("response = %+v", msg)
	}
	for _, forbidden := range []string{"record-payload", "orders"} {
		if strings.Contains(msg.Status, forbidden) {
			t.Fatalf("response status leaked %q: %q", forbidden, msg.Status)
		}
	}
}

func TestParseFlexibleFetchResponseV13TopicID(t *testing.T) {
	topicID := []byte{
		0x10, 0x32, 0x54, 0x76,
		0x98, 0xba,
		0xdc, 0xfe,
		0x01, 0x23,
		0x45, 0x67, 0x89, 0xab, 0xcd, 0xef,
	}
	msg := ParseResponseWithVersion(flexibleFetchResponseV13(79, topicID, 0), APIFetch, 13)
	if msg == nil {
		t.Fatal("ParseResponseWithVersion() = nil")
	}
	wantTopic := "id:10325476-98ba-dcfe-0123-456789abcdef"
	if msg.CorrelationID != 79 || msg.Topic != wantTopic ||
		msg.Status != "OK" || msg.StatusCode != 0 || msg.Error {
		t.Fatalf("response = %+v", msg)
	}
	for _, forbidden := range []string{"record-payload", "client-a"} {
		if strings.Contains(msg.Topic, forbidden) || strings.Contains(msg.Status, forbidden) {
			t.Fatalf("response leaked %q: %+v", forbidden, msg)
		}
	}
}

func TestParseResponseCorrelationID(t *testing.T) {
	correlationID, ok := ParseResponseCorrelationID(produceResponse(99, "orders", 0))
	if !ok || correlationID != 99 {
		t.Fatalf("ParseResponseCorrelationID() = %d/%v, want 99/true", correlationID, ok)
	}
}

func TestParseResponseCapsTopic(t *testing.T) {
	longTopic := strings.Repeat("tenant-", 30)
	cases := map[string]*Response{
		"legacy produce":   ParseResponse(produceResponse(77, longTopic, 0), APIProduce),
		"flexible produce": ParseResponseWithVersion(flexibleProduceResponse(77, longTopic, 0), APIProduce, 9),
	}
	for name, msg := range cases {
		if msg == nil {
			t.Fatalf("%s: ParseResponse() = nil", name)
		}
		if !msg.Truncated || !strings.HasSuffix(msg.Topic, "...") || len(msg.Topic) > maxKafkaTopicLen+3 {
			t.Fatalf("%s: topic/truncated = %q/%v", name, msg.Topic, msg.Truncated)
		}
		if strings.Contains(msg.Topic, longTopic) {
			t.Fatalf("%s: topic kept uncapped value: %q", name, msg.Topic)
		}
	}
}

func TestParseResponseSanitizesTopicMetadata(t *testing.T) {
	rawTopic := "orders tenant/secret\npayload"
	wantTopic := "orders_tenant_secret_payload"
	cases := map[string]*Response{
		"legacy produce":   ParseResponse(produceResponse(77, rawTopic, 0), APIProduce),
		"flexible produce": ParseResponseWithVersion(flexibleProduceResponse(77, rawTopic, 0), APIProduce, 9),
	}
	for name, msg := range cases {
		if msg == nil {
			t.Fatalf("%s: ParseResponse() = nil", name)
		}
		if msg.Topic != wantTopic {
			t.Fatalf("%s: topic = %q, want %q", name, msg.Topic, wantTopic)
		}
		for _, forbidden := range []string{"record-payload", "client-a", " ", "/", "\n"} {
			if strings.Contains(msg.Topic, forbidden) || strings.Contains(msg.Status, forbidden) {
				t.Fatalf("%s: response metadata kept forbidden %q: %+v", name, forbidden, msg)
			}
		}
	}
}

func TestParseRequestCapsTopic(t *testing.T) {
	longTopic := strings.Repeat("tenant-", 30)
	msg := ParseRequest(produceRequest(42, longTopic))
	if msg == nil {
		t.Fatal("ParseRequest() = nil")
	}
	if !msg.Truncated || !strings.HasSuffix(msg.Topic, "...") || len(msg.Topic) > maxKafkaTopicLen+3 {
		t.Fatalf("topic/truncated = %q/%v", msg.Topic, msg.Truncated)
	}
}

func TestParseRequestSanitizesTopicMetadata(t *testing.T) {
	msg := ParseRequest(produceRequest(42, "orders tenant/secret\npayload"))
	if msg == nil {
		t.Fatal("ParseRequest() = nil")
	}
	if msg.Topic != "orders_tenant_secret_payload" ||
		msg.Resource != "topic:orders_tenant_secret_payload" {
		t.Fatalf("topic/resource = %q/%q", msg.Topic, msg.Resource)
	}
	for _, forbidden := range []string{" ", "/", "\n"} {
		if strings.Contains(msg.Topic, forbidden) || strings.Contains(msg.Resource, forbidden) {
			t.Fatalf("topic metadata kept forbidden %q: %+v", forbidden, msg)
		}
	}
}

func TestParseTruncatedRequest(t *testing.T) {
	payload := produceRequest(42, "orders")
	payload = payload[:len(payload)-3]
	msg := ParseRequest(payload)
	if msg == nil {
		t.Fatal("ParseRequest() = nil")
	}
	if !msg.Truncated {
		t.Fatal("Truncated = false, want true")
	}
}

func TestParseRejectsProduceAndFetchRequestsWithoutTopic(t *testing.T) {
	produceBody := make([]byte, 0, 32)
	produceBody = binary.BigEndian.AppendUint16(produceBody, uint16(APIProduce))
	produceBody = binary.BigEndian.AppendUint16(produceBody, 2)
	produceBody = binary.BigEndian.AppendUint32(produceBody, 42)
	produceBody = append(produceBody, kafkaNullableString("client-a")...)
	produceBody = binary.BigEndian.AppendUint16(produceBody, 1)
	produceBody = binary.BigEndian.AppendUint32(produceBody, 1000)
	produceBody = binary.BigEndian.AppendUint32(produceBody, 0) // topic_data count

	fetchBody := make([]byte, 0, 40)
	fetchBody = binary.BigEndian.AppendUint16(fetchBody, uint16(APIFetch))
	fetchBody = binary.BigEndian.AppendUint16(fetchBody, 2)
	fetchBody = binary.BigEndian.AppendUint32(fetchBody, 43)
	fetchBody = append(fetchBody, kafkaNullableString("client-a")...)
	fetchBody = binary.BigEndian.AppendUint32(fetchBody, 0xffffffff) // replica_id
	fetchBody = binary.BigEndian.AppendUint32(fetchBody, 1000)       // max_wait_ms
	fetchBody = binary.BigEndian.AppendUint32(fetchBody, 1)          // min_bytes
	fetchBody = binary.BigEndian.AppendUint32(fetchBody, 0)          // topics count

	truncatedBeforeTopic := produceRequest(44, "orders")
	truncatedBeforeTopic = truncatedBeforeTopic[:22] // after header/client_id, before topic array.

	cases := map[string][]byte{
		"produce no topic":       kafkaFrame(produceBody),
		"fetch no topic":         kafkaFrame(fetchBody),
		"truncated before topic": truncatedBeforeTopic,
		"flexible produce no topic": func() []byte {
			body := make([]byte, 0, 32)
			body = binary.BigEndian.AppendUint16(body, uint16(APIProduce))
			body = binary.BigEndian.AppendUint16(body, 9)
			body = binary.BigEndian.AppendUint32(body, 45)
			body = append(body, kafkaCompactNullableString("client-a")...)
			body = append(body, 0) // request header tagged fields
			body = append(body, kafkaCompactNullableString("")...)
			body = binary.BigEndian.AppendUint16(body, 1)
			body = binary.BigEndian.AppendUint32(body, 1000)
			body = append(body, kafkaCompactArrayLen(0)...)
			return kafkaFrame(body)
		}(),
	}
	for name, payload := range cases {
		t.Run(name, func(t *testing.T) {
			if msg := ParseRequest(payload); msg != nil {
				t.Fatalf("ParseRequest() = %+v, want nil", msg)
			}
		})
	}
}

func TestParseRejectsMalformedRequestFrames(t *testing.T) {
	cases := map[string][]byte{
		"empty frame":           {0, 0, 0, 0},
		"negative frame length": {0xff, 0xff, 0xff, 0xff},
		"short request body":    {0, 0, 0, 1, 0},
	}
	for name, payload := range cases {
		if msg := ParseRequest(payload); msg != nil {
			t.Fatalf("%s: ParseRequest() = %+v, want nil", name, msg)
		}
	}

	body := make([]byte, 0, 8)
	body = binary.BigEndian.AppendUint16(body, uint16(APIProduce))
	body = binary.BigEndian.AppendUint16(body, 33)
	body = binary.BigEndian.AppendUint32(body, 1)
	if msg := ParseRequest(kafkaFrame(body)); msg != nil {
		t.Fatalf("unsupported version: ParseRequest() = %+v, want nil", msg)
	}

	body = body[:0]
	body = binary.BigEndian.AppendUint16(body, uint16(APIProduce))
	body = binary.BigEndian.AppendUint16(body, 2)
	body = binary.BigEndian.AppendUint32(body, 0xffffffff)
	if msg := ParseRequest(kafkaFrame(body)); msg != nil {
		t.Fatalf("negative correlation id: ParseRequest() = %+v, want nil", msg)
	}

	body = body[:0]
	body = binary.BigEndian.AppendUint16(body, uint16(APIProduce))
	body = binary.BigEndian.AppendUint16(body, 9)
	body = binary.BigEndian.AppendUint32(body, 1)
	body = append(body, kafkaCompactNullableString("client-a")...)
	body = append(body, 0x80) // incomplete tagged-field count varint
	if msg := ParseRequest(kafkaFrame(body)); msg != nil {
		t.Fatalf("malformed flexible header: ParseRequest() = %+v, want nil", msg)
	}
}

func TestParseRejectsMalformedResponseFrames(t *testing.T) {
	cases := map[string][]byte{
		"empty frame":           {0, 0, 0, 0},
		"negative frame length": {0xff, 0xff, 0xff, 0xff},
		"short response body":   {0, 0, 0, 1, 0},
	}
	for name, payload := range cases {
		if msg := ParseResponse(payload, APIProduce); msg != nil {
			t.Fatalf("%s: ParseResponse() = %+v, want nil", name, msg)
		}
		if correlationID, ok := ParseResponseCorrelationID(payload); ok {
			t.Fatalf("%s: ParseResponseCorrelationID() = %d/%v, want false", name, correlationID, ok)
		}
	}

	body := []byte{0xff, 0xff, 0xff, 0xff}
	payload := kafkaFrame(body)
	if msg := ParseResponse(payload, APIProduce); msg != nil {
		t.Fatalf("negative correlation id: ParseResponse() = %+v, want nil", msg)
	}
	if correlationID, ok := ParseResponseCorrelationID(payload); ok {
		t.Fatalf("negative correlation id: ParseResponseCorrelationID() = %d/%v, want false", correlationID, ok)
	}

	body = []byte{0, 0, 0, 1, 0x80} // incomplete flexible response tagged-field count
	if msg := ParseResponseWithVersion(kafkaFrame(body), APIProduce, 9); msg != nil {
		t.Fatalf("malformed flexible response header: ParseResponseWithVersion() = %+v, want nil", msg)
	}
}
