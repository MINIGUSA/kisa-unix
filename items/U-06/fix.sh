#!/usr/bin/env bash
# U-06 사용자 계정 su 기능 제한 — 조치
#   fix.sh --dry-run | --apply
# 방식: /etc/pam.d/su 의 pam_rootok 바로 아래에 'auth required pam_wheel.so use_uid' 를 넣는다
#       (주석 처리된 기본 줄이 있으면 그 줄을 활성화). /usr/bin/su 권한은 바꾸지 않는다 (패키지 검증 충돌 방지)
# 안전장치: wheel 그룹에 로그인 가능한 일반 계정이 한 명도 없으면 거부 → 관리자가 su 를 잃는 것을 막는다
#           (sudo 는 이 설정과 무관하게 계속 동작한다)
# 종료코드: 0 성공 / 1 실패·자동 원복 / 2 거부 / 3 사용법
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/../../lib/common.sh"
PAM_SU="${KISA_PAM_SU:-/etc/pam.d/su}"
PAM_MODDIR="${KISA_PAM_MODDIR:-/usr/lib64/security}"
ITEM="U-06"
MODE=""; for a in "$@"; do case "$a" in --dry-run) MODE=dry ;; --apply) MODE=apply ;; *) echo "알 수 없는 인자: $a" >&2; exit 3 ;; esac; done
[ -n "$MODE" ] || { echo "사용법: $0 --dry-run | --apply" >&2; exit 3; }
refuse() { echo "[거부] $1" >&2; exit 2; }
[ -r "$PAM_SU" ] || refuse "${PAM_SU} 를 읽을 수 없습니다."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/kisa-fix.U-06.XXXXXX")"; trap 'rm -rf "$WORK"' EXIT

if pam_stack "$PAM_SU" auth | awk -F'\t' '$3=="pam_wheel.so" && ($2=="required"||$2=="requisite") && (" " $4 " ") !~ / trust / {f=1} END{exit !f}'; then
    echo "이미 pam_wheel 로 제한되어 있습니다."; exit 0
fi
[ -e "${PAM_MODDIR}/pam_wheel.so" ] || refuse "${PAM_MODDIR}/pam_wheel.so 가 없습니다."
wm=""; for u in $(group_members wheel 2>/dev/null); do sh="$(awk -F: -v u="$u" '$1==u {print $7}' "$KISA_PASSWD")"; shell_is_nologin "$sh" || wm="$wm $u"; done
[ -n "$wm" ] || refuse "wheel 그룹에 로그인 가능한 계정이 없습니다. 먼저 관리자 계정을 넣으세요:  usermod -aG wheel <관리자계정>"
rootok_ln="$(pam_stack "$PAM_SU" auth | awk -F'\t' '$3=="pam_rootok.so" {print $5; exit}')"
[ -n "$rootok_ln" ] || refuse "${PAM_SU} 에 pam_rootok 줄이 없어 삽입 위치를 정할 수 없습니다 (비표준 구성)."
# 주석 처리된 기본 줄(#auth required pam_wheel.so use_uid)이 있으면 그 줄을 활성화, 없으면 rootok 아래 삽입
awk -v r="$rootok_ln" '
    !done && /^[[:space:]]*#[[:space:]]*auth[[:space:]]+required[[:space:]]+pam_wheel\.so[[:space:]]+use_uid[[:space:]]*$/ {
        print "#KISA-U-06# 활성화 (원래: " $0 ")"; print "auth\t\trequired\tpam_wheel.so use_uid"; done = 1; next }
    { print }
    END { if (!done) exit 3 }' "$PAM_SU" > "${WORK}/su"
if [ $? -eq 3 ]; then
    awk -v r="$rootok_ln" '{ print } NR == r { print "auth\t\trequired\tpam_wheel.so use_uid\t# KISA-CIIP U-06" }' "$PAM_SU" > "${WORK}/su"
fi
echo "== U-06 조치 계획 =="
echo "방식     : ${PAM_SU} 에 pam_wheel.so use_uid (wheel 그룹만 su 허용)"
echo "안전장치 : wheel 로그인 가능 계정 →${wm}"
echo "재시작   : 불필요"
echo; diff -u --label "${PAM_SU} (현재)" --label "${PAM_SU} (조치 후)" "$PAM_SU" "${WORK}/su"
[ "$MODE" = dry ] && { echo; echo "(dry-run: 서버는 바뀌지 않았습니다)"; exit 0; }
[ "$(id -u)" -eq 0 ] || [ -n "${KISA_TEST_MODE:-}" ] || refuse "root 권한이 필요합니다."
MANIFEST="$(kisa_manifest_new "$ITEM")" || exit 1
bak="$(kisa_backup "$PAM_SU")" || { echo "[실패] 백업 실패" >&2; exit 1; }
printf 'modified\t%s\t%s\n' "$PAM_SU" "$bak" >> "$MANIFEST"; kisa_write_file "${WORK}/su" "$PAM_SU"
echo; echo "적용     : ${PAM_SU} (백업 ${bak})"
res="$(bash "${SCRIPT_DIR}/check.sh" | grep -o '"result":"[^"]*"' | cut -d'"' -f4)"
if [ "$res" != "양호" ]; then echo "[실패] 재판정 ${res} → 자동 원복" >&2; kisa_manifest_restore "$MANIFEST"; mv "$MANIFEST" "${MANIFEST%.manifest}.failed"; exit 1; fi
echo "[완료] 재판정: 양호. wheel 이 아닌 계정은 이제 su 가 거부됩니다 (sudo 는 영향 없음)"
exit 0
