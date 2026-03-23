// Package http2parse는 raw HTTP/2 payload에서 gRPC 메타데이터를 추출한다.
//
// HTTP/2 프레임 구조 (9바이트 헤더):
//
//	length[3] | type[1] | flags[1] | stream_id[4]
//
// 지원하는 프레임 타입:
//   - HEADERS (0x01): :path, :status, grpc-status 추출
//   - DATA    (0x00): 크기만 기록
//
// HPACK 디코딩:
//
//	연결당 *hpack.Decoder를 외부에서 주입받아 dynamic table 상태를 유지한다.
//	디코딩 실패 시 해당 프레임만 건너뛰고 계속 진행한다.
package http2parse

import (
	"bytes"
	"encoding/binary"

	"golang.org/x/net/http2/hpack"
)

// http2Preface는 HTTP/2 클라이언트 연결 시작 시 전송되는 매직 바이트다.
// 이 값이 페이로드 앞에 있으면 새 연결이 시작된 것이므로 HPACK 디코더를 리셋해야 한다.
var http2Preface = []byte("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")

const (
	frameHeaderLen = 9

	frameTypeData     = 0x00
	frameTypeHeaders  = 0x01
	frameTypeSettings = 0x04

	flagEndStream = 0x01
	flagEndHeaders = 0x04
	flagPadded    = 0x08
	flagPriority  = 0x20

	grpcStatusUnknown = -1
)

// Frame은 HTTP/2 프레임 헤더를 나타낸다.
type Frame struct {
	Length   uint32
	Type     uint8
	Flags    uint8
	StreamID uint32 // reserved bit 제거됨
}

// Result는 HTTP/2 payload 파싱 결과다.
// 하나의 payload에 여러 프레임이 있을 수 있으므로 슬라이스로 반환한다.
type Result struct {
	StreamID   uint32
	Path       string // :path pseudo-header (HEADERS 프레임)
	GRPCStatus int32  // grpc-status trailer (-1이면 미수신)
	IsRequest  bool   // direction=send + HEADERS 프레임
	IsTrailer  bool   // END_STREAM 플래그가 있는 HEADERS 프레임 (응답 완료)
}

// ExtractStreamIDs는 payload에서 HTTP/2 HEADERS 프레임의 stream ID 목록을 반환한다.
// HPACK 디코딩 없이 프레임 헤더(9바이트)만 파싱한다.
// nefi-agent에서 (pid, stream_id) → remote_ip 매핑을 구축할 때 사용한다.
func ExtractStreamIDs(payload []byte) []uint32 {
	buf := payload
	if bytes.HasPrefix(buf, http2Preface) {
		buf = buf[len(http2Preface):]
	}
	var ids []uint32
	for len(buf) >= frameHeaderLen {
		f, ok := parseFrameHeader(buf)
		if !ok {
			break
		}
		frameEnd := frameHeaderLen + int(f.Length)
		if frameEnd > len(buf) {
			break
		}
		if f.Type == frameTypeHeaders && f.StreamID > 0 {
			ids = append(ids, f.StreamID)
		}
		buf = buf[frameEnd:]
	}
	return ids
}

// Parse는 raw payload를 순회하며 HEADERS 프레임에서 gRPC 메타데이터를 추출한다.
// decoder는 연결당 하나를 유지해야 HPACK dynamic table이 올바르게 동작한다.
// 디코딩 실패 시 해당 프레임을 건너뛰고 나머지를 계속 파싱한다.
//
// hasPreface가 true이면 페이로드 앞에 HTTP/2 connection preface가 있었음을 의미한다.
// 호출자는 이 경우 HPACK 디코더를 리셋해야 한다 (새 연결이 시작됐으므로).
func Parse(payload []byte, decoder *hpack.Decoder) (results []Result, hasPreface bool) {
	buf := payload

	// HTTP/2 connection preface 감지: "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" (24 bytes)
	// 클라이언트가 새 HTTP/2 연결을 시작할 때 전송한다.
	if bytes.HasPrefix(buf, http2Preface) {
		hasPreface = true
		buf = buf[len(http2Preface):]
	}

	for len(buf) >= frameHeaderLen {
		f, ok := parseFrameHeader(buf)
		if !ok {
			break
		}

		frameEnd := frameHeaderLen + int(f.Length)
		if frameEnd > len(buf) {
			break // 프레임이 잘림
		}

		if f.Type == frameTypeHeaders && f.StreamID > 0 {
			r := parseHeadersFrame(f, buf[frameHeaderLen:frameEnd], decoder)
			if r != nil {
				results = append(results, *r)
			}
		}

		buf = buf[frameEnd:]
	}

	return results, hasPreface
}

// parseFrameHeader는 9바이트 HTTP/2 프레임 헤더를 파싱한다.
func parseFrameHeader(buf []byte) (Frame, bool) {
	if len(buf) < frameHeaderLen {
		return Frame{}, false
	}
	length := uint32(buf[0])<<16 | uint32(buf[1])<<8 | uint32(buf[2])
	typ := buf[3]
	flags := buf[4]
	streamID := binary.BigEndian.Uint32(buf[5:9]) & 0x7fffffff
	return Frame{
		Length:   length,
		Type:     typ,
		Flags:    flags,
		StreamID: streamID,
	}, true
}

// parseHeadersFrame은 HEADERS 프레임 payload에서 gRPC 메타데이터를 추출한다.
func parseHeadersFrame(f Frame, payload []byte, decoder *hpack.Decoder) *Result {
	block := payload

	// PADDED 플래그: 패드 길이 1바이트 + 패드 제거
	if f.Flags&flagPadded != 0 {
		if len(block) < 1 {
			return nil
		}
		padLen := int(block[0])
		block = block[1:]
		if padLen >= len(block) {
			return nil
		}
		block = block[:len(block)-padLen]
	}

	// PRIORITY 플래그: 5바이트 우선순위 데이터 제거
	if f.Flags&flagPriority != 0 {
		if len(block) < 5 {
			return nil
		}
		block = block[5:]
	}

	headers, err := decoder.DecodeFull(block)
	if err != nil {
		// HPACK 디코딩 실패 — 이 프레임만 건너뜀
		return nil
	}

	r := &Result{
		StreamID:   f.StreamID,
		GRPCStatus: grpcStatusUnknown,
		IsTrailer:  f.Flags&flagEndStream != 0,
	}

	for _, hf := range headers {
		switch hf.Name {
		case ":path":
			r.Path = hf.Value
			r.IsRequest = true
		case ":status":
			// HTTP/2 :status — gRPC는 항상 200이므로 별도 처리 불필요
		case "grpc-status":
			status := int32(0)
			for _, c := range hf.Value {
				if c < '0' || c > '9' {
					break
				}
				status = status*10 + int32(c-'0')
			}
			// gRPC 상태 코드는 0~17 범위. 그 외는 HPACK 디코딩 오류로 간주하고 무시.
			if status >= 0 && status <= 17 {
				r.GRPCStatus = status
			}
		}
	}

	// path가 있을 경우 "/" 로 시작해야 유효한 gRPC path (HPACK 오류 필터링)
	if r.Path != "" && r.Path[0] != '/' {
		r.Path = ""
		r.IsRequest = false
	}

	// path도 grpc-status도 없으면 의미있는 프레임이 아님
	if r.Path == "" && r.GRPCStatus == grpcStatusUnknown {
		return nil
	}

	return r
}
