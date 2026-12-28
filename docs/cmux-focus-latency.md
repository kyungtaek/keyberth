# cmux 세션 연속 전환 지연 수정 검증

검증: 2026-12-28 KST, 개인 보고타. 기준 `develop` / `f5ffc39` / Keyberth 0.12.5, 설치 cmux 0.65.0 (108), `dda24fbd2`. 시작 시 작업 트리는 깨끗했다. 기존 다른 worktree·실행 작업은 수정하거나 중단하지 않았다. 해당 cwd로 조회되는 cmux 개발 세션 기록은 없어, 기존 체크아웃에서 작업했다.

## 확인한 경로와 원인

`AgentHID AMINPUT` → 세션/순번 검사 → `Companion.handle` → `enqueue/drain` → `CmuxClient.perform(.turn)` → `focus` → `trigger-flash`.

- HID 순번 검사·키 매핑과 정상 입력의 직렬 처리 순서는 유지한다. 이전/다음 경로 자체에 별도 debounce나 애니메이션 길이만큼의 sleep은 없었다.
- 기존 `focus`는 마지막 `trigger-flash` CLI 응답까지 기다렸다. 따라서 효과 호출이 느리면 다음 입력도 직렬 큐에 쌓였다. 효과 실패도 이미 성공한 포커스 전환의 오류로 전달됐다.
- `perform(.turn)`이 얻은 tree/current/records를 `focus`에서 다시 조회했고, 각 포커스·확인 명령도 별도 CLI 프로세스로 실행했다.
- 단일 CLI 실측은 tree 약 152~164ms, identify 약 142~162ms, current 약 164~178ms였다. 저장 records 목록은 약 17~38ms였다. 배경의 격리 패널에 대한 flash 응답은 약 147~152ms였으며 기존 포커스는 보존됐다. **이는 CLI 응답 시간이며 실제 화면 애니메이션 길이를 측정한 것은 아니다.**

## 수정

1. 효과를 별도 직렬 worker로 분리한다. 실행 중인 효과 외에 최신 대기 효과 하나만 유지하며, 효과 worker는 창·작업공간·패널을 선택하지 않는다. 최신 요청·실제 활성 패널·전면 앱·입력 수명을 다시 확인한 뒤 표시한다. 효과 오류는 성공한 포커스 전환을 실패시키지 않는다.
2. 세션 전환의 읽기/포커스 RPC는 기존 `CmuxRepeatConnection`의 로컬 연결·서명 확인·기존 인증 경로를 재사용한다. 비밀번호·인증 설정 변경이나 값 출력은 없다. flash CLI는 별도 실행해 느린 효과가 탐색 연결 lock을 잡지 않는다.
3. 이전/다음은 같은 전환에서 방금 얻은 tree/registry/agent identity를 한 번만 사용한다. 임의 장기 캐시나 검증 생략은 없다. 직접 슬롯 선택의 위치·agent identity 재검증도 유지한다.
4. 앱/프로필 변경·종료 시 대기 입력과 이미 dispatch됐지만 아직 실행되지 않은 입력의 수명을 취소한다. 각 요청/포커스 변경 앞에서 다시 검사한다. 수동 cmux 키맵에서 다른 앱으로부터 **새로** 요청한 탐색은 계속 지원한다.
5. 서버 `rate_limited` 응답을 관측했다. 같은 연결에서 `retry_after_ms`를 지키고 1초 이내로 기다리며, 제한을 리셋하려고 재접속하지 않는다. 결과가 불확실한 쓰기는 재시도하지 않고 다음 새 입력에서 연결을 복구한다. 지원하지 않는 method가 실행되지 않았음이 확인된 경우만 CLI 호환 경로로 처리한다.

## 재현과 측정

| 범위 | 수정 전 | 수정 후 | 해석 |
| --- | ---: | ---: | --- |
| 실제 `perform(.turn)` 로직, effect만 200ms인 합성 경계, 다음 입력 8개 | 1,633ms | 마지막 전체 테스트 1.68ms (다른 실행 1~7ms) | IPC/USB 제외. 방문 순서·입력 8개·최종 패널을 검증해 effect 대기가 제거됐음을 확인 |
| 실제 cmux의 list + identify + recent 읽기 체인 | CLI 중앙값 517ms, 3회 | 재사용 RPC 중앙값 178ms, 10회 | 실제 전면 전환/USB 지연과 다름. 서버 폴링 제한 포함 |
| 실제 RPC 읽기 체인 범위 | — | 38~228ms, 첫 연결 약 223ms | 처음 몇 호출은 약 40ms, 제한 시 200ms대. 무제한 즉시 전환을 보장하지 않음 |

실패 테스트를 먼저 실행해 느린 효과의 입력 직렬화, 효과 오류 전파, 중간 앱 전환 후 재활성화를 확인했다. 이후 다음/이전 연타, 혼합 방향, 단일 효과, 최종 포커스, 사라진/다른 agent로 바뀐 세션, 늦은 이전 요청, 취소된 입력, 다른 앱에서의 새 명시적 요청을 검사했다.

## 검증 결과와 재실행

- `swift test`: MicroCore 37개 + MicroCompanion 54개, **실패 0 / opt-in 3개 skip**. 새 `CmuxFocusTests`는 13개이며 두 live 테스트는 기본적으로 skip한다. 기존 키맵/노브/입력 격리/세션 순서 테스트를 포함한다.
- `KEYBERTH_CMUX_FOCUS_READONLY=1 swift test --filter CmuxFocusTests`: 실제 cmux 읽기·파싱·인증된 연결·서버 backpressure를 확인했다. 실패 0, 전면 수락 테스트만 skip.
- `node --test Tests/Electron/*.test.cjs`: 6개 통과.
- `swift build -c release --product MicroCompanion`: 성공(최종 로그 15.59초), 최종 release 로그에 경고 없음. 앞선 debug 재컴파일에서는 미변경 `CmuxSpace.swift:39`의 unnecessary try/await 경고가 있었다.
- `git diff --check`: 통과.

전체 전면 수락 테스트는 `KEYBERTH_CMUX_FOCUS_QA_WORKSPACE`에 세 터미널이 있는 **폐기 가능한** workspace UUID를 지정하고, 사용자가 작업하지 않는 격리 환경에서 `KEYBERTH_CMUX_FOCUS_QA_ALLOW_ACTIVATION=1`을 설정해 `CmuxFocusTests/testLiveIsolatedSessionTurns`를 실행한다. 합성 agent metadata를 사용하지만 실제 focus RPC/active ID를 확인한다. 실제 agent 훅 실행이나 유료 모델 호출은 하지 않는다.

## 실제 확인하지 못한 범위

당시 전면 앱은 Chrome이었다. 배경 격리 전환 실험에서 창 승격을 생략하자 global `focusedID` 확인이 거절됐다. 배경 선택을 전면 포커스 성공으로 간주하지 않았고, 사용자 창을 빼앗는 테스트로 바꾸지 않았다. 전체 전면 수락 테스트는 명시적 opt-in으로 남겼다.

실제 USB 노브 입력, 전면 창의 연속 전환 체감, 화면상 효과 지속 시간은 미검증이다. 실제 장치에서 완전히 해결됐다고 표현하지 않는다. 만든 격리 workspace/세 패널과 그 안의 sleep 프로세스만 정리했고, 최초 cmux 포커스가 유지됐음을 재확인했다. Keyberth/MicroCompanion 실행 프로세스는 관측되지 않았으며 기존 앱을 종료하지 않았다.

배포·설치·버전 변경·원격 push·공증·펌웨어·Claude 설정 변경은 하지 않았다.

## 근거

- 로컬 측정/실패·성공 로그: `/Users/kent/Documents/Codex/2026-12-28/keyberth-focus/`.
- [cmux CLI/socket 계약](https://raw.githubusercontent.com/manaflow-ai/cmux/main/docs/cli-contract.md), [공식 CLI 구현](https://raw.githubusercontent.com/manaflow-ai/cmux/main/CLI/cmux.swift). 공개 main 문서는 설치 revision과 다를 수 있어 실제 설치본 capabilities·응답·파싱으로 함께 확인했다.

## 0.12.6 배포 재검증 — 2026-12-28

사용자의 배포 승인 후 기존 7개 수정 파일과 백업 manifest의 해시 일치를 확인했다. `origin/develop`도 기준 f5ffc39와 같았다. 재실행한 Swift 전체91개(기본 opt-in3개 skip)와 Electron6개는 실패0이다. 합성200ms 효과·다음 입력8개는1.15ms, live read-only 재실행에서는4.16ms로 효과 대기가 탐색을 직렬화하지 않았다. 실제 cmux 읽기 체인 CLI3회는1246.64/502.84/512.03ms, 재사용 RPC10회는33.29~217.58ms였다. 이는 USB/전면 전환 체감이 아닌 읽기·합성 경계 측정이다. release Swift 빌드도 새로 성공했다.

버전은0.12.6으로 준비한다. 물리 노브와 사용자 전면창 수락 테스트는 미검증이며 사용자 작업·앱을 중단하지 않는다. 기존 공증 인증 설정을 찾는 동안 정식 공개 배포와 자동 업데이트 feed 변경은 보류한다. 서명·공증·게시 결과는 별도 배포 기록으로 확인한다.
