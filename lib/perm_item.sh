#!/usr/bin/env bash
# 파일 소유자·권한 항목 공용 본체 (U-16 U-18 U-19 U-20 U-21 U-22 U-29 등)
#
# 항목 스크립트는 아래 변수만 정하고 pi_check / pi_fix 를 부른다
#   PI_ITEM     항목 ID
#   PI_FILES    대상 파일 목록 (공백 구분, 없는 파일은 건너뜀)
#   PI_MAX      허용 최대 권한 (8진, 예: 644)
#   PI_OWNERS   허용 소유자 (공백 구분, 예: "root bin sys")
#   PI_ABSENT   대상 파일이 하나도 없을 때 판정: 해당없음 | 양호  (가이드 문구에 따라)
#   PI_ABSENT_REASON  그때의 사유 문장

pi_check() {
    require_cmd stat
    local f found=0 probs="" oks="" r
    run_cmd "ls -ld ${PI_FILES} 2>&1" >/dev/null
    for f in $PI_FILES; do
        [ -e "$f" ] || continue
        found=1
        if r="$(perm_problem "$f" "$PI_MAX" $PI_OWNERS)"; then oks="${oks:+${oks}, }${f}($(file_attr "$f" | awk '{print $1" "$2}'))"
        else probs="${probs:+${probs} / }${r}"; fi
    done
    if [ "$found" = 0 ]; then
        note_evidence "대상 파일 없음: ${PI_FILES}"
        verdict "$PI_ABSENT" "$PI_ABSENT_REASON"
    elif [ -n "$probs" ]; then
        verdict "취약" "$probs (기준: 소유자 ${PI_OWNERS// //}, 권한 ${PI_MAX} 이하)"; mark_fixable
    else
        verdict "양호" "소유자·권한 기준 충족: ${oks}"
    fi
    emit
}

# pi_fix <check.sh 경로> "$@"
pi_fix() {
    local check="$1"; shift
    local MODE="" a f
    for a in "$@"; do case "$a" in --dry-run) MODE=dry ;; --apply) MODE=apply ;; *) echo "알 수 없는 인자: $a" >&2; exit 3 ;; esac; done
    [ -n "$MODE" ] || { echo "사용법: fix.sh --dry-run | --apply" >&2; exit 3; }
    local targets=() plan=()
    for f in $PI_FILES; do
        [ -e "$f" ] || continue
        perm_problem "$f" "$PI_MAX" $PI_OWNERS >/dev/null && continue
        local m u g nm own="-"
        read -r m u g <<< "$(file_attr "$f")"
        nm="$(printf '%o' $(( 8#$m & 8#$PI_MAX )))"
        owner_allowed "$u" $PI_OWNERS || own="${KISA_ROOT_NAME}"
        targets+=("$f"); plan+=("${f}: 권한 ${m} → ${nm}$([ "$own" != "-" ] && echo ", 소유자 ${u} → ${own}")|${own}")
    done
    echo "== ${PI_ITEM} 조치 계획 =="
    echo "기준     : 소유자 ${PI_OWNERS// //}, 권한 ${PI_MAX} 이하 (초과 비트만 제거, 필요한 비트는 유지)"
    echo "재시작   : 불필요"
    [ ${#targets[@]} -eq 0 ] && { echo "변경할 것이 없습니다."; exit 0; }
    local p; for p in "${plan[@]}"; do echo "  ${p%|*}"; done
    [ "$MODE" = dry ] && { echo; echo "(dry-run: 서버는 바뀌지 않았습니다)"; exit 0; }
    [ "$(id -u)" -eq 0 ] || [ -n "${KISA_TEST_MODE:-}" ] || { echo "[거부] root 권한이 필요합니다." >&2; exit 2; }
    local MANIFEST; MANIFEST="$(kisa_manifest_new "$PI_ITEM")" || exit 1
    local i=0
    for f in "${targets[@]}"; do
        local own="${plan[$i]##*|}"
        perm_fix_one "$MANIFEST" "$f" "$PI_MAX" "$own" || { echo "[실패] ${f}" >&2; kisa_manifest_restore "$MANIFEST"; mv "$MANIFEST" "${MANIFEST%.manifest}.failed"; exit 1; }
        i=$((i+1))
    done
    echo "이력     : ${MANIFEST}"
    local res; res="$(bash "$check" | grep -o '"result":"[^"]*"' | cut -d'"' -f4)"
    if [ "$res" != "양호" ]; then echo "[실패] 재판정 ${res} → 자동 원복" >&2; kisa_manifest_restore "$MANIFEST"; mv "$MANIFEST" "${MANIFEST%.manifest}.failed"; exit 1; fi
    echo "[완료] 재판정: 양호"; exit 0
}

# ---------------------------------------------------------------------------
# 여러 대상·대상별 기준 (U-17 U-24 U-31)
#   항목 스크립트가 mp_targets 함수를 정의: 한 줄에 "경로<TAB>최대모드<TAB>허용소유자(공백구분)<TAB>조치소유자"
# ---------------------------------------------------------------------------
mp_check() {   # <사유 접두어> <양호 사유>
    require_cmd stat
    local line p max owners fixown r n=0 probs="" cnt=0
    while IFS=$'\t' read -r p max owners fixown; do
        [ -n "$p" ] || continue; n=$((n+1))
        r="$(perm_problem "$p" "$max" $owners)" || { cnt=$((cnt+1)); [ $cnt -le 30 ] && probs="${probs:+${probs} / }${r}"; }
    done < <(mp_targets)
    note_evidence "점검 대상 ${n}개, 기준 위반 ${cnt}개"
    if [ "$n" = 0 ]; then verdict "${MP_EMPTY:-해당없음}" "${MP_EMPTY_REASON:-점검 대상이 없습니다}"
    elif [ "$cnt" -gt 0 ]; then verdict "취약" "${1} ${cnt}개: ${probs}$([ $cnt -gt 30 ] && echo " 외 $((cnt-30))개")"; mark_fixable
    else verdict "양호" "$2 (${n}개 점검)"; fi
    emit
}

mp_fix() {   # <check.sh> <항목ID> "$@"
    local check="$1" item="$2"; shift 2
    local MODE="" a; for a in "$@"; do case "$a" in --dry-run) MODE=dry ;; --apply) MODE=apply ;; *) echo "알 수 없는 인자: $a" >&2; exit 3 ;; esac; done
    [ -n "$MODE" ] || { echo "사용법: fix.sh --dry-run | --apply" >&2; exit 3; }
    local p max owners fixown m u g nm own lines=()
    while IFS=$'\t' read -r p max owners fixown; do
        [ -n "$p" ] || continue
        perm_problem "$p" "$max" $owners >/dev/null && continue
        read -r m u g <<< "$(file_attr "$p")"
        nm="$(printf '%o' $(( 8#$m & 8#$max )))"; own="-"
        owner_allowed "$u" $owners || own="$fixown"
        lines+=("${p}"$'\t'"${max}"$'\t'"${own}"$'\t'"권한 ${m} → ${nm}$([ "$own" != "-" ] && echo ", 소유자 ${u} → ${own}")")
    done < <(mp_targets)
    echo "== ${item} 조치 계획 =="; echo "재시작   : 불필요"
    [ ${#lines[@]} -eq 0 ] && { echo "변경할 것이 없습니다."; exit 0; }
    local l; for l in "${lines[@]}"; do echo "  ${l%%$'\t'*}: ${l##*$'\t'}"; done
    [ "$MODE" = dry ] && { echo; echo "(dry-run: 서버는 바뀌지 않았습니다)"; exit 0; }
    [ "$(id -u)" -eq 0 ] || [ -n "${KISA_TEST_MODE:-}" ] || { echo "[거부] root 권한이 필요합니다." >&2; exit 2; }
    local MANIFEST; MANIFEST="$(kisa_manifest_new "$item")" || exit 1
    for l in "${lines[@]}"; do
        IFS=$'\t' read -r p max own _ <<< "$l"
        perm_fix_one "$MANIFEST" "$p" "$max" "$own" || { echo "[실패] ${p}" >&2; kisa_manifest_restore "$MANIFEST"; mv "$MANIFEST" "${MANIFEST%.manifest}.failed"; exit 1; }
    done
    echo "이력     : ${MANIFEST}"
    local res; res="$(bash "$check" | grep -o '"result":"[^"]*"' | cut -d'"' -f4)"
    if [ "$res" != "양호" ]; then echo "[실패] 재판정 ${res} → 자동 원복" >&2; kisa_manifest_restore "$MANIFEST"; mv "$MANIFEST" "${MANIFEST%.manifest}.failed"; exit 1; fi
    echo "[완료] 재판정: 양호"; exit 0
}
