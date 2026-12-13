# 구조

## 구성 요소

```
운영자 PC (Windows·Linux)                         대상 서버 (Rocky Linux 9)
┌──────────────────────────────┐                ┌──────────────────────────────────┐
│ kisa <명령>                   │   SSH (키 인증)  │ /tmp/kisa-ops.XXXX (실행 중에만)   │
│  check · scan · plan         │ ─────────────▶ │  kisa.sh → run_all.sh             │
│  fix · rollback · report     │                │    items/U-xx/check.sh ─┐         │
│                              │ ◀───────────── │    lib/common.sh (엔진) ◀┘         │
│  runs/<실행>/  결과 JSON      │   결과 회수      │  remediate.sh → fix.sh·rollback.sh│
│  서버별·통합 Excel 보고서      │                │  /var/lib/kisa-unix (조치 이력)    │
│                              │                └──────────────────────────────────┘
│ kisa monitor                 │   HTTPS
│  새 공지 · 가이드 개정 확인    │ ─────────────▶  KISA 보호나라 보안공지, KISA 자료실
└──────────────────────────────┘
```

- **진단 코어 (bash)** — 서버에서 돈다. bash와 coreutils만 쓴다. 서버에 아무것도 설치하지 않는다
- **운영자 도구 (Python 표준 라이브러리)** — PC에서 돈다. 서버 목록, SSH 실행, 결과 회수, 보고서, 조치 승인
- **모니터링 (Python 표준 라이브러리)** — 서버와 무관하게 KISA 공개 게시물만 읽는다

## 항목 한 개의 계약

```
items/U-01/
  meta.json      조치 가능 여부, 건드리는 파일, 재시작 안내
  check.sh       진단. 표준출력으로 JSON 1개. 항상 exit 0
  fix.sh         --dry-run (diff만) | --apply (백업 → 적용 → 문법 검사 → 실효값 확인, 실패 시 자동 원복)
  rollback.sh    마지막 조치를 manifest 역순으로 복원
```

진단 결과 JSON:

```json
{
  "item_id": "U-01", "title": "root 계정 원격 접속 제한", "severity": "상",
  "guide_ref": "2026 상세가이드 U-01 (p.12)",
  "result": "취약",
  "reason": "SSH PermitRootLogin yes 로 root 원격 접속 허용 (/etc/ssh/sshd_config.d/01-permitrootlogin.conf:2)",
  "fixable": true, "requires_restart": true,
  "deps": [{"cmd": "grep", "found": true}],
  "evidence": [{"cmd": "sshd -T | grep -i '^permitrootlogin '", "exit": 0, "stdout": "permitrootlogin yes", "stderr": ""}]
}
```

## 조치 흐름

`선택 → 미리보기(diff) → 승인 → 백업 → 적용 → 문법 검사 → (사람이) 재시작 → 재진단`

- 백업은 원본 옆 `<파일>.kisa-bak-<시각>`, 이력은 `/var/lib/kisa-unix/<항목>/<시각>.manifest`
- 설정 파일은 `mv`·`sed -i`로 바꾸지 않는다. 새 내용을 임시 파일로 만든 뒤 덮어써서 inode·권한·SELinux 문맥을 유지하고, 바뀔 내용을 먼저 diff로 보여준다
- 항목 스크립트(`fix.sh`·`rollback.sh`) 종료코드: `0` 성공 · `1` 실패(자동 원복함) · `2` 안전장치·권한으로 거부 · `3` 사용법 오류
- 도구 전체(`kisa`) 종료코드: `0` 정상 · `1` 취약 있음 · `2` 오류

## 모니터링 흐름

```
RSS(최근 10건) ─┬─ 이미 본 공지 제외 ─▶ 상세 본문 ─▶ CVE 추출 ─▶ 감시 목록 대조 ─▶ 대상 / 참고 / 무관
               └─ 전부 새 글이면 목록을 거슬러 올라가 빠진 공지 회수 (한도 초과 시 경고)
KISA 자료실 ─▶ 상세가이드 게시물의 날짜·제목 비교 ─▶ 변경 시 항목표 재대조 안내
                                                     ▼
                         data/state.json · data/latest.md · data/reports/<날짜>.md
                         종료코드 0 변화 없음 · 1 확인 필요 · 2 수집 실패
```
