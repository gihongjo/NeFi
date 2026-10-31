---
name: TCP Connection-Based Topology 구현 계획
description: 에이전트 배포 즉시 (pod 재시작 없이) 모든 서비스 노드/엣지가 Graph에 표시되는 기능 구현 계획
type: project
---

## 목표
nefi-agent 배포 직후 pod 재시작 없이 Graph(Topology) 화면에 boutique 서비스 간 연결이 즉시 표시되어야 한다.

## 현재 상태 (2026-03-22)
- 현재: pod 재시작 후에만 gRPC 연결이 Graph에 표시됨
- 원인 1: HPACK dynamic table이 에이전트 재시작 시 초기화 → gRPC :path 디코딩 실패 → grpc_path="" → topology skip
- 원인 2: long-lived gRPC 연결은 재시작 후 connect() 재호출 없음 → conn_info 맵에 remote_ip=0 (conn_info 시딩으로 부분 해결됨)

## HPACK 문제 근본 원인
gRPC(HTTP/2)는 HPACK 헤더 압축 사용:
- 첫 번째 RPC: `:path: /hipstershop.ProductCatalogService/ListProducts` → dynamic table index 62에 저장
- 이후 RPC: index 62만 전송 (1바이트)
- 에이전트 재시작: 새 HPACK 디코더 = 빈 테이블 → index 62 = ??? → path="" → topology skip

## 해결 방안 검토 (완료)

### ❌ 방안 A: HPACK 상태 디스크 저장/복원
- crash 시 상태 유실, 구현 복잡 → 불채택

### ❌ 방안 B: uprobe on gRPC HPACK Encoder
- grpc-go의 hpack.(*Encoder).WriteField에 uprobe 부착
- Go 버전마다 다름, copystack 충돌 위험 → 복잡도 너무 높음 → 불채택

### ✅ 방안 C: TCP Connection-Based Topology (권장)
HTTP/2 파싱 없이 /proc/<pid>/net/tcp의 ESTABLISHED 연결로 topology 구성

**핵심 통찰**: HPACK을 파싱 안 해도 `frontend → productcatalogservice` 연결은 TCP 소켓 정보로 알 수 있음

## 구현 계획 (방안 C)

### Agent 측 (새 컴포넌트: ConnScanner)
```
on startup + 30초마다:
1. /proc/<pid>/fd 스캔 → socket fd 목록
2. /proc/<pid>/net/tcp 읽기 → ESTABLISHED 연결 (이미 buildInodeMap()에서 함)
3. local_pod = resolver.Resolve(pid)
4. remote_pod = resolver.ResolveIP(remote_ip)
5. sender.SendConnHint(local_pod, remote_pod)
```

### Proto 변경 (최소)
기존 TraceEvent 재사용 또는 새 필드:
```protobuf
bool is_conn_hint = 30;  // true면 TCP 연결 힌트 (실제 트래픽 아님)
```

### Server 측
- collector.go: is_conn_hint=true 이벤트 → connStore(별도) 저장
- topology API: connStore + 트래픽 이벤트 병합
  - connStore 연결 → 엣지 표시 (total=0, 메트릭 없음)
  - 트래픽 이벤트 → 메트릭 덮어쓰기

## 달성 가능성
| 시나리오 | 구현 후 |
|---------|---------|
| 배포 즉시 Graph 노드/엣지 표시 | ✅ |
| 성공률/레이턴시 즉시 표시 | △ (트래픽 캡처 후) |
| Pod 재시작 필요 없음 | ✅ |
| gRPC path 라벨 즉시 | △ (새 연결 후) |

**Why**: 현재 구현된 sockscanner.go/buildInodeMap() 인프라를 재활용해 구현 비용 낮음
**How to apply**: 다음 개발 세션에서 agent + server 양쪽 수정 필요
