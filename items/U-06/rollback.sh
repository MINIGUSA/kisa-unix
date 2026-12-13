#!/usr/bin/env bash
# U-06 조치 되돌리기   rollback.sh | rollback.sh --list
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/../../lib/common.sh"
[ "${1:-}" = "--list" ] && { kisa_rollback_list "U-06"; exit 0; }
[ "$(id -u)" -eq 0 ] || [ -n "${KISA_TEST_MODE:-}" ] || { echo "[거부] root 권한이 필요합니다." >&2; exit 2; }
kisa_rollback_latest "U-06"; exit $?
