#!/usr/bin/env bash
# U-28 접속 IP 및 포트 제한 — 진단 (2026 상세가이드 p.56)
#   양호: 접속을 허용할 특정 호스트에 대한 IP 주소 및 포트 제한을 설정함 / 취약: 설정하지 않음
# RHEL 9 기준
#   - TCP Wrapper(hosts.allow/deny)는 RHEL 8 에서 제거되어 sshd 등이 읽지 않는다 → 있어도 효과 없음 (근거에만 기록)
#   - firewalld 가 기본 방화벽. 활성 zone 마다:
#       zone 에 sources 가 지정돼 있으면 그 zone 의 서비스·포트는 IP 제한된 것
#       interface 로만 묶인 zone 의 services/ports 는 '모든 IP 허용' → 원격 관리·서비스 포트가 여기 있으면 취약
#       rich rule 에 source address 가 있으면 그 서비스는 IP 제한된 것
#       dhcpv6-client 는 클라이언트 응답용이라 제외
#   - firewalld 비활성이면 nftables 규칙(nft list ruleset) 존재 여부로 판단: 규칙 없음 → 취약, 규칙 있음 → 수동확인(해석은 사람)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/../../lib/common.sh"
ETC="${KISA_ETC:-/etc}"
item_init "U-28"
[ -e "${ETC}/hosts.allow" ] || [ -e "${ETC}/hosts.deny" ] && note_evidence "hosts.allow/deny 존재 — RHEL 9 는 tcp_wrappers 가 없어 sshd 등에 적용되지 않음"
if [ -n "${KISA_FW_DUMP:-}" ]; then
    state="running"; dump="$(cat "$KISA_FW_DUMP")"; note_evidence "테스트: firewall 덤프 ${KISA_FW_DUMP}"
else
    require_cmd firewall-cmd
    state="$(run_cmd "firewall-cmd --state 2>&1")"
    dump=""
    if [ "$state" = "running" ]; then
        for z in $(firewall-cmd --get-active-zones 2>/dev/null | awk '/^[^ \t]/{print $1}'); do
            dump="${dump}$(run_cmd "firewall-cmd --zone=${z} --list-all")"$'\n'
        done
    fi
fi
if [ "$state" != "running" ]; then
    rules=""; command -v nft >/dev/null 2>&1 && rules="$(run_cmd "nft list ruleset 2>/dev/null | grep -cE 'ip saddr|ip6 saddr|dport'")"
    if [ "${rules:-0}" -gt 0 ] 2>/dev/null; then verdict "수동확인" "firewalld 비활성, nftables 규칙 ${rules}줄 존재 — IP·포트 제한 여부를 담당자가 확인"
    else verdict "취약" "방화벽(firewalld·nftables)이 동작하지 않아 IP·포트 제한이 없음"; fi
    emit; exit 0
fi
# zone 별 파싱: 이름, sources, services, ports, rich rules
open="$(printf '%s\n' "$dump" | awk '
    /^[^ \t]/ { zone = $1; src = ""; next }
    /^[ \t]+sources:/ { sub(/^[ \t]+sources:[ \t]*/, ""); src = $0; next }
    /^[ \t]+services:/ { sub(/^[ \t]+services:[ \t]*/, ""); if (src == "") { n = split($0, s, " "); for (i = 1; i <= n; i++) if (s[i] != "dhcpv6-client") print zone ":" s[i] } next }
    /^[ \t]+ports:/ { sub(/^[ \t]+ports:[ \t]*/, ""); if (src == "") { n = split($0, s, " "); for (i = 1; i <= n; i++) print zone ":" s[i] } next }')"
limited="$(printf '%s\n' "$dump" | grep -cE 'rule .*source address=')"
note_evidence "모든 IP 에 열린 서비스·포트: $(printf '%s' "$open" | paste -sd, -) / source 제한 rich rule ${limited}개"
if [ -z "$open" ]; then verdict "양호" "firewalld 동작, 모든 IP 에 열린 서비스·포트 없음 (source 제한 규칙 ${limited}개)"
else verdict "취약" "firewalld 는 동작하나 모든 IP 에 열린 서비스·포트: $(printf '%s' "$open" | paste -sd, -) — 허용 IP 를 지정해야 함"; fi
emit
