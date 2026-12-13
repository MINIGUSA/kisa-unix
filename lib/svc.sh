#!/usr/bin/env bash
# 서비스 상태 공용 (U-34~U-63)
#   운영: systemctl · ss · rpm · dnf 를 직접 쓴다 (netstat·lsof 없음 전제 — Rocky 9 미니멀 실측)
#   테스트: 아래 변수가 가리키는 파일로 상태를 흉내 낸다
#     KISA_UNITS    "유닛 active|inactive enabled|disabled" 줄들
#     KISA_PORTS    "proto 주소:포트" 줄들 (ss -tulnH 의 4·5 열과 같은 모양)
#     KISA_PKGS     설치된 패키지 이름 줄들
#     KISA_UPDATES  보안 업데이트 대기 패키지 이름 줄들
ETC="${KISA_ETC:-/etc}"

# unit_on <유닛>   active 이거나 enabled 면 0. 출력: "유닛(active/enabled)"
unit_on() {
    local u="$1" a e
    if [ -n "${KISA_UNITS:-}" ]; then
        read -r _ a e <<< "$(awk -v u="$u" '$1==u' "$KISA_UNITS" 2>/dev/null)"
    else
        command -v systemctl >/dev/null 2>&1 || return 1
        a="$(systemctl is-active "$u" 2>/dev/null)"; e="$(systemctl is-enabled "$u" 2>/dev/null)"
    fi
    if [ "$a" = active ] || [ "$e" = enabled ]; then printf '%s(%s/%s)' "$u" "${a:-?}" "${e:-?}"; return 0; fi
    return 1
}

# units_on <유닛...>   켜진 것만 쉼표로
units_on() { local u out=""; for u in "$@"; do r="$(unit_on "$u")" && out="${out:+${out}, }${r}"; done; printf '%s' "$out"; }

# xinetd_on <서비스...>   /etc/xinetd.d/<서비스> 에 disable = no 인 것 (xinetd 가 켜져 있을 때만 의미)
xinetd_on() {
    local s out=""
    for s in "$@"; do
        [ -f "${ETC}/xinetd.d/$s" ] && grep -qiE '^[[:space:]]*disable[[:space:]]*=[[:space:]]*no' "${ETC}/xinetd.d/$s" && out="${out:+${out}, }xinetd:${s}"
    done
    [ -n "$out" ] && { unit_on xinetd.service >/dev/null || out="${out} (xinetd 꺼짐)"; }
    printf '%s' "$out"
}

# ports_listen <포트...>   루프백이 아닌 주소에서 듣는 것. 출력: "proto 주소:포트"
ports_listen() {
    local dump
    if [ -n "${KISA_PORTS:-}" ]; then dump="$(cat "$KISA_PORTS" 2>/dev/null)"
    else command -v ss >/dev/null 2>&1 || return 0; dump="$(ss -tulnH 2>/dev/null | awk '{print $1, $5}')"; fi
    local p; for p in "$@"; do
        printf '%s\n' "$dump" | awk -v p="$p" '{ n = split($2, a, ":"); if (a[n] == p && $2 !~ /^(127\.|\[::1\]|::1)/) print $1" "$2 }'
    done | sort -u | paste -sd, -
}

# pkg_installed <패키지...>   설치된 것 이름만
pkg_installed() {
    local p out=""
    for p in "$@"; do
        if [ -n "${KISA_PKGS:-}" ]; then grep -qx "$p" "$KISA_PKGS" 2>/dev/null && out="$out $p"
        elif command -v rpm >/dev/null 2>&1; then rpm -q "$p" >/dev/null 2>&1 && out="$out $p"
        fi
    done
    printf '%s' "${out# }"
}

# pending_security <패키지...>   보안 업데이트가 대기 중인 패키지. 캐시만 쓴다(-C) → 폐쇄망에서 멈추지 않음
#   반환 2 = 확인 불가(캐시 없음)
pending_security() {
    if [ -n "${KISA_UPDATES:-}" ]; then local p; for p in "$@"; do grep -qx "$p" "$KISA_UPDATES" && echo "$p"; done | paste -sd, -; return 0; fi
    command -v dnf >/dev/null 2>&1 || return 2
    # dnf4 는 updateinfo list 뒤의 패키지 인자로 걸러 주지 않는다 (lab2 실측: 전체 목록이 나옴) → 이름을 직접 비교
    local out want; out="$(timeout 90 dnf -q -C updateinfo list --security 2>/dev/null)" || return 2
    want="$(printf '%s\n' "$@")"
    printf '%s\n' "$out" | awk 'NF>=3{print $3}' | sed -E 's/\.[^.]+$//; s/-[^-]+-[^-]+$//' | sort -u | grep -Fx "$want" | paste -sd, -
}

# svc_disabled_item "<설명>" "<유닛들>" "<xinetd 이름들>" "<포트들>"
#   켜진 유닛·xinetd 서비스·듣는 포트가 하나도 없으면 양호, 있으면 취약. (사이트 예외: allow/<항목>.list 에 유닛명)
svc_disabled_item() {
    local desc="$1" units="$2" xs="$3" ports="$4" on xo po allowed="" u
    on="$(units_on $units)"; xo="$(xinetd_on $xs)"; po="$(ports_listen $ports)"
    run_cmd "echo 'units: ${on:-없음} / xinetd: ${xo:-없음} / ports: ${po:-없음}'" >/dev/null
    [ -z "${KISA_UNITS:-}" ] && command -v systemctl >/dev/null 2>&1 && [ -n "$units" ] && run_cmd "systemctl is-active ${units} 2>&1 | paste -sd' ' -" >/dev/null
    for u in $units; do site_allowed "$KISA_ITEM_ID" "$u" && allowed="${allowed:+${allowed}, }${u}"; done
    if [ -n "$allowed" ]; then note_evidence "사이트 예외(업무상 필요 등록): ${allowed}"; on="$(printf '%s' "$on" | tr ',' '\n' | grep -vF "$(printf '%s\n' $allowed)" | paste -sd, -)"; fi
    if [ -z "$on$xo$po" ]; then verdict "양호" "${desc} 비활성 (유닛·xinetd·포트 모두 없음)"
    else verdict "취약" "${desc} 활성: $(printf '%s' "${on}${on:+ }${xo}${xo:+ }${po:+포트 ${po}}" | sed 's/ *$//')"; fi
}
