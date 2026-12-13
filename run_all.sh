#!/usr/bin/env bash
# KISA-CIIP Unix 코어 — 전체 실행기
#
# 사용법
#   sudo bash run_all.sh                 구현된 전 항목 진단
#   sudo bash run_all.sh U-01 U-02       지정 항목만
#   옵션: --out <디렉터리>  결과 저장 위치 (기본: ./results)
#         --quiet           화면 요약표 생략
#
# 불변식
#   - 실행한 항목 수 = 결과 수. 스크립트가 죽거나 JSON 을 내지 않아도 '오류' 결과로 채운다
#   - 결과 JSON 의 result 는 5종(양호/취약/수동확인/해당없음/오류) 중 하나
# 출력: <out>/<호스트>-<시각>.json  (통합 결과)  경로를 마지막 줄에 출력한다

BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${BASE}/lib/common.sh"

OUT="${BASE}/results"; QUIET=0; SEL=()
while [ $# -gt 0 ]; do
    case "$1" in
        --out) OUT="$2"; shift 2 ;;
        --quiet) QUIET=1; shift ;;
        U-[0-9][0-9]) SEL+=("$1"); shift ;;
        *) echo "알 수 없는 인자: $1" >&2; exit 3 ;;
    esac
done

[ "$(id -u)" -eq 0 ] || echo "[주의] root 가 아닙니다. 일부 항목은 '수동확인'·'오류' 로 나올 수 있습니다. (sudo 권장)" >&2

# 실행 대상 결정
if [ ${#SEL[@]} -eq 0 ]; then
    for d in "${BASE}"/items/U-[0-9][0-9]; do [ -f "${d}/check.sh" ] && SEL+=("$(basename "$d")"); done
fi
total_guide="$(awk -F'\t' '$1 ~ /^U-[0-9][0-9]$/' "$KISA_GUIDE_TSV" | wc -l)"

mkdir -p "$OUT" || { echo "결과 디렉터리를 만들 수 없습니다: $OUT" >&2; exit 1; }
HOST="$(hostname -s 2>/dev/null || hostname)"
STAMP="$(date '+%Y%m%d-%H%M%S')"
RESULT="${OUT}/${HOST}-${STAMP}.json"
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/kisa-run.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT
STARTED="$(date '+%Y-%m-%dT%H:%M:%S%z')"

TIMEOUT_BIN="$(command -v timeout 2>/dev/null)"
ITEM_TIMEOUT="${KISA_ITEM_TIMEOUT:-300}"

synth_error() {   # <id> <사유>   스크립트가 결과를 못 냈을 때 대신 채우는 결과
    local id="$1" why="$2" title="미확인" cat="미확인" sev="미확인" page=""
    local line; line="$(awk -F'\t' -v id="$id" '$1==id {print; exit}' "$KISA_GUIDE_TSV")"
    [ -n "$line" ] && IFS=$'\t' read -r _ cat title sev page <<< "$line"
    printf '{"item_id":"%s","title":"%s","category":"%s","severity":"%s","guide_ref":"2026 상세가이드 %s%s","result":"오류","reason":"%s","fixable":false,"requires_restart":false,"deps":[],"evidence":[{"note":"%s"}],"lib_version":"%s","checked_at":"%s"}\n' \
        "$id" "$(json_escape "$title")" "$(json_escape "$cat")" "$(json_escape "$sev")" "$id" "${page:+ (p.$page)}" \
        "$(json_escape "$why")" "$(json_escape "run_all.sh 가 대신 기록한 결과")" "$KISA_LIB_VERSION" "$(date '+%Y-%m-%dT%H:%M:%S%z')"
}

: > "${TMPD}/items"
for id in "${SEL[@]}"; do
    chk="${BASE}/items/${id}/check.sh"
    if [ ! -f "$chk" ]; then
        synth_error "$id" "[미구현] items/${id}/check.sh 가 없습니다." >> "${TMPD}/items"; continue
    fi
    if [ -n "$TIMEOUT_BIN" ]; then
        "$TIMEOUT_BIN" "$ITEM_TIMEOUT" bash "$chk" > "${TMPD}/out" 2> "${TMPD}/err"; rc=$?
    else
        bash "$chk" > "${TMPD}/out" 2> "${TMPD}/err"; rc=$?
    fi
    json="$(tr -d '\n' < "${TMPD}/out")"
    res="$(printf '%s' "$json" | grep -o '"result":"[^"]*"' | head -n 1 | cut -d'"' -f4)"
    if [ "$rc" -eq 124 ]; then
        synth_error "$id" "[시간 초과] ${ITEM_TIMEOUT}초 안에 끝나지 않았습니다." >> "${TMPD}/items"
    elif case "$json" in "{\"item_id\":\"${id}\""*"}") false ;; *) true ;; esac; then
        synth_error "$id" "[결과 없음] check.sh 가 올바른 JSON 을 내지 않았습니다. (종료코드 ${rc}, stderr: $(tail -c 300 "${TMPD}/err" | tr '\n' ' '))" >> "${TMPD}/items"
    elif case " $KISA_RESULTS_ENUM " in *" $res "*) false ;; *) true ;; esac; then
        synth_error "$id" "[계약 위반] 허용되지 않는 result 값: '${res}'" >> "${TMPD}/items"
    else
        printf '%s\n' "$json" >> "${TMPD}/items"
    fi
done

count() { grep -c "\"result\":\"$1\"" "${TMPD}/items"; }
n_run="$(grep -c . "${TMPD}/items")"
if [ "$n_run" -ne "${#SEL[@]}" ]; then
    echo "[내부 오류] 실행 수(${#SEL[@]}) ≠ 결과 수(${n_run})" >&2
fi

{
    printf '{"tool":"kisa-unix","version":"%s",' "$KISA_LIB_VERSION"
    printf '"host":"%s",' "$(json_escape "$HOST")"
    printf '"os":"%s",' "$(json_escape "$( . /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-unknown}")")"
    printf '"kernel":"%s",' "$(json_escape "$(uname -r)")"
    printf '"run_as_root":%s,' "$([ "$(id -u)" -eq 0 ] && echo true || echo false)"
    printf '"started_at":"%s","finished_at":"%s",' "$STARTED" "$(date '+%Y-%m-%dT%H:%M:%S%z')"
    printf '"summary":{"executed":%d,"guide_total":%d,"양호":%d,"취약":%d,"수동확인":%d,"해당없음":%d,"오류":%d},' \
        "$n_run" "$total_guide" "$(count 양호)" "$(count 취약)" "$(count 수동확인)" "$(count 해당없음)" "$(count 오류)"
    printf '"items":['; _kisa_join_lines "${TMPD}/items"; printf ']}\n'
} > "$RESULT"

if [ "$QUIET" -ne 1 ]; then
    {
        echo "---------------------------------------------------------------"
        printf '%-6s %-4s %-8s %s\n' "항목" "중요" "판정" "사유"
        echo "---------------------------------------------------------------"
        while IFS= read -r j; do
            f() { printf '%s' "$j" | grep -o "\"$1\":\"[^\"]*\"" | head -n 1 | cut -d'"' -f4; }
            r="$(f reason)"; [ "${#r}" -gt 70 ] && r="${r:0:70}…"   # 문자 단위로 자른다 (cut -c 는 바이트 단위라 한글이 깨진다)
            printf '%-6s %-4s %-8s %s\n' "$(f item_id)" "$(f severity)" "$(f result)" "$r"
        done < "${TMPD}/items"
        echo "---------------------------------------------------------------"
        echo "실행 ${n_run} / 가이드 ${total_guide}  |  양호 $(count 양호)  취약 $(count 취약)  수동확인 $(count 수동확인)  해당없음 $(count 해당없음)  오류 $(count 오류)"
    } >&2
fi
echo "$RESULT"
exit 0
