#!/usr/bin/env bash
# U-01 root 계정 원격 접속 제한 — 조치
#
# 사용법
#   fix.sh --dry-run          바뀔 내용만 보여준다. 서버를 바꾸지 않는다
#   fix.sh --apply [--force]  백업 → 적용 → 문법검사(sshd -t) → 실효값 확인. 실패하면 자동 원복
#
# 테스트: KISA_TEST_MODE=1 이면 root 검사·sshd -t 를 건너뛴다 (tests/run_tests.sh 전용)
#
# 종료코드: 0 성공(또는 이미 양호) / 1 실패·자동 원복 / 2 안전장치로 거부 / 3 사용법 오류
#
# 방식
#   - 메인 설정에 sshd_config.d/*.conf Include 가 PermitRootLogin 보다 앞에 있으면
#     drop-in  sshd_config.d/00-kisa-U-01.conf  을 새로 만든다 (Rocky 9 기본 구조)
#   - 아니면 메인 설정 맨 앞에 PermitRootLogin no 를 넣고 기존 전역 설정 줄은 주석 처리
#   - 서비스 재시작은 하지 않는다. 적용 후 사람이 'systemctl reload sshd' 를 실행한다
#
# 안전장치 (자기 접속 차단 방지)
#   wheel 그룹에 로그인 가능한 일반 계정이 하나도 없으면 --force 없이는 적용하지 않는다

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/../../lib/common.sh"

ITEM="U-01"
SSHD_CONFIG="${KISA_SSHD_CONFIG:-/etc/ssh/sshd_config}"
DROPIN_DIR="$(dirname "$SSHD_CONFIG")/sshd_config.d"
DROPIN="${DROPIN_DIR}/00-kisa-U-01.conf"
MARK="# KISA-CIIP U-01"

MODE=""; FORCE=0
for a in "$@"; do
    case "$a" in
        --dry-run) MODE=dry ;;
        --apply)   MODE=apply ;;
        --force)   FORCE=1 ;;
        *) echo "알 수 없는 인자: $a" >&2; exit 3 ;;
    esac
done
[ -n "$MODE" ] || { echo "사용법: $0 --dry-run | --apply [--force]" >&2; exit 3; }
[ -r "$SSHD_CONFIG" ] || { echo "[거부] ${SSHD_CONFIG} 를 읽을 수 없습니다." >&2; exit 2; }

SSHD_BIN="$(command -v sshd 2>/dev/null || echo /usr/sbin/sshd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/kisa-fix.U-01.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------------------
# 현재 상태
# ---------------------------------------------------------------------------
current="$(sshd_first_value "$SSHD_CONFIG" PermitRootLogin)"
cur_val="$(printf '%s' "${current##*:}" | tr 'A-Z' 'a-z')"
echo "== U-01 조치 계획 =="
echo "현재 실효 설정 : ${current:-미설정 (기본값 prohibit-password)}"

if [ "$cur_val" = "no" ]; then
    echo "이미 PermitRootLogin no 입니다. 변경할 것이 없습니다."
    exit 0
fi

# ---------------------------------------------------------------------------
# 방식 결정: Include 가 메인 파일의 첫 PermitRootLogin 보다 앞에 있는가
# ---------------------------------------------------------------------------
inc_line="$(awk 'tolower($1)=="include" && $0 ~ /sshd_config\.d\/\*\.conf/ {print NR; exit}' "$SSHD_CONFIG")"
prl_line="$(awk '/^[[:space:]]*#/ {next} tolower($1)=="match" {exit} tolower($1) ~ /^permitrootlogin/ {print NR; exit}' "$SSHD_CONFIG")"
if [ -n "$inc_line" ] && { [ -z "$prl_line" ] || [ "$inc_line" -lt "$prl_line" ]; } && [ -d "$DROPIN_DIR" ]; then
    METHOD=dropin
else
    METHOD=main
fi

if [ "$METHOD" = dropin ]; then
    TARGET="$DROPIN"
    [ -e "$TARGET" ] && cp -p "$TARGET" "${WORK}/old" || : > "${WORK}/old"
    printf '%s — root 원격 접속 차단 (생성: %s)\n%s\nPermitRootLogin no\n' \
        "$MARK" "$(date '+%Y-%m-%d %H:%M:%S')" "# 되돌리기: items/U-01/rollback.sh" > "${WORK}/new"
    echo "방식           : drop-in 생성 (${TARGET})"
    others="$(grep -lsiE '^[[:space:]]*PermitRootLogin' "${DROPIN_DIR}"/*.conf 2>/dev/null | grep -v "^${TARGET}$")"
    [ -n "$others" ] && echo "참고           : 아래 파일의 PermitRootLogin 은 첫 값 우선 규칙에 따라 무시됩니다" && printf '                 %s\n' $others
else
    TARGET="$SSHD_CONFIG"
    cp -p "$TARGET" "${WORK}/old"
    awk -v mark="$MARK" '
        NR == 1 { print mark " — root 원격 접속 차단"; print "PermitRootLogin no"; print "" }
        /^[[:space:]]*#/ { print; next }
        tolower($1) == "match" { inmatch = 1 }
        !inmatch && tolower($1) ~ /^permitrootlogin/ { print "#KISA-U-01# " $0; next }
        { print }' "${WORK}/old" > "${WORK}/new"
    echo "방식           : 메인 설정 수정 (${TARGET})"
fi

echo "재시작 필요    : 예 (적용 후 'systemctl reload sshd' 를 직접 실행)"
echo
echo "== 변경 내용 =="
if command -v diff >/dev/null 2>&1; then
    diff -u --label "${TARGET} (현재)" --label "${TARGET} (조치 후)" "${WORK}/old" "${WORK}/new"
else
    echo "(diff 명령이 없어 조치 후 내용 전체를 보여줍니다)"; cat "${WORK}/new"
fi
echo

# ---------------------------------------------------------------------------
# 안전장치: root 외에 원격 접속·권한 상승이 가능한 계정이 있는가
# ---------------------------------------------------------------------------
wheel_users="$(getent group wheel 2>/dev/null | awk -F: '{print $4}' | tr ',' ' ')"
ok_users=""
for u in $wheel_users; do
    sh="$(getent passwd "$u" | awk -F: '{print $7}')"
    case "$sh" in */nologin|*/false|"") ;; *) ok_users="${ok_users} ${u}" ;; esac
done
if [ -n "$ok_users" ]; then
    echo "안전장치       : wheel 그룹의 로그인 가능 계정 확인 →${ok_users}"
else
    echo "안전장치       : [경고] wheel 그룹에 로그인 가능한 일반 계정이 없습니다. 적용하면 원격 관리가 끊길 수 있습니다."
    if [ "$MODE" = apply ] && [ "$FORCE" -ne 1 ]; then
        echo "[거부] --force 없이는 적용하지 않습니다." >&2; exit 2
    fi
fi
if [ "$(id -u)" -eq 0 ] && [ -z "${SUDO_USER:-}" ] && [ -n "${SSH_CONNECTION:-}" ]; then
    echo "안전장치       : [경고] 지금 root 로 직접 SSH 접속한 세션입니다. 다른 계정 접속을 먼저 확인하세요."
fi

[ "$MODE" = dry ] && { echo; echo "(dry-run: 서버는 바뀌지 않았습니다)"; exit 0; }

# ---------------------------------------------------------------------------
# 적용
# ---------------------------------------------------------------------------
[ "$(id -u)" -eq 0 ] || [ -n "${KISA_TEST_MODE:-}" ] || { echo "[거부] root 권한이 필요합니다. sudo 로 실행하세요." >&2; exit 2; }

MANIFEST="$(kisa_manifest_new "$ITEM")" || { echo "[실패] manifest 를 만들 수 없습니다." >&2; exit 1; }
if [ -e "$TARGET" ]; then
    BAK="$(kisa_backup "$TARGET")" || { echo "[실패] 백업 실패" >&2; rm -f "$MANIFEST"; exit 1; }
    printf 'modified\t%s\t%s\n' "$TARGET" "$BAK" >> "$MANIFEST"
    echo "백업           : ${BAK}"
    kisa_write_file "${WORK}/new" "$TARGET"
else
    printf 'created\t%s\n' "$TARGET" >> "$MANIFEST"
    ( umask 077; kisa_write_file "${WORK}/new" "$TARGET" )
    chown root:root "$TARGET" 2>/dev/null; chmod 600 "$TARGET"
    command -v restorecon >/dev/null 2>&1 && restorecon "$TARGET" 2>/dev/null
fi
echo "이력           : ${MANIFEST}"

fail=""
if [ -n "${KISA_TEST_MODE:-}" ]; then
    echo "[테스트 모드] sshd -t 문법검사를 건너뜁니다."
elif [ -x "$SSHD_BIN" ]; then
    if ! err="$("$SSHD_BIN" -t -f "$SSHD_CONFIG" 2>&1)"; then fail="sshd -t 문법검사 실패: ${err}"; fi
else
    echo "[주의] sshd 실행 파일이 없어 문법검사를 건너뜁니다."
fi
if [ -z "$fail" ]; then
    after="$(sshd_first_value "$SSHD_CONFIG" PermitRootLogin)"
    [ "$(printf '%s' "${after##*:}" | tr 'A-Z' 'a-z')" = "no" ] || fail="적용 후 실효값이 no 가 아님: ${after}"
fi

if [ -n "$fail" ]; then
    echo "[실패] ${fail}" >&2
    echo "자동 원복합니다..." >&2
    if kisa_manifest_restore "$MANIFEST"; then
        mv "$MANIFEST" "${MANIFEST%.manifest}.failed"
        echo "원복 완료. 서버는 조치 전 상태입니다." >&2
    else
        echo "[심각] 자동 원복 일부 실패. ${MANIFEST} 를 보고 수동 복구하세요." >&2
    fi
    exit 1
fi

echo
echo "[완료] 적용 후 실효값: ${after}"
echo "다음 단계: 1) 다른 터미널에서 일반 계정 SSH 접속 확인  2) sudo systemctl reload sshd  3) run_all.sh U-01 로 재진단"
exit 0
