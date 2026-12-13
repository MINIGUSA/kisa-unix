#!/usr/bin/env bash
# U-06 사용자 계정 su 기능 제한 — 진단 (2026 상세가이드 p.29)
#   양호: su 명령어를 특정 그룹에 속한 사용자만 사용하도록 제한
#         ※ 일반 사용자 계정 없이 root 계정만 사용하는 경우 제한 불필요
#   취약: su 명령어를 모든 사용자가 사용하도록 설정
# 제한 방법 두 가지 중 하나면 양호
#   A) /etc/pam.d/su 의 auth 스택에 pam_wheel.so 가 활성(required/requisite, pam_rootok 다음 위치)
#   B) /usr/bin/su 가 그룹 wheel 소유 + 기타 사용자 실행 권한 없음 (예: 4750)
# Rocky 9 기본값: pam_wheel 두 줄이 주석 처리되어 있고 su 는 4755 root:root (lab2 실측) → 일반 계정이 있으면 취약
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/../../lib/common.sh"
PAM_SU="${KISA_PAM_SU:-/etc/pam.d/su}"
SU_BIN="${KISA_SU_BIN:-/usr/bin/su}"
item_init "U-06"
require_cmd awk stat
require_file "$PAM_SU"

run_cmd "grep -nE 'pam_wheel|pam_rootok' ${PAM_SU}" >/dev/null
wheel_line="$(pam_stack "$PAM_SU" auth | awk -F'\t' '$3=="pam_wheel.so" && ($2=="required" || $2=="requisite") && (" " $4 " ") !~ / trust / {print; exit}')"
a=0; [ -n "$wheel_line" ] && a=1
grp="$(pam_arg "$(printf '%s' "$wheel_line" | cut -f4)" group)" || grp="wheel"
perm="$(run_cmd "stat -Lc '%a %U %G' ${SU_BIN}")"
set -- $perm; mode="$1"; sgrp="${KISA_SU_GROUP_OVERRIDE:-$3}"   # 테스트: 파일 그룹을 바꿀 수 없어 override
b=0; [ "$sgrp" != "root" ] && [ -n "$mode" ] && [ $(( 8#${mode} & 1 )) -eq 0 ] && b=1
members="$(group_members "$grp" 2>/dev/null | paste -sd, -)"
regs="$(regular_users | paste -sd, -)"
note_evidence "PAM 제한=${a} (그룹 ${grp}), 파일권한 제한=${b} (${SU_BIN} ${mode} 그룹 ${sgrp}), ${grp} 구성원: ${members:-없음}, 일반 계정: ${regs:-없음}"

if [ "$a" = 1 ] || [ "$b" = 1 ]; then
    verdict "양호" "su 사용이 ${grp} 그룹으로 제한됨 ($([ "$a" = 1 ] && echo "PAM pam_wheel")$([ "$a$b" = 11 ] && echo " + ")$([ "$b" = 1 ] && echo "파일 권한 ${mode}"))"
elif [ -z "$regs" ]; then
    verdict "양호" "일반 사용자 계정이 없어 su 제한이 불필요합니다 (가이드 예외 조항)"
else
    verdict "취약" "su 를 모든 사용자가 쓸 수 있음 (pam_wheel 비활성, ${SU_BIN} 권한 ${mode}). 일반 계정: ${regs}"
    mark_fixable
fi
emit
