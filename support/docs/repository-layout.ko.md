# 제품 소스와 운영 자료 구분

## 원칙

`source/`에는 제품 구현과 그 구현에 직접 필요한 테스트/생성물만 둔다.
`support/`에는 운영 도구, 빌드 정의, 문서, 과거 실험과 작업 메모를 둔다.
이번 변경은 경로 정리이며 protocol 동작, BPF 이벤트 ABI, Kubernetes 설정값은 변경하지 않는다.
연결 수명 정확성 문제는 [기존 설계](connection-lifecycle-design.ko.md)에 남아 있으며 이번 정리로 해결된 것이 아니다.

```text
nefi-project/
  source/
    bpf/          # 현재 사용하는 세 BPF producer
    cmd/          # agent/server 실행 진입점
    internal/     # agent, parser, server와 공통 모델
    proto/        # 통신 계약 원본
    gen/          # proto에서 생성한 Go 코드
    ui/           # Svelte 원본과 프런트엔드 설정
    web/          # Go UI embed 패키지와 무시되는 dist 결과물
    go.mod
    go.sum
  support/
    deploy/       # base/overlays와 demo workload manifest
    scripts/      # ci/release 및 smoke/overhead/soak 도구
    docs/         # 구조, 가이드, 보안, 로드맵
    legacy/       # BCC/Pixie 참조 코드, BCC 실험, 과거 HTML/demo 캐시
    notes/        # 이전 memory 폴더의 메모와 개인 학습 자료
    artifacts/    # 기존 실행 바이너리 등 로컬 결과물; Git/Docker 제외
    Makefile
    Dockerfile.agent
    Dockerfile.server
    Dockerfile.bcc-test
```

루트에는 `.git`, `.github`, ignore 규칙, README, LICENSE, `go.work`, 작은 Makefile
진입점을 유지한다. 기존 IDE/개인 도구 설정은 이동하거나 삭제하지 않는다.

## 개발 명령

모든 운영 명령과 Docker build context는 저장소 루트를 기준으로 한다.

```sh
make help
go test ./source/...
go build -o /tmp/nefi-server ./source/cmd/nefi-server
npm --prefix source/ui run test:topology
npm --prefix source/ui run build
go build -tags=embedui -o /tmp/nefi-server ./source/cmd/nefi-server
make ci-layout
make ci-deploy
```

`source` 안에서도 기존 Go import 경로 `github.com/gihongjo/nefi/...`와
`go test ./...`를 유지한다. 루트에서 `go test ./...`는 workspace 밖까지
포괄하므로 사용하지 않는다. CI도 `./source/...`를 명시한다.

UI 빌드는 `source/ui`에서 `source/web/dist`로 출력한다. `web/dist`와
`ui/node_modules`를 따로 옮기면 Vite/Go embed 경계가 깨지므로 source 아래의
무시되는 로컬 디렉터리로 유지한다. 일반 실행 바이너리는 `support/artifacts`에 보관한다.

## 자동 생성 파일

`source/gen/go`와 `source/internal/agent/ebpf/*trace_*_bpfel.go`는 직접 수정하지 않는다.
BPF `.o`는 Go embed의 빌드 입력이므로 두 아키텍처의 생성 `.go`와 함께 커밋한다.
`make generate-ebpf`, `make ci-generated`, `make proto`는 새 경로를 사용한다.

과거 `bpf/src`, `bpf/include`, `test/bcc`는 `support/legacy`로 옮겼다.
현재 제품 loader의 `go:generate`는 여전히 source 내부의 세 BPF C 파일을 사용한다.

문서 내 과거 커밋의 설명은 그 당시 동작 기록일 수 있다. 현재 실행 경로는
이 문서와 실제 Makefile/스크립트를 우선 확인한다.

## 이번 정리의 검증과 남은 사항

- 원본 제품 파일과 Kubernetes manifest 201개를 이전 경로와 비교했다. 내용 변경은
  UI package의 테스트 실행 경로뿐이며, 제품 Go/C 코드와 배포 설정값은 그대로다.
- 루트 workspace 전체 Go 테스트, fresh index 추출본 전체 Go 테스트와 `GOWORK=off`
  source 모듈 검사, Linux/arm64 agent 테스트, amd64/arm64 교차 컴파일이 통과했다.
- UI 빌드/필터 검사, UI embed server 빌드, BPF 양 아키텍처 재생성 일치, 문서 링크,
  배포 정책, 릴리스 스크립트와 protocol/security/privacy 검증이 통과했다.
- 기존 연결 수명 문제의 opt-in 실패 재현은 수정하지 않았다. 기본 테스트가 통과해도
  이 정확성 문제를 해결했다는 뜻은 아니다.
- Docker 이미지 검증에서 Docker 내부 디스크의 `no space left on device`가 발생했다.
  다른 프로젝트의 image/volume/cache를 일괄 삭제하지 않는다. Linux 테스트의 임시
  파일은 이미 사용하던 호스트 mount에 두어 컨테이너 root filesystem 의존을 줄인다.
- 기존 server Dockerfile의 전역 `ARG TARGETARCH=amd64` 때문에 arm64 platform
  빌드에서도 server binary가 amd64로 선택되는 것이 로그에서 확인됐다. 이 설정은
  폴더 이동 전부터 있었으며 이번 정리에서는 바꾸지 않았다. server arm64 이미지
  지원을 완료했다고 주장하지 않으며, 아키텍처 설정 수정과 binary 검사가 별도로 필요하다.
- 이미지 UI 의존성 설치에서 high 1개를 포함한 audit 경고가 나왔다. package-lock과
  의존성 버전은 이번 경로 정리에서 변경하지 않았으며 별도 보안 검토 대상이다.
