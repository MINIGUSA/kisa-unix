#!/usr/bin/env bash
# =============================================================================
# KISA-CIIP Unix 코어 공통 라이브러리
#
# 설계 원칙 (HANDOFF.md 3장)
#   1. 스크립트는 항상 exit 0. 판정은 JSON 으로만 전달한다
#   2. require_cmd 로 선언한 명령이 없으면 emit 이 결과를 '수동확인' 으로 덮어쓴다
#   3. evidence 가 비어 있으면 emit 이 결과를 '오류' 로 강제한다
#   4. 항목명·분류·중요도·가이드 페이지는 guide/unix.tsv 한 곳에서만 읽는다
#   5. 제외 경로·SUID 화이트리스트는 이 파일 한 곳에만 둔다
#
# 금지: set -e / pipefail, jq 의존. (tests/run_tests.sh 가 검사한다)
# 이 파일은 bash 4.2+ 와 coreutils/grep/awk 만 가정한다.
# =============================================================================

KISA_LIB_VERSION="0.5.0"
KISA_RESULTS_ENUM="양호 취약 수동확인 해당없음 오류"

_KISA_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KISA_BASE_DIR="$(cd "${_KISA_LIB_DIR}/.." && pwd)"
KISA_GUIDE_TSV="${KISA_GUIDE_TSV:-${KISA_BASE_DIR}/guide/unix.tsv}"

# evidence 1건당 stdout 최대 길이 (바이트). 결과 JSON 이 비대해지지 않게
KISA_EVIDENCE_MAX="${KISA_EVIDENCE_MAX:-4000}"

# ---------------------------------------------------------------------------
# JSON 문자열 이스케이프 (jq 없이). 제어문자는 \uXXXX 로 바꾼다
# ---------------------------------------------------------------------------
json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    s="${s//$'\b'/\\b}"
    s="${s//$'\f'/\\f}"
    # 나머지 C0 제어문자 제거
    s="$(printf '%s' "$s" | tr -d '\000-\010\013\016-\037')"
    printf '%s' "$s"
}

# ---------------------------------------------------------------------------
# kisa_redact "<문자열>"   결과(evidence·reason)에 남기기 전에 민감값을 가린다 — 안전망
#   - 비밀번호 해시 ($1$ $5$ $6$ $y$ $2b$ … crypt 형식)  → [가림:비밀번호 해시]
#   - 개인 키 블록 (-----BEGIN … PRIVATE KEY----- ~ END)   → [가림:개인 키]
#   패턴으로 잡히는 것만 가린다. 평문 비밀번호·SNMP 커뮤니티처럼 형식이 없는 값은
#   항목 스크립트가 처음부터 evidence 에 넣지 않아야 한다 (docs/AGENT_INTERFACE.md).
#   대부분의 출력에는 해당 문자가 없으므로 그때는 프로세스를 띄우지 않는다.
# ---------------------------------------------------------------------------
kisa_redact() {
    case "$1" in
        *'$'*|*'PRIVATE KEY'*) ;;
        *) printf '%s' "$1"; return 0 ;;
    esac
    printf '%s\n' "$1" \
        | sed -E 's#\$(1|2[abxy]?|5|6|7|y|gy|sha1|md5|argon2[a-z]*)\$[./A-Za-z0-9$=,+-]{8,}#[가림:비밀번호 해시]#g' \
        | awk '/-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----/ { print "[가림:개인 키]"; skip = 1 }
               skip { if ($0 ~ /-----END [A-Z0-9 ]*PRIVATE KEY-----/) skip = 0; next }
               { print }'
}

_kisa_now() { date '+%Y-%m-%dT%H:%M:%S%z'; }

# ---------------------------------------------------------------------------
# item_init <item_id>
#   항목 상태를 초기화한다. 항목명 등 메타데이터는 guide/unix.tsv 에서 읽는다.
#   evidence·deps 는 하위 셸($(...))에서도 누적되도록 임시 파일에 쌓는다.
# ---------------------------------------------------------------------------
item_init() {
    KISA_ITEM_ID="$1"
    KISA_TITLE="미확인"; KISA_CATEGORY="미확인"; KISA_SEVERITY="미확인"; KISA_GUIDE_PAGE=""
    if [ -r "$KISA_GUIDE_TSV" ]; then
        local line
        line="$(awk -F'\t' -v id="$KISA_ITEM_ID" '$1==id {print; exit}' "$KISA_GUIDE_TSV")"
        if [ -n "$line" ]; then
            IFS=$'\t' read -r _ KISA_CATEGORY KISA_TITLE KISA_SEVERITY KISA_GUIDE_PAGE <<< "$line"
        fi
    fi
    KISA_GUIDE_REF="2026 상세가이드 ${KISA_ITEM_ID}"
    [ -n "$KISA_GUIDE_PAGE" ] && KISA_GUIDE_REF="${KISA_GUIDE_REF} (p.${KISA_GUIDE_PAGE})"

    KISA_RESULT=""; KISA_REASON=""
    KISA_FIXABLE=false; KISA_REQUIRES_RESTART=false
    KISA_TMP="$(mktemp -d "${TMPDIR:-/tmp}/kisa.${KISA_ITEM_ID}.XXXXXX")"
    : > "${KISA_TMP}/evidence"; : > "${KISA_TMP}/deps"
}

# ---------------------------------------------------------------------------
# require_cmd <cmd>...   판정에 "실제로 쓰는" 명령만 선언할 것 (남발 금지)
# require_file <path>... 판정에 반드시 필요한 파일
#   없으면 deps 에 found:false 가 기록되고, emit 이 결과를 수동확인으로 바꾼다.
#   반환값: 모두 있으면 0, 하나라도 없으면 1
# ---------------------------------------------------------------------------
require_cmd() {
    local c rc=0 found
    for c in "$@"; do
        if command -v "$c" >/dev/null 2>&1; then found=true; else found=false; rc=1; fi
        printf '{"cmd":"%s","found":%s}\n' "$(json_escape "$c")" "$found" >> "${KISA_TMP}/deps"
    done
    return $rc
}

require_file() {
    local f rc=0 found
    for f in "$@"; do
        if [ -e "$f" ]; then found=true; else found=false; rc=1; fi
        printf '{"file":"%s","found":%s}\n' "$(json_escape "$f")" "$found" >> "${KISA_TMP}/deps"
    done
    return $rc
}

# ---------------------------------------------------------------------------
# run_cmd "<명령 문자열>"
#   명령을 실행해 stdout 을 그대로 출력하고, 명령·종료코드·출력을 evidence 에 남긴다.
#   절대 죽지 않는다. 반환값 = 명령의 종료코드.
#   반드시 캡처해서 쓸 것:   val="$(run_cmd "...")"; rc=$?
# ---------------------------------------------------------------------------
run_cmd() {
    local cmd="$1" out rc shown
    out="$(bash -c "$cmd" 2>"${KISA_TMP}/stderr")"
    rc=$?
    shown="$(kisa_redact "$out")"      # 기록용만 가린다. 호출자에게 돌려주는 출력($out)은 그대로라 판정에는 영향이 없다
    if [ "${#shown}" -gt "$KISA_EVIDENCE_MAX" ]; then
        shown="${shown:0:$KISA_EVIDENCE_MAX}...(생략됨, 전체 ${#out}자)"
    fi
    local err; err="$(kisa_redact "$(head -c 1000 "${KISA_TMP}/stderr")")"
    printf '{"cmd":"%s","exit":%d,"stdout":"%s","stderr":"%s"}\n' \
        "$(json_escape "$(kisa_redact "$cmd")")" "$rc" "$(json_escape "$shown")" "$(json_escape "$err")" >> "${KISA_TMP}/evidence"
    printf '%s' "$out"
    return $rc
}

# note_evidence "<판단 근거 문장>"   명령이 아닌 판단 과정을 남긴다
note_evidence() {
    printf '{"note":"%s"}\n' "$(json_escape "$(kisa_redact "$1")")" >> "${KISA_TMP}/evidence"
}

# verdict <양호|취약|수동확인|해당없음|오류> "<사유>"
verdict() {
    KISA_RESULT="$1"; KISA_REASON="$2"
}

mark_fixable()          { KISA_FIXABLE=true; }
mark_requires_restart() { KISA_REQUIRES_RESTART=true; }

_kisa_join_lines() {  # 파일의 JSON 줄들을 쉼표로 이어 배열 본문으로
    awk 'NF { if (n++) printf ","; printf "%s", $0 }' "$1"
}

# ---------------------------------------------------------------------------
# emit   항상 마지막에 호출한다. 불변식을 검사한 뒤 JSON 1개를 stdout 으로 낸다
# ---------------------------------------------------------------------------
emit() {
    local result="$KISA_RESULT" reason="$KISA_REASON"

    # 불변식 1: 판정 값은 5종 중 하나
    if [ -z "$result" ]; then
        result="오류"; reason="[내부 오류] verdict 가 호출되지 않았습니다."
    else
        case " $KISA_RESULTS_ENUM " in
            *" $result "*) ;;
            *) reason="[내부 오류] 허용되지 않는 판정 값: '${result}'"; result="오류" ;;
        esac
    fi

    # 불변식 2: 근거 없는 판정 금지
    if ! grep -q . "${KISA_TMP}/evidence" 2>/dev/null; then
        result="오류"; reason="[근거 없음] evidence 가 비어 있어 판정을 신뢰할 수 없습니다. (원래 사유: ${reason})"
    fi

    # 불변식 3: 의존 명령·파일 부재 → 수동확인 (오류는 그대로 둔다)
    if [ "$result" != "오류" ] && grep -q '"found":false' "${KISA_TMP}/deps" 2>/dev/null; then
        local missing
        missing="$(grep '"found":false' "${KISA_TMP}/deps" | sed -E 's/.*"(cmd|file)":"([^"]*)".*/\2/' | paste -sd, -)"
        reason="[의존 명령·파일 부재: ${missing}] 원래 판정 '${result}' 을(를) 신뢰할 수 없어 수동확인으로 변경합니다. (원래 사유: ${reason})"
        result="수동확인"
    fi

    printf '{'
    printf '"item_id":"%s",' "$(json_escape "$KISA_ITEM_ID")"
    printf '"title":"%s",' "$(json_escape "$KISA_TITLE")"
    printf '"category":"%s",' "$(json_escape "$KISA_CATEGORY")"
    printf '"severity":"%s",' "$(json_escape "$KISA_SEVERITY")"
    printf '"guide_ref":"%s",' "$(json_escape "$KISA_GUIDE_REF")"
    printf '"result":"%s",' "$(json_escape "$result")"
    printf '"reason":"%s",' "$(json_escape "$(kisa_redact "$reason")")"
    printf '"fixable":%s,' "$KISA_FIXABLE"
    printf '"requires_restart":%s,' "$KISA_REQUIRES_RESTART"
    printf '"deps":[%s],' "$(_kisa_join_lines "${KISA_TMP}/deps")"
    printf '"evidence":[%s],' "$(_kisa_join_lines "${KISA_TMP}/evidence")"
    printf '"lib_version":"%s",' "$KISA_LIB_VERSION"
    printf '"checked_at":"%s"' "$(_kisa_now)"
    printf '}\n'

    [ -n "$KISA_TMP" ] && [ -d "$KISA_TMP" ] && rm -rf "$KISA_TMP"
    return 0
}

# =============================================================================
# 제외 경로 · 화이트리스트 (원칙 5: 항목마다 따로 만들지 않는다)
# =============================================================================

# is_excluded_path <path>   진단 범위에서 빼야 하는 경로면 0
is_excluded_path() {
    case "$1" in
        /proc|/proc/*|/sys|/sys/*|/run|/run/*|/dev/pts|/dev/pts/*) return 0 ;;
        /var/lib/docker/*|/var/lib/containerd/*|/var/lib/containers/*) return 0 ;;
        /snap/*|/var/lib/snapd/*) return 0 ;;
    esac
    return 1
}

# suid_whitelist   RHEL9/Rocky9 minimal·server 기본 설치의 SUID/SGID 바이너리
#   (U-23 에서 사용. 추가 시 근거를 주석으로 남길 것)
suid_whitelist() {
    cat <<'WL'
/usr/bin/chage
/usr/bin/gpasswd
/usr/bin/newgrp
/usr/bin/su
/usr/bin/sudo
/usr/bin/passwd
/usr/bin/mount
/usr/bin/umount
/usr/bin/crontab
/usr/bin/pkexec
/usr/bin/write
/usr/bin/chfn
/usr/bin/chsh
/usr/bin/at
/usr/sbin/unix_chkpwd
/usr/sbin/pam_timestamp_check
/usr/sbin/grub2-set-bootflag
/usr/sbin/userhelper
/usr/libexec/openssh/ssh-keysign
/usr/libexec/utempter/utempter
/usr/lib/polkit-1/polkit-agent-helper-1
/usr/libexec/dbus-1/dbus-daemon-launch-helper
WL
}

# =============================================================================
# 설정 파일 해석 도우미
# =============================================================================

# sshd_first_value <main_config> <keyword>
#   전역 영역(Match 이전)에서 keyword 가 처음 등장하는 값을 "파일:행:값" 으로 출력.
#   sshd 는 같은 키워드의 첫 값을 쓴다(first match wins). Include 는 등장 위치에서 펼친다.
#   반환값: 찾으면 0, 전역 영역에 없으면 1
sshd_first_value() {
    local main="$1" key="$2"
    [ -r "$main" ] || return 1
    awk -v key="$key" -v main="$main" '
        function scan(file,   line, n, a, i, cmd, inc) {
            n = 0
            while ((getline line < file) > 0) {
                n++
                sub(/^[[:space:]]+/, "", line)
                if (line ~ /^#/ || line == "") continue
                split(line, a, /[[:space:]=]+/)
                if (tolower(a[1]) == "match") { close(file); return 2 }
                if (tolower(a[1]) == "include" && file == main) {
                    for (i = 2; a[i] != ""; i++) {
                        inc = a[i]; if (inc !~ /^\//) inc = dir "/" inc
                        cmd = "LC_ALL=C bash -c '\''shopt -s nullglob; for f in " inc "; do [ -f \"$f\" ] && echo \"$f\"; done'\''"
                        while ((cmd | getline f) > 0) { if (scan(f) == 1) { close(cmd); close(file); return 1 } }
                        close(cmd)
                    }
                    continue
                }
                if (tolower(a[1]) == tolower(key)) { print file ":" n ":" a[2]; close(file); return 1 }
            }
            close(file); return 0
        }
        BEGIN { dir = main; sub(/\/[^\/]*$/, "", dir); exit (scan(main) == 1 ? 0 : 1) }'
}

# kisa_backup <path>   <path>.kisa-bak-YYYYmmdd-HHMMSS 로 복사(속성 보존)하고 백업 경로를 출력
kisa_backup() {
    local src="$1" dst
    dst="${src}.kisa-bak-$(date '+%Y%m%d-%H%M%S')"
    cp -p "$src" "$dst" || return 1
    printf '%s' "$dst"
}

# kisa_write_file <tmp> <path>
#   mv 가 아니라 덮어쓰기로 교체한다 → inode·소유자·권한·SELinux 문맥 유지 (ADR-10)
kisa_write_file() {
    cat "$1" > "$2"
}

# =============================================================================
# 조치 이력(manifest) — fix.sh 가 무엇을 바꿨는지 기록하고 rollback.sh 가 역순으로 되돌린다
#   위치: ${KISA_STATE_DIR}/<item>/<YYYYmmdd-HHMMSS>.manifest
#   형식(탭 구분): modified<TAB><경로><TAB><백업 경로>   |   created<TAB><경로>
# =============================================================================
KISA_STATE_DIR="${KISA_STATE_DIR:-/var/lib/kisa-unix}"

kisa_manifest_new() {   # <item_id>  → 새 manifest 경로 출력
    local d="${KISA_STATE_DIR}/$1"
    mkdir -p "$d" && chmod 700 "$d" || return 1
    local m="${d}/$(date '+%Y%m%d-%H%M%S').manifest"
    : > "$m" && chmod 600 "$m" && printf '%s' "$m"
}

kisa_manifest_latest() {   # <item_id>  → 아직 되돌리지 않은 가장 최근 manifest
    ls -1 "${KISA_STATE_DIR}/$1/"*.manifest 2>/dev/null | LC_ALL=C sort | tail -n 1
}

# kisa_manifest_restore <manifest>   기록의 역순으로 되돌린다. 실패 건수를 반환
kisa_manifest_restore() {
    local m="$1" fails=0 kind path bak
    [ -r "$m" ] || return 1
    while IFS=$'\t' read -r kind path bak; do
        case "$kind" in
            modified)
                if [ -r "$bak" ]; then kisa_write_file "$bak" "$path" || fails=$((fails+1))
                else echo "  [실패] 백업 없음: $bak" >&2; fails=$((fails+1)); fi ;;
            created)
                rm -f -- "$path" || fails=$((fails+1)) ;;
            attr)   # attr<TAB>경로<TAB>모드 소유자:그룹  — chmod/chown 되돌리기
                local m o; m="${bak%% *}"; o="${bak#* }"
                chown -h "$o" -- "$path" 2>/dev/null || [ -n "${KISA_TEST_MODE:-}" ] || fails=$((fails+1))
                chmod "$m" -- "$path" || fails=$((fails+1)) ;;
        esac
    done < <(tac "$m")
    return $fails
}

# =============================================================================
# PAM · key=value 설정 해석 (U-02, U-03 등에서 공용)
# =============================================================================

# pam_stack <pam 파일> <type: auth|account|password|session>
#   해당 type 의 줄만 순서대로 출력:  순번<TAB>control<TAB>module<TAB>args<TAB>원래행번호
#   '-password' 같은 선택 로드 접두사와 '[success=1 default=ignore]' 형태의 control 을 처리한다.
#   include/substack 는 펼치지 않는다 (module 칸에 대상 이름이 온다).
pam_stack() {
    [ -r "$1" ] || return 1
    awk -v want="$2" '
        { line = $0; sub(/#.*/, "", line) }
        line ~ /^[[:space:]]*$/ { next }
        {
            n = split(line, f, /[[:space:]]+/); i = 1
            if (f[1] == "") i = 2
            t = f[i]; sub(/^-/, "", t)
            if (t != want) next
            i++; ctl = f[i]
            if (ctl ~ /^\[/) { while (ctl !~ /\]$/ && i < n) { i++; ctl = ctl " " f[i] } }
            i++; mod = f[i]; sub(/^.*\//, "", mod)
            args = ""; for (j = i + 1; j <= n; j++) if (f[j] != "") args = args (args == "" ? "" : " ") f[j]
            k++; printf "%d\t%s\t%s\t%s\t%d\n", k, ctl, mod, args, NR
        }' "$1"
}

# pam_arg <args 문자열> <key>   "key=value" 의 value, 플래그만 있으면 "yes", 없으면 빈 값 (반환 1)
pam_arg() {
    local a
    for a in $1; do
        case "$a" in
            "$2"=*) printf '%s' "${a#*=}"; return 0 ;;
            "$2")   printf 'yes'; return 0 ;;
        esac
    done
    return 1
}

# conf_last <key> <file>...
#   "key = value" 형식 파일들을 순서대로 읽어 마지막 값을 "파일:행:값" 으로 출력 (나중 것이 이긴다).
#   값 없이 key 만 있는 줄(플래그)은 값 "yes". 없으면 반환 1.
conf_last() {
    local key="$1"; shift
    local f out=""
    for f in "$@"; do
        [ -r "$f" ] || continue
        local hit
        hit="$(awk -v k="$key" '
            { line = $0; sub(/#.*/, "", line); gsub(/^[[:space:]]+|[[:space:]]+$/, "", line) }
            line == "" { next }
            {
                split(line, p, /[[:space:]]*=[[:space:]]*/)
                if (p[1] == k) { v = (index(line, "=") ? p[2] : "yes"); last = NR ":" v }
            }
            END { if (last != "") print last }' "$f")"
        [ -n "$hit" ] && out="${f}:${hit}"
    done
    [ -n "$out" ] || return 1
    printf '%s' "$out"
}

# conf_d_files <dir>   <dir>/*.conf 를 C 로케일 알파벳 순으로
conf_d_files() {
    [ -d "$1" ] || return 0
    LC_ALL=C ls -1 "$1"/*.conf 2>/dev/null | LC_ALL=C sort
}

# authselect_managed   PAM 이 authselect 로 관리되면 0
#   테스트: KISA_AUTHSELECT_MANAGED=0|1 로 강제
authselect_managed() {
    if [ -n "${KISA_AUTHSELECT_MANAGED:-}" ]; then [ "$KISA_AUTHSELECT_MANAGED" = 1 ]; return; fi
    local sa="${KISA_PAM_SYSTEM_AUTH:-/etc/pam.d/system-auth}"
    case "$(readlink -f "$sa" 2>/dev/null)" in /etc/authselect/*) return 0 ;; esac
    command -v authselect >/dev/null 2>&1 && authselect current >/dev/null 2>&1 && return 0
    return 1
}

# kisa_rollback_latest <item_id>   rollback.sh 공용 본체. 종료코드: 0 성공 / 1 실패 / 2 이력 없음
kisa_rollback_latest() {
    local item="$1" m
    m="$(kisa_manifest_latest "$item")"
    [ -n "$m" ] || { echo "되돌릴 조치 이력이 없습니다." >&2; return 2; }
    echo "되돌릴 이력: ${m}"; sed 's/^/   /' "$m"
    if ! kisa_manifest_restore "$m"; then
        echo "[실패] 일부 파일을 복원하지 못했습니다. 위 이력을 보고 수동 확인하세요." >&2; return 1
    fi
    mv "$m" "${m%.manifest}.rolledback"
    echo "[완료] 복원했습니다."
    return 0
}

kisa_rollback_list() {
    local found=0 m
    for m in $(ls -1 "${KISA_STATE_DIR}/$1/"*.manifest 2>/dev/null | LC_ALL=C sort -r); do
        found=1; echo "== ${m}"; sed 's/^/   /' "$m"
    done
    [ "$found" -eq 1 ] || echo "되돌릴 조치 이력이 없습니다."
}

# =============================================================================
# 계정 파일 (U-04~U-13 공용). 테스트는 KISA_PASSWD 등으로 fixture 를 가리킨다
# =============================================================================
KISA_PASSWD="${KISA_PASSWD:-/etc/passwd}"
KISA_SHADOW="${KISA_SHADOW:-/etc/shadow}"
KISA_GROUP="${KISA_GROUP:-/etc/group}"
KISA_LOGIN_DEFS="${KISA_LOGIN_DEFS:-/etc/login.defs}"

# shell_is_nologin <shell>   로그인 불가 셸이면 0
shell_is_nologin() {
    case "$1" in */nologin|*/false|/bin/false|/usr/bin/false|"") return 0 ;; esac
    return 1
}

# login_users   로그인 가능한 셸을 가진 계정 "이름:UID:셸" (root 포함)
login_users() {
    awk -F: '$7 !~ /(nologin|false)$/ && $7 != "" && $1 != "sync" && $1 != "shutdown" && $1 != "halt" {print $1":"$3":"$7}' "$KISA_PASSWD"
}

# regular_users   UID 1000 이상 60000 이하(RHEL9 login.defs UID_MIN~UID_MAX) 이면서 로그인 가능한 계정 이름
regular_users() {
    local umin umax
    umin="$(awk '$1=="UID_MIN"{print $2}' "$KISA_LOGIN_DEFS" 2>/dev/null)"; umin="${umin:-1000}"
    umax="$(awk '$1=="UID_MAX"{print $2}' "$KISA_LOGIN_DEFS" 2>/dev/null)"; umax="${umax:-60000}"
    awk -F: -v a="$umin" -v b="$umax" '$3>=a && $3<=b && $7 !~ /(nologin|false)$/ {print $1}' "$KISA_PASSWD"
}

# group_members <그룹명>   보조 구성원(/etc/group 4번째 필드) + 이 그룹을 기본 그룹으로 쓰는 계정
group_members() {
    local gid
    gid="$(awk -F: -v g="$1" '$1==g {print $3}' "$KISA_GROUP")"
    [ -n "$gid" ] || return 1
    { awk -F: -v g="$1" '$1==g {n=split($4,m,","); for(i=1;i<=n;i++) if (m[i]!="") print m[i]}' "$KISA_GROUP"
      awk -F: -v g="$gid" '$4==g {print $1}' "$KISA_PASSWD"; } | sort -u
}

# is_int <값>   정수(음수 포함)면 0
is_int() { case "$1" in ''|*[!0-9-]*|-|*-*-*) return 1 ;; esac; case "$1" in ?*-*) return 1 ;; esac; return 0; }

# =============================================================================
# 파일 권한·소유자 (U-14~U-33 공용)
#   "권한이 644 이하" = 허용 비트(644) 밖의 비트가 하나도 없음 (특수 비트 포함). (mode & ~max) == 0
#   테스트: 일반 계정으로 돌리는 lab 테스트에서도 소유자 검사가 되도록 KISA_ROOT_NAME 으로 'root' 를 대신한다
# =============================================================================
KISA_ROOT_NAME="${KISA_ROOT_NAME:-root}"

# file_attr <경로>  → "8진모드 소유자 그룹" (심볼릭 링크는 따라간다)
file_attr() { stat -Lc '%a %U %G' -- "$1" 2>/dev/null; }

# mode_within <모드> <최대모드>   8진 문자열. 초과 비트가 없으면 0
mode_within() { [ $(( 8#$1 & ~8#$2 & 8#7777 )) -eq 0 ]; }

# owner_allowed <소유자> <허용목록 공백구분, 'root' 는 KISA_ROOT_NAME 으로 치환>
owner_allowed() {
    local o="$1" a; shift
    for a in "$@"; do [ "$a" = root ] && a="$KISA_ROOT_NAME"; [ "$o" = "$a" ] && return 0; done
    return 1
}

# perm_problem <경로> <최대모드> <허용소유자...>   문제가 있으면 사유를 출력하고 1, 없으면 0 (없는 파일은 2)
perm_problem() {
    local p="$1" max="$2"; shift 2
    local at m u g msg=""
    at="$(file_attr "$p")" || return 2
    set -- "$@"; read -r m u g <<< "$at"
    owner_allowed "$u" "$@" || msg="소유자 ${u}"
    if ! mode_within "$m" "$max"; then
        local ex; ex="$(printf '%03o' $(( 8#$m & ~8#$max & 8#7777 )))"
        msg="${msg:+${msg}, }권한 ${m}($(perm_bits_desc "$ex") 허용 안 됨)"
    fi
    [ -z "$msg" ] && return 0
    printf '%s: %s' "$p" "$msg"; return 1
}

# perm_bits_desc <8진 초과비트>   사람이 읽는 설명 (예: 022 → "group·other 쓰기")
perm_bits_desc() {
    local b=$(( 8#$1 )) d=""
    [ $(( b & 8#4000 )) -ne 0 ] && d="${d} SUID"; [ $(( b & 8#2000 )) -ne 0 ] && d="${d} SGID"; [ $(( b & 8#1000 )) -ne 0 ] && d="${d} sticky"
    local who w r x
    for who in user:6 group:3 other:0; do
        local n="${who%%:*}" sh="${who##*:}" p=""
        [ $(( (b >> sh) & 4 )) -ne 0 ] && p="${p}읽기"; [ $(( (b >> sh) & 2 )) -ne 0 ] && p="${p:+${p}·}쓰기"; [ $(( (b >> sh) & 1 )) -ne 0 ] && p="${p:+${p}·}실행"
        [ -n "$p" ] && d="${d} ${n} ${p}"
    done
    printf '%s' "${d# }"
}

# kisa_attr_record <manifest> <경로>   현재 모드·소유자를 기록 (되돌리기용)
kisa_attr_record() {
    local at m u g; at="$(stat -c '%a %U %G' -- "$2")" || return 1
    read -r m u g <<< "$at"
    printf 'attr\t%s\t%s %s:%s\n' "$2" "$m" "$u" "$g" >> "$1"
}

# perm_fix_one <manifest> <경로> <최대모드> <새소유자|->   기록 후 초과 비트 제거·소유자 변경
perm_fix_one() {
    local man="$1" p="$2" max="$3" own="$4" m nm
    kisa_attr_record "$man" "$p" || return 1
    m="$(stat -c '%a' -- "$p")"
    nm="$(printf '%o' $(( 8#$m & 8#$max )))"
    [ "$own" != "-" ] && { chown "$own" -- "$p" 2>/dev/null || [ -n "${KISA_TEST_MODE:-}" ] || return 1; }
    chmod "$nm" -- "$p"
}

# local_fs_mounts   로컬 파일시스템 마운트 지점 (find -xdev 대상)
local_fs_mounts() {
    if [ -n "${KISA_SCAN_ROOTS:-}" ]; then printf '%s\n' $KISA_SCAN_ROOTS; return; fi
    findmnt -rn -t xfs,ext4,ext3,ext2,btrfs -o TARGET 2>/dev/null || echo /
}

# =============================================================================
# 사이트 예외 목록 — 가이드가 "존재 이유를 인지하고 있는 경우 양호" 로 허용하는 항목용 (U-23, U-25, U-33 등)
#   ${KISA_SITE_DIR}/allow/<항목>.list   한 줄에 경로 하나 (# 주석 가능). 담당자가 사유와 함께 등록한다
# =============================================================================
KISA_SITE_DIR="${KISA_SITE_DIR:-/etc/kisa-unix}"
site_allowed() {   # <항목> <경로>  → 등록돼 있으면 0
    local f="${KISA_SITE_DIR}/allow/$1.list"
    [ -r "$f" ] || return 1
    awk -v p="$2" '{ sub(/#.*/, ""); gsub(/^[[:space:]]+|[[:space:]]+$/, "") } $0 == p { found = 1 } END { exit !found }' "$f"
}

# scan_find <find 조건...>   로컬 파일시스템 전체를 -xdev 로 훑되 가상·컨테이너 경로는 뺀다. 결과는 경로 한 줄씩
scan_find() {
    local m
    for m in $(local_fs_mounts); do
        find "$m" -xdev \( -path /proc -o -path /sys -o -path /run -o -path /dev \
            -o -path /var/lib/docker -o -path /var/lib/containerd -o -path /var/lib/containers \
            -o -path /snap -o -path /var/lib/snapd \) -prune -o "$@" -print 2>/dev/null
    done | sort -u
}

# results_table <결과 JSON>  → "항목 판정 fixable requires_restart" 줄들 (jq 없이, 항목마다 첫 일치만)
results_table() {
    sed 's/{"item_id":/\n&/g' "$1" 2>/dev/null | awk '
        /^\{"item_id":"U-[0-9][0-9]"/ {
            id=substr($0, 13, 4)
            r="?"; if (match($0, /"result":"[^"]*"/)) r=substr($0, RSTART+10, RLENGTH-11)
            f="false"; if (match($0, /"fixable":(true|false)/)) f=substr($0, RSTART+10, RLENGTH-10)
            s="false"; if (match($0, /"requires_restart":(true|false)/)) s=substr($0, RSTART+19, RLENGTH-19)
            print id, r, f, s
        }'
}
