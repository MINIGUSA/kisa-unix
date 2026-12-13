#!/usr/bin/env bash
# U-01 root 계정 원격 접속 제한 — 진단
#
# 가이드 판단 기준 (2026 상세가이드 p.12)
#   양호: 원격터미널 서비스를 사용하지 않거나, 사용 시 root 직접 접속을 차단한 경우
#   취약: 원격터미널 서비스 사용 시 root 직접 접속을 허용한 경우
#
# 구현 메모
#   - SSH: 실효값으로 판정한다. sshd -T(root 필요)를 우선 쓰고, 안 되면 설정 파일을
#     sshd 와 같은 규칙(Include 를 등장 위치에서 펼침, 첫 값 우선)으로 해석한다.
#   - PermitRootLogin 미설정 시 OpenSSH 기본값은 prohibit-password (키 인증 root 로그인 허용).
#   - prohibit-password / without-password / forced-commands-only 도 root 직접 접속이
#     가능하므로 취약으로 본다. 가이드 조치 예시는 'PermitRootLogin No' 이다.
#   - Telnet: 서비스가 동작 중일 때만 /etc/securetty 의 pts 항목을 본다.
#   - 업스트림 대비: sshd_config 본문만 grep 해서 drop-in(sshd_config.d)의 값을 놓치던 문제를 해결.
#
# 테스트용 환경변수 (운영에서는 쓰지 않는다)
#   KISA_SSHD_CONFIG   기본 /etc/ssh/sshd_config
#   KISA_TEST_MODE=1   sshd -T 를 쓰지 않고 파일 해석만 (골든 테스트용)
#   KISA_TEST_SERVICES="ssh"   서비스 동작 여부를 systemctl 대신 이 값으로 (공백 구분: ssh telnet)
#   KISA_SECURETTY     기본 /etc/securetty

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/../../lib/common.sh"

item_init "U-01"

SSHD_CONFIG="${KISA_SSHD_CONFIG:-/etc/ssh/sshd_config}"
SECURETTY="${KISA_SECURETTY:-/etc/securetty}"

require_cmd grep awk

# ---------------------------------------------------------------------------
# 서비스 동작 여부
# ---------------------------------------------------------------------------
service_active() {   # <ssh|telnet>  → 0 동작 / 1 미동작 / 2 판단 불가
    if [ -n "${KISA_TEST_SERVICES+x}" ]; then
        case " $KISA_TEST_SERVICES " in *" $1 "*) return 0 ;; *) return 1 ;; esac
    fi
    command -v systemctl >/dev/null 2>&1 || return 2
    local units
    case "$1" in
        ssh)    units="sshd.service ssh.service sshd.socket ssh.socket" ;;
        telnet) units="telnet.socket telnet.service xinetd.service" ;;
    esac
    local out
    out="$(run_cmd "systemctl is-active ${units} 2>/dev/null")"
    # 출력이 비었으면 systemd 와 통신하지 못한 것이다. '미동작' 으로 읽지 않는다 (업스트림 D-24 유형)
    if [ -z "$out" ]; then
        note_evidence "systemctl 출력이 비어 있음 → systemd 와 통신 불가, 서비스 상태 판단 불가"
        return 2
    fi
    case "$1" in
        telnet)
            # xinetd 는 telnet 이 켜져 있을 때만 의미가 있다
            if printf '%s\n' "$out" | head -n 2 | grep -qx active; then return 0; fi
            if printf '%s\n' "$out" | sed -n 3p | grep -qx active; then
                grep -qsE '^[[:space:]]*disable[[:space:]]*=[[:space:]]*no' /etc/xinetd.d/telnet && return 0
            fi
            return 1 ;;
        *)  printf '%s\n' "$out" | grep -qx active && return 0; return 1 ;;
    esac
}

vuln=0; findings=""
add() { findings="${findings:+${findings} / }$1"; }

# ---------------------------------------------------------------------------
# 1) SSH
# ---------------------------------------------------------------------------
service_active ssh; ssh_state=$?
if [ ! -e "$SSHD_CONFIG" ] && ! command -v sshd >/dev/null 2>&1 && [ ! -x /usr/sbin/sshd ]; then
    note_evidence "SSH: sshd 와 ${SSHD_CONFIG} 가 모두 없음 → SSH 미사용"
    add "SSH 미설치"
elif [ "$ssh_state" -eq 1 ]; then
    note_evidence "SSH: sshd 서비스가 동작 중이 아님 → 가이드 기준 '원격터미널 서비스 미사용'"
    add "SSH 서비스 미동작"
else
    [ "$ssh_state" -eq 2 ] && note_evidence "SSH: systemctl 이 없어 서비스 동작 여부를 알 수 없음 → 동작 중으로 간주하고 설정을 판정"
    value=""; where=""
    SSHD_BIN="$(command -v sshd 2>/dev/null || echo /usr/sbin/sshd)"
    if [ -z "${KISA_TEST_MODE:-}" ] && [ "$(id -u)" -eq 0 ] && [ -x "$SSHD_BIN" ]; then
        out="$(run_cmd "${SSHD_BIN} -T -f ${SSHD_CONFIG} 2>/dev/null | grep -i '^permitrootlogin '")"
        [ $? -eq 0 ] && value="$(printf '%s' "$out" | awk '{print tolower($2); exit}')" && where="sshd -T (실효값)"
    fi
    if [ -z "$value" ]; then
        [ "$(id -u)" -ne 0 ] && note_evidence "root 가 아니어서 sshd -T 를 쓸 수 없음 → 설정 파일 해석으로 판정"
        require_file "$SSHD_CONFIG"
        out="$(run_cmd "grep -rinE '^[[:space:]]*(PermitRootLogin|Include|Match)([[:space:]]|=)' ${SSHD_CONFIG} $(dirname "$SSHD_CONFIG")/sshd_config.d/ 2>/dev/null")"
        first="$(sshd_first_value "$SSHD_CONFIG" PermitRootLogin)"
        if [ -n "$first" ]; then
            value="$(printf '%s' "${first##*:}" | tr 'A-Z' 'a-z')"
            where="${first%:*}"
            note_evidence "sshd 첫 값 우선 규칙으로 해석한 실효 설정: ${first}"
        else
            value="prohibit-password"; where="미설정(OpenSSH 기본값)"
            note_evidence "전역 영역에 PermitRootLogin 설정이 없음 → OpenSSH 기본값 prohibit-password 적용"
        fi
    fi
    case "$value" in
        no)   add "SSH PermitRootLogin no (${where})" ;;
        yes)  vuln=1; add "SSH PermitRootLogin yes 로 root 원격 접속 허용 (${where})" ;;
        prohibit-password|without-password|forced-commands-only)
              vuln=1; add "SSH PermitRootLogin ${value} — 키 인증으로 root 직접 접속 가능 (${where})" ;;
        *)    vuln=2; add "SSH PermitRootLogin 값을 해석할 수 없음: '${value}' (${where})" ;;
    esac
fi

# ---------------------------------------------------------------------------
# 2) Telnet
# ---------------------------------------------------------------------------
service_active telnet; tel_state=$?
if [ "$tel_state" -eq 0 ]; then
    if [ -r "$SECURETTY" ]; then
        pts="$(run_cmd "grep -nE '^[[:space:]]*pts/' ${SECURETTY}")"
        if [ -n "$pts" ]; then vuln=1; add "Telnet 동작 중, ${SECURETTY} 에 pts 항목 존재"
        else add "Telnet 동작 중이나 ${SECURETTY} 에 pts 항목 없음"; fi
    else
        run_cmd "ls -l ${SECURETTY}" >/dev/null
        vuln=1; add "Telnet 동작 중인데 ${SECURETTY} 가 없어 root 접속이 제한되지 않음"
    fi
elif [ "$tel_state" -eq 1 ]; then
    add "Telnet 미사용"
else
    note_evidence "Telnet: systemctl 이 없어 동작 여부를 확인하지 못함"
    add "Telnet 확인 불가"
fi

# ---------------------------------------------------------------------------
# 판정
# ---------------------------------------------------------------------------
if [ "$vuln" -eq 1 ]; then
    verdict "취약" "$findings"
    mark_fixable; mark_requires_restart
elif [ "$vuln" -eq 2 ] || [ "$tel_state" -eq 2 ]; then
    verdict "수동확인" "$findings"
else
    verdict "양호" "$findings"
fi
emit
