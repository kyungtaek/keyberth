# Phase 1 live acceptance (not run)

No safe isolated runnable T3 host was identified during the original prototype: installed T3 Code (Beta) 0.1.7 is not an isolated test profile; the project contains source/URL fixtures only. Do not launch deep links into the installed profile to test.

1. Verify a separate T3 0.1.7 test profile and approved local authentication, with no real sessions, and an exact verified USB device plus current firmware. Do not install, flash, or change global settings for this check.
2. Create two synthetic sessions with the same visible name in distinct exact environment/thread identities. Assign distinct slots. From another app, one physical press must foreground the exact target T3 window and navigate to that exact session, no select/pin/open or chooser step. Repeat for both slots with T3 warm and cold; observe process/window state and selected identity rather than just URL dispatch.
3. Refresh status and reorder/swap the synthetic source list; a visible active slot keeps its exact binding even if its color changes. Never arm a changed binding based solely on receipt time. With no proven render acknowledgment, freeze live bindings per attachment and invalidate disabled/removed slots. Simulate a queued/replayed press, disconnect, stale session and timeout; never open the new slot occupant.
4. Only after isolated warm/cold checks and actual USB availability, complete end-to-end HID/LED-to-session test with visual evidence and exact navigation confirmed. Offline fixtures only verify URI shape, identity, and rejection of stale revisions; they do not verify desktop focus, device render, or real key routing.

Future, outside phase 1: key 12 hold-to-dictate requires distinct press and release from actual hardware, safe cancellation on lost release or disconnect, and separate explicit approval/verification. Do not infer it from a normal single press.

## Orca 통합 세션 배포 판정

1. 보고타의 Orca 테스트 워크스페이스에서만 진행한다. Keyberth 기존 설치, 오르카 사용자 키 설정, 펌웨어는 바꾸지 않는다.
2. Keyberth에서 Orca 키맵을 활성화하고 다른 앱으로 전환한 상태로 테스트 세션을 진행한다. 실제 작업 중 → 입력 대기 → 완료가 통합 목록에 나타나고 기존 LED/알림 규칙대로 동작하는지 확인한다. 이미 끝난 세션을 처음 읽을 때 완료가 재발생하면 실패다.
3. 통합 세션에서 테스트용 터미널을 선택하고 Orca 화면에서 정확한 패널 전환을 확인한다. 닫힌 패널, 다중 위치, 네이티브 채팅에서는 임의의 패널로 이동하거나 읽음 처리하지 않는다.
4. 미리 할당된 다른 앱 단축키를 건드리지 않고 새 프리셋의 8번(새 터미널), 9번(Claude 새 탭)을 확인한다. 기기 연결 없이는 물리 키·LED 통과로 기록하지 않는다.
5. 단위 테스트와 위 실사용 테스트를 모두 통과한 뒤에만 릴리스 준비를 진행한다.
