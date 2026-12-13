#!/usr/bin/env bash
# U-04 비밀번호 파일 보호 — 진단 (2026 상세가이드 p.25)
#   양호: 쉐도우 비밀번호를 사용하거나 비밀번호를 암호화하여 저장
#   취약: 쉐도우 비밀번호를 사용하지 않고 암호화하여 저장하지 않음
# 판정: /etc/shadow 가 있고, /etc/passwd 2번째 필드가 모든 계정에서 'x' 이면 양호.
#       passwd 에 해시·빈 값이 직접 들어 있으면 그 계정 목록과 함께 취약.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/../../lib/common.sh"
item_init "U-04"
require_cmd awk
require_file "$KISA_PASSWD"
run_cmd "ls -l ${KISA_PASSWD} ${KISA_SHADOW}" >/dev/null
bad="$(run_cmd "awk -F: '\$2 != \"x\" {print \$1 \"(\" (\$2==\"\" ? \"빈 값\" : \"해시 직접 저장\") \")\"}' ${KISA_PASSWD}")"
if [ ! -e "$KISA_SHADOW" ]; then
    verdict "취약" "${KISA_SHADOW} 가 없습니다 (쉐도우 비밀번호 미사용)"
elif [ -n "$bad" ]; then
    verdict "취약" "passwd 에 비밀번호가 직접 들어 있는 계정: $(printf '%s' "$bad" | paste -sd, -)"
else
    verdict "양호" "쉐도우 비밀번호 사용 (${KISA_PASSWD} 의 모든 계정이 x)"
fi
emit
