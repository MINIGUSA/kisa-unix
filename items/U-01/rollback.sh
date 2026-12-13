#!/usr/bin/env bash
# U-01 조치 되돌리기
#
# 사용법
#   rollback.sh           가장 최근 조치를 되돌린다 (manifest 역순 복원 → sshd -t)
#   rollback.sh --list    되돌릴 수 있는 조치 이력만 보여준다
#
# 종료코드: 0 성공 / 1 실패 / 2 되돌릴 이력 없음·권한 없음

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/../../lib/common.sh"

ITEM="U-01"
SSHD_CONFIG="${KISA_SSHD_CONFIG:-/etc/ssh/sshd_config}"

if [ "${1:-}" = "--list" ]; then
    found=0
    for m in $(ls -1 "${KISA_STATE_DIR}/${ITEM}/"*.manifest 2>/dev/null | LC_ALL=C sort -r); do
        found=1; echo "== ${m}"; sed 's/^/   /' "$m"
    done
    [ "$found" -eq 1 ] || echo "되돌릴 조치 이력이 없습니다."
    exit 0
fi

[ "$(id -u)" -eq 0 ] || [ -n "${KISA_TEST_MODE:-}" ] || { echo "[거부] root 권한이 필요합니다." >&2; exit 2; }
M="$(kisa_manifest_latest "$ITEM")"
[ -n "$M" ] || { echo "되돌릴 조치 이력이 없습니다." >&2; exit 2; }

echo "되돌릴 이력: ${M}"
sed 's/^/   /' "$M"
if ! kisa_manifest_restore "$M"; then
    echo "[실패] 일부 파일을 복원하지 못했습니다. 위 이력을 보고 수동 확인하세요." >&2
    exit 1
fi
mv "$M" "${M%.manifest}.rolledback"

SSHD_BIN="$(command -v sshd 2>/dev/null || echo /usr/sbin/sshd)"
if [ -z "${KISA_TEST_MODE:-}" ] && [ -x "$SSHD_BIN" ] && ! err="$("$SSHD_BIN" -t -f "$SSHD_CONFIG" 2>&1)"; then
    echo "[주의] 복원 후 sshd -t 실패: ${err}" >&2
    exit 1
fi
now="$(sshd_first_value "$SSHD_CONFIG" PermitRootLogin)" || now="미설정 (기본값 prohibit-password)"
echo "[완료] 복원했습니다. 현재 실효 설정: ${now}"
echo "다음 단계: sudo systemctl reload sshd  →  run_all.sh U-01 로 재진단"
exit 0
