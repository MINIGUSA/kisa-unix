#!/usr/bin/env bash
# 계약 테스트 — 서버 없이 실행 가능 (root 불필요)
#
#   bash tests/run_tests.sh
#
# 검사 영역
#   A. 정적 규칙   금지 구문, 한글 파일명, CRLF, 문법, 가이드 TSV, 항목 폴더 구조
#   B. 라이브러리  불변식(의존 명령 부재→수동확인, 근거 없음→오류, 판정 누락·잘못된 값→오류), JSON 이스케이프
#   C. run_all     실행 수 = 결과 수 (죽는 스크립트, 쓰레기 출력, 시간 초과 포함)
#   D. 골든        항목별 fixtures/<항목>/expected.tsv 대로 판정이 나오는지
#   E. 조치 왕복   U-01: 취약 → fix --apply → 양호 → rollback → 취약 (임시 복사본에서)
#
# 종료코드: 모두 통과 0, 하나라도 실패 1

BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0; SKIP=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
ng()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; }
skip() { SKIP=$((SKIP+1)); printf '  SKIP  %s\n' "$1"; }

PY="$(command -v python3 2>/dev/null)"
json_ok() {   # stdin 이 JSON 1개면 0
    if [ -n "$PY" ]; then "$PY" -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null
    else local s; s="$(cat)"; case "$s" in "{"*"}") return 0 ;; *) return 1 ;; esac; fi
}
jget() {   # jget <key>  (stdin JSON 최상위 문자열 값)
    if [ -n "$PY" ]; then "$PY" -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1],""))' "$1" 2>/dev/null
    else grep -o "\"$1\":\"[^\"]*\"" | head -n 1 | cut -d'"' -f4; fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/kisa-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
cd "$BASE" || exit 1
[ -z "$PY" ] && echo "[주의] python3 가 없어 JSON 검사를 약식으로 합니다."

SHFILES="$(find . -name '*.sh' -not -path './results/*' | LC_ALL=C sort)"

# ---------------------------------------------------------------------------
echo "A. 정적 규칙"
# ---------------------------------------------------------------------------
bad=""
for f in $SHFILES; do
    [ "$f" = "./tests/run_tests.sh" ] && continue
    grep -nE '^[[:space:]]*set[[:space:]]+-[a-zA-Z]*e|pipe''fail' "$f" | grep -v '^[0-9]*:[[:space:]]*#' | sed "s|^|$f:|"
done > "$WORK/a1"
[ -s "$WORK/a1" ] && ng "set -e / pipefail 금지 (U-33 사고)" "$(head -3 "$WORK/a1")" || ok "set -e / pipefail 없음"

for f in $SHFILES; do
    # env-probe 는 jq 가 "있는지" 조사할 뿐 쓰지 않는다 → 예외
    case "$f" in ./tests/run_tests.sh|./lab/env-probe.sh) continue ;; esac
    grep -nE '(^|[|;&(`$[:space:]])j''q([[:space:]]|$)' "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | sed "s|^|$f:|"
done > "$WORK/a2"
[ -s "$WORK/a2" ] && ng "jq 의존 금지" "$(head -3 "$WORK/a2")" || ok "jq 의존 없음"

nonascii="$(find . -not -path './.git/*' -not -path './results/*' | LC_ALL=C grep -n '[^ -~]')"
[ -n "$nonascii" ] && ng "파일명은 ASCII 만 (zip 한글 파일명 사고)" "$nonascii" || ok "파일명 전부 ASCII"

crlf="$(for f in $SHFILES guide/*.tsv; do grep -l $'\r' "$f"; done)"
[ -n "$crlf" ] && ng "CRLF 줄바꿈 금지 (\\r: command not found)" "$crlf" || ok "셸·TSV 파일이 LF"

synerr=""; for f in $SHFILES; do bash -n "$f" 2>>"$WORK/syn" || synerr="$synerr $f"; done
[ -n "$synerr" ] && ng "bash -n 문법" "$synerr $(head -3 "$WORK/syn")" || ok "bash -n 문법 통과 ($(echo $SHFILES | wc -w)개)"

tsv="guide/unix.tsv"
rows="$(awk -F'\t' '$1 ~ /^U-[0-9][0-9]$/' "$tsv" | wc -l)"
uniq_ids="$(awk -F'\t' '$1 ~ /^U-[0-9][0-9]$/ {print $1}' "$tsv" | sort -u | wc -l)"
badsev="$(awk -F'\t' '$1 ~ /^U-[0-9][0-9]$/ && $4 !~ /^(상|중|하)$/ {print $1}' "$tsv")"
badcol="$(awk -F'\t' '$1 ~ /^U-[0-9][0-9]$/ && NF != 5 {print $1}' "$tsv")"
if [ "$rows" -eq 67 ] && [ "$uniq_ids" -eq 67 ] && [ -z "$badsev" ] && [ -z "$badcol" ]; then
    ok "guide/unix.tsv 67항목, ID 중복 없음, severity 상/중/하"
else
    ng "guide/unix.tsv 형식" "rows=$rows uniq=$uniq_ids badsev=[$badsev] badcol=[$badcol]"
fi

for d in items/U-[0-9][0-9]; do
    id="$(basename "$d")"; miss=""
    [ -f "$d/check.sh" ] || miss="$miss check.sh"
    [ -f "$d/meta.json" ] || miss="$miss meta.json"
    if [ ! -f "$d/manual_guide.md" ]; then
        [ -f "$d/fix.sh" ] || miss="$miss fix.sh|manual_guide.md"
        [ -f "$d/rollback.sh" ] || miss="$miss rollback.sh"
    fi
    grep -q "item_init \"${id}\"" "$d/check.sh" 2>/dev/null || miss="$miss item_init-ID불일치"
    # emit 직접 호출, 또는 emit 으로 끝나는 공용 본체(pi_check 등) 호출
    grep -qE '^[[:space:]]*(emit|pi_check|mp_check( .*)?)[[:space:]]*$' "$d/check.sh" 2>/dev/null || miss="$miss emit호출"
    [ -f "$d/meta.json" ] && ! json_ok < "$d/meta.json" && miss="$miss meta.json-JSON오류"
    [ -z "$miss" ] && ok "$id 폴더 구조" || ng "$id 폴더 구조" "누락/오류:$miss"
done

# ---------------------------------------------------------------------------
echo "B. 라이브러리 불변식"
# ---------------------------------------------------------------------------
mk_item() {   # mk_item <이름> <본문>
    mkdir -p "$WORK/lib-t"
    printf '. "%s/lib/common.sh"\nitem_init "T-01"\n%s\nemit\n' "$BASE" "$2" > "$WORK/lib-t/$1.sh"
}
lib_case() {  # lib_case <설명> <이름> <기대 result> <reason 에 포함될 문자열>
    local out res rsn
    out="$(bash "$WORK/lib-t/$2.sh" 2>/dev/null)"
    if ! printf '%s' "$out" | json_ok; then ng "$1" "JSON 아님: ${out:0:200}"; return; fi
    res="$(printf '%s' "$out" | jget result)"; rsn="$(printf '%s' "$out" | jget reason)"
    if [ "$res" = "$3" ] && case "$rsn" in *"$4"*) true ;; *) false ;; esac; then ok "$1"
    else ng "$1" "result=$res reason=$rsn"; fi
}
mk_item dep  'require_cmd no_such_cmd_kisa grep
x="$(run_cmd "echo hi")"; verdict "양호" "test"'
lib_case "의존 명령 부재 → 수동확인" dep "수동확인" "[의존 명령·파일 부재: no_such_cmd_kisa]"
mk_item noev 'verdict "양호" "근거 없이 양호"'
lib_case "evidence 없음 → 오류" noev "오류" "[근거 없음]"
mk_item nover 'x="$(run_cmd "true")"'
lib_case "verdict 누락 → 오류" nover "오류" "verdict 가 호출되지 않았습니다"
mk_item badres 'x="$(run_cmd "true")"; verdict "좋음" "x"'
lib_case "허용되지 않는 판정 값 → 오류" badres "오류" "허용되지 않는 판정 값"
mk_item note 'note_evidence "판단 근거"; verdict "해당없음" "대상 없음"'
lib_case "note_evidence 만으로도 근거 인정" note "해당없음" "대상 없음"
mk_item esc 'x="$(run_cmd "printf '"'"'a\"b\\\\c\n\td'"'"'")"; verdict "양호" "따옴표\"와 역슬래시\\ 그리고
줄바꿈"'
lib_case "JSON 이스케이프 (따옴표·역슬래시·개행·탭)" esc "양호" '따옴표"와 역슬래시\ 그리고'
mk_item fail 'x="$(run_cmd "exit 7")"; rc=$?; note_evidence "rc=$rc"; verdict "수동확인" "rc=$rc"'
lib_case "run_cmd 가 종료코드를 돌려주고 죽지 않음" fail "수동확인" "rc=7"

# 에이전트 계약 ⑤: 결과에 비밀번호·키 금지 — 엔진 안전망 (kisa_redact)
SECRET_RE='\$(1|2[abxy]?|5|6|7|y|gy|sha1|md5|argon2[a-z]*)\$[./A-Za-z0-9$=,+-]{8,}|-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----'
cat > "$WORK/redact.sh" <<'RS'
. "$1/lib/common.sh"
item_init "U-01"
v="$(run_cmd "printf 'root:\$6\$CanarySalt\$CanaryHashAbcdefghijklmnopqrstuvwxyz0123456789./:19000:0:99999:7:::\nbin:*:19000::::::\n'")"
printf '%s' "$v" > "$2/raw"
run_cmd "printf '%s\n' 'before' '-----BEGIN OPENSSH PRIVATE KEY-----' 'CanaryKeyBodyb3BlbnNzaC1rZXktdjE' '-----END OPENSSH PRIVATE KEY-----' 'after'" >/dev/null
run_cmd "printf 'user:\$y\$j9T\$CanaryYescryptSalt\$CanaryYescryptHash0123456789\n' >&2" >/dev/null
note_evidence 'shadow 2번째 필드 $2b$12$CanaryBcryptHashValue0123456789abcdefghijklmnopq 확인'
run_cmd "awk '{print \$1\$2}' /dev/null; echo 'MD5(\$1\$) 형식 아님, 비용 \$5 정상 문장'" >/dev/null
verdict "취약" 'root 해시 $6$CanarySalt$CanaryHashAbcdefghijklmnopqrstuvwxyz 가 약함'
emit
RS
rout="$(bash "$WORK/redact.sh" "$BASE" "$WORK" 2>/dev/null)"
if printf '%s' "$rout" | json_ok && ! printf '%s' "$rout" | grep -q 'Canary' && ! printf '%s' "$rout" | grep -Eq "$SECRET_RE"; then
    ok "가림: 해시(cmd·stdout·stderr·note·reason)·개인 키가 결과 JSON 에 남지 않음"
else ng "가림: 해시·개인 키가 결과 JSON 에 남지 않음" "$(printf '%s' "$rout" | grep -o '.\{30\}Canary.\{20\}' | head -2)"; fi
n_mask="$(printf '%s' "$rout" | grep -o '\[가림:[^]]*\]' | wc -l)"
[ "$n_mask" -eq 8 ] && printf '%s' "$rout" | grep -q 'before' && printf '%s' "$rout" | grep -q 'after' && printf '%s' "$rout" | grep -q 'bin:\*:19000' \
    && ok "가림: 민감값만 가리고 주변 근거는 유지 (명령·출력·오류·note·reason 8곳)" || ng "가림: 민감값만 가리고 주변 근거는 유지" "가림 ${n_mask}곳"
grep -q 'CanaryHashAbc' "$WORK/raw" && ok "가림: run_cmd 가 돌려주는 출력은 원문 그대로 (판정에 영향 없음)" || ng "가림: run_cmd 반환값 원문 유지" "$(head -c 80 "$WORK/raw")"
printf '%s' "$rout" | grep -q 'MD5(\$1\$) 형식 아님, 비용 \$5 정상 문장' && printf '%s' "$rout" | grep -q 'print \$1\$2' \
    && ok "가림: 해시가 아닌 \$ 문자열은 건드리지 않음" || ng "가림: 해시가 아닌 \$ 문자열은 건드리지 않음" "$(printf '%s' "$rout" | tail -c 300)"

# ---------------------------------------------------------------------------
echo "C. run_all 불변식 (실행 수 = 결과 수)"
# ---------------------------------------------------------------------------
R="$WORK/ra"; mkdir -p "$R/items"
cp -r "$BASE/lib" "$BASE/guide" "$BASE/run_all.sh" "$R/"
mkdir -p "$R/items/U-01" "$R/items/U-02" "$R/items/U-03" "$R/items/U-04"
printf '. "$(dirname "$0")/../../lib/common.sh"\nitem_init U-01\nx="$(run_cmd true)"\nverdict 양호 ok\nemit\n' > "$R/items/U-01/check.sh"
printf 'echo "not json"; echo "{broken"\n' > "$R/items/U-02/check.sh"
printf 'exit 1\n' > "$R/items/U-03/check.sh"
printf 'sleep 5\n' > "$R/items/U-04/check.sh"
out="$(KISA_ITEM_TIMEOUT=1 bash "$R/run_all.sh" --quiet --out "$R/res" 2>"$WORK/ra.err")"
if [ -f "$out" ] && json_ok < "$out"; then
    if [ -n "$PY" ]; then
        verdicts="$("$PY" -c 'import json,sys; d=json.load(open(sys.argv[1])); print(" ".join(i["item_id"]+"="+i["result"] for i in d["items"]), d["summary"]["executed"])' "$out")"
        exp="U-01=양호 U-02=오류 U-03=오류 U-04=오류 4"
        if command -v timeout >/dev/null 2>&1; then
            [ "$verdicts" = "$exp" ] && ok "죽거나 쓰레기를 내거나 멈춘 항목도 '오류' 로 채움" || ng "run_all 결과 채우기" "$verdicts (기대: $exp)"
        else
            skip "timeout 명령이 없어 시간 초과 검사 생략 ($verdicts)"
        fi
    else
        [ "$(grep -o '"item_id"' "$out" | wc -l)" -eq 4 ] && ok "실행 수 = 결과 수 (약식)" || ng "실행 수 = 결과 수"
    fi
else
    ng "run_all 통합 JSON" "$(cat "$WORK/ra.err" | head -3)"
fi

# ---------------------------------------------------------------------------
echo "D. 골든 테스트 (fixtures)"
# ---------------------------------------------------------------------------
# tests/fixtures/<항목>/expected.tsv   fixture<TAB>기대판정<TAB>y(왕복 대상)
# tests/fixtures/<항목>/fixture-env.sh  fixture_env <디렉터리>  → 그 fixture 를 가리키는 환경변수 export
for exp in tests/fixtures/U-*/expected.tsv; do
    id="$(basename "$(dirname "$exp")")"
    envf="$BASE/tests/fixtures/$id/fixture-env.sh"
    [ -f "$envf" ] || { ng "$id fixture-env.sh 없음"; continue; }
    while IFS=$'\t' read -r fx want _; do
        case "$fx" in ''|'#'*) continue ;; esac
        out="$( . "$envf"; fixture_env "$BASE/tests/fixtures/$id/$fx"; bash "items/$id/check.sh" 2>/dev/null )"
        got="$(printf '%s' "$out" | jget result)"
        if printf '%s' "$out" | json_ok && [ "$got" = "$want" ]; then ok "$id/$fx → $want"
        else ng "$id/$fx" "기대 $want, 실제 '$got' — $(printf '%s' "$out" | jget reason)"; fi
        printf '%s' "$out" | grep -Eq "$SECRET_RE" && echo "$id/$fx" >> "$WORK/leaks"
    done < "$exp"
done
[ ! -s "$WORK/leaks" ] && ok "민감값: 모든 골든 결과에 비밀번호 해시·개인 키 패턴 없음" || ng "민감값: 골든 결과에 해시·개인 키 패턴" "$(tr '\n' ' ' < "$WORK/leaks")"
# SNMP 커뮤니티 문자열(사실상 비밀번호)은 형식이 없어 엔진이 못 잡는다 → 항목 스크립트가 값을 남기지 않는지 표식 값으로 확인
if [ -d items/U-59 ]; then   # 공개 발췌본에는 SNMP 항목이 없다
cz="$WORK/snmpcanary"; mkdir -p "$cz/snmp"
printf '%s\n' 'rocommunity KisaCanaryRo9x7Q' 'rwcommunity KisaCanaryRw5k3M 10.0.0.0/8' 'com2sec notConfigUser default KisaCanarySec2z8W' 'rocommunity6 KisaCanarySix4h1P' > "$cz/snmp/snmpd.conf"
: > "$WORK/snmpleak"
for id in U-58 U-59 U-60 U-61; do
    out="$( . "$BASE/tests/fixtures/U-59/fixture-env.sh"; fixture_env "$cz"; bash "items/$id/check.sh" 2>/dev/null )"
    printf '%s' "$out" | json_ok || echo "$id(JSON 아님)" >> "$WORK/snmpleak"
    printf '%s' "$out" | grep -q 'KisaCanary' && echo "$id" >> "$WORK/snmpleak"
done
[ ! -s "$WORK/snmpleak" ] && ok "민감값: SNMP 커뮤니티 문자열이 U-58~U-61 결과에 남지 않음" || ng "민감값: SNMP 커뮤니티 문자열이 결과에 남음" "$(tr '\n' ' ' < "$WORK/snmpleak")"
else skip "SNMP 항목(U-58~U-61) 없음 — 공개 발췌본"; fi
# U-01 전용 추가 케이스
out="$(KISA_TEST_MODE=1 KISA_TEST_SERVICES="" KISA_SSHD_CONFIG="$BASE/tests/fixtures/U-01/vuln-main/sshd_config" bash items/U-01/check.sh 2>/dev/null)"
[ "$(printf '%s' "$out" | jget result)" = "양호" ] && ok "U-01 SSH 미동작 → 양호" || ng "U-01 SSH 미동작" "$(printf '%s' "$out" | jget reason)"
printf 'console\npts/0\n' > "$WORK/securetty"
out="$(KISA_TEST_MODE=1 KISA_TEST_SERVICES="ssh telnet" KISA_SECURETTY="$WORK/securetty" KISA_SSHD_CONFIG="$BASE/tests/fixtures/U-01/safe-main/sshd_config" bash items/U-01/check.sh 2>/dev/null)"
[ "$(printf '%s' "$out" | jget result)" = "취약" ] && ok "U-01 Telnet + securetty pts → 취약" || ng "U-01 Telnet pts" "$(printf '%s' "$out" | jget reason)"

# ---------------------------------------------------------------------------
echo "E. 조치 왕복 (임시 복사본에서: 취약 → fix → 양호 → rollback → 취약, 원본과 바이트 동일)"
# ---------------------------------------------------------------------------
fx_sum() { find "$1" -type f ! -name '*.kisa-bak-*' | LC_ALL=C sort | xargs cat 2>/dev/null | cksum; }
for exp in tests/fixtures/U-*/expected.tsv; do
    id="$(basename "$(dirname "$exp")")"
    [ -f "items/$id/fix.sh" ] || continue
    envf="$BASE/tests/fixtures/$id/fixture-env.sh"
    while IFS=$'\t' read -r fx want rt; do
        case "$fx" in ''|'#'*) continue ;; esac
        [ "$rt" = "y" ] || continue
        d="$WORK/rt-$id-$fx"; cp -r "$BASE/tests/fixtures/$id" "$d"
        [ -d "$BASE/tests/fixtures/pam-moddir" ] && cp -r "$BASE/tests/fixtures/pam-moddir" "$WORK/pam-moddir" 2>/dev/null
        res="$(
            . "$envf"; fixture_env "$d/$fx"; export KISA_STATE_DIR="$WORK/state-$id-$fx"
            h0="$(fx_sum "$d/$fx")"
            r1="$(bash "items/$id/check.sh" | jget result)"
            bash "items/$id/fix.sh" --dry-run --force > "$WORK/dry" 2>&1 || bash "items/$id/fix.sh" --dry-run > "$WORK/dry" 2>&1
            [ "$(fx_sum "$d/$fx")" = "$h0" ] || { echo "DRYRUN_CHANGED"; exit; }
            bash "items/$id/fix.sh" --apply --force > "$WORK/fix" 2>&1; rc=$?
            [ "$rc" -eq 3 ] && { bash "items/$id/fix.sh" --apply > "$WORK/fix" 2>&1; rc=$?; }
            r2="$(bash "items/$id/check.sh" | jget result)"
            bash "items/$id/rollback.sh" > "$WORK/rb" 2>&1
            r3="$(bash "items/$id/check.sh" | jget result)"
            echo "$r1/$rc/$r2/$r3/$([ "$(fx_sum "$d/$fx")" = "$h0" ] && echo same || echo diff)"
        )"
        if [ "$res" = "취약/0/양호/취약/same" ]; then ok "$id/$fx 왕복"
        else ng "$id/$fx 왕복" "$res :: $(tail -3 "$WORK/fix" | tr '\n' ' ')"; fi
    done < "$exp"
done

echo "F. 일괄 조치 (remediate.sh) 계약"
if [ -f remediate.sh ]; then
( bash remediate.sh >/dev/null 2>&1; [ $? -eq 3 ] ) && ok "인자 없으면 사용법(3)" || ng "인자 없으면 사용법(3)" "rc 불일치"
( KISA_STATE_DIR="$WORK/rs-empty" bash remediate.sh --list >/dev/null 2>&1 ) && ok "--list 빈 상태" || ng "--list 빈 상태" "실패"
( KISA_STATE_DIR="$WORK/rs-empty" KISA_TEST_MODE=1 bash remediate.sh --rollback >/dev/null 2>&1; [ $? -eq 2 ] ) && ok "세션 없음 → 되돌리기 거부(2)" || ng "세션 없음 → 되돌리기 거부(2)" "rc 불일치"
else skip "remediate.sh 없음 — 공개 발췌본"; fi
. lib/common.sh
printf '{"items":[{"item_id":"U-01","result":"취약","reason":"x \\"result\\":\\"양호\\"","fixable":true,"requires_restart":true},{"item_id":"U-02","result":"양호","reason":"y","fixable":false,"requires_restart":false}]}' > "$WORK/rt.json"
[ "$(results_table "$WORK/rt.json" | tr '\n' '|')" = "U-01 취약 true true|U-02 양호 false false|" ] && ok "results_table 파싱" || ng "results_table 파싱" "$(results_table "$WORK/rt.json" | tr '\n' '|')"

echo "G. 보고서 (report/kisa_report.py) · 한 흐름 (kisa.sh)"
if [ -f kisa.sh ] && [ -d report ]; then
( bash kisa.sh >/dev/null 2>&1; [ $? -eq 2 ] ) && ok "kisa.sh 인자 없으면 사용법(2)" || ng "kisa.sh 인자 없으면 사용법(2)" "rc 불일치"
( KISA_TEST_MODE=1 bash kisa.sh fix --exclude U-01 </dev/null >/dev/null 2>&1; [ $? -eq 2 ] ) && ok "kisa.sh fix: 확인 입력 없으면 거부(2)" || ng "kisa.sh fix: 확인 입력 없으면 거부(2)" "rc 불일치"
if command -v python3 >/dev/null 2>&1; then   # openpyxl 이 없어도 report/_vendor 동봉본으로 동작해야 한다
    rj="$(bash run_all.sh U-01 U-16 U-67 --quiet --out "$WORK/rep" 2>/dev/null | tail -n 1)"
    rx="$(python3 -B -S report/kisa_report.py "$rj" --prev "$rj" --out "$WORK/rep/r.xlsx" 2>&1)"   # -S: site-packages 무시 → 동봉본 경로 검증
    if [ -f "$WORK/rep/r.xlsx" ] && python3 -B -S - "$WORK/rep/r.xlsx" <<'PY'
import sys
sys.path.insert(0, "report/_vendor")
from openpyxl import load_workbook
wb = load_workbook(sys.argv[1])
need = ["점검개요", "결과요약", "상세결과", "조치계획"]
assert wb.sheetnames[:4] == need, wb.sheetnames
d = wb["상세결과"]
assert d.max_row == 4, d.max_row                 # 헤더 + 3항목
assert str(d["K2"].value).startswith("=IF("), d["K2"].value
PY
    then ok "보고서 생성·시트 구성"; else ng "보고서 생성·시트 구성" "$rx"; fi
else SKIP=$((SKIP+1)); echo "  SKIP  openpyxl 없음"; fi

# 에이전트 계약 ③: --only 는 항목 하나만
for bad in "fix --only" "fix --only U-01 U-02" "fix --only U-01 --exclude U-02" "fix --only U-01 --only U-02" "plan --only U-1" "plan --only U-01 U-03"; do
    ( KISA_TEST_MODE=1 KISA_OUT_DIR="$WORK/only" bash kisa.sh $bad </dev/null >/dev/null 2>&1; [ $? -eq 2 ] ) && ok "kisa.sh ${bad} → 사용법 오류(2)" || ng "kisa.sh ${bad} → 사용법 오류(2)" "rc 불일치"
done
( KISA_TEST_MODE=1 KISA_OUT_DIR="$WORK/only" bash kisa.sh fix --only U-01 </dev/null >/dev/null 2>&1; [ $? -eq 2 ] ) && ok "kisa.sh fix --only U-01: 승인(--yes) 없으면 거부(2)" || ng "kisa.sh fix --only U-01: 승인 없으면 거부(2)" "rc 불일치"

# 에이전트 계약 ①: scan --json 은 표준출력에 JSON 문서 1개만, 항목마다 id·title·result·evidence
jo="$WORK/scanjson"; mkdir -p "$jo"
( . tests/fixtures/U-01/fixture-env.sh 2>/dev/null; KISA_TEST_MODE=1 KISA_OUT_DIR="$jo" KISA_SSHD_CONFIG="tests/fixtures/U-01/vuln-main/sshd_config" KISA_TEST_SERVICES="ssh"     bash kisa.sh scan --json U-01 U-04 > "$jo/stdout" 2> "$jo/stderr" ); jrc=$?
# 에이전트 계약 ④: 종료코드 0 정상 / 1 취약 있음 / 2 오류
[ "$jrc" -eq 1 ] && ok "종료코드: scan 취약 있음 → 1" || ng "종료코드: scan 취약 있음 → 1" "rc=$jrc"
( KISA_TEST_MODE=1 KISA_OUT_DIR="$WORK/rc0" KISA_SSHD_CONFIG="tests/fixtures/U-01/safe-main/sshd_config" KISA_TEST_SERVICES="ssh" bash kisa.sh scan U-01 >/dev/null 2>&1; [ $? -eq 0 ] ) \
    && ok "종료코드: scan 취약 없음 → 0" || ng "종료코드: scan 취약 없음 → 0" "rc 불일치"
mkdir -p "$WORK/rcx/items/U-01" && cp -r lib guide run_all.sh kisa.sh remediate.sh "$WORK/rcx/" && printf '#!/usr/bin/env bash\nexit 7\n' > "$WORK/rcx/items/U-01/check.sh"
( KISA_TEST_MODE=1 bash "$WORK/rcx/kisa.sh" scan U-01 >/dev/null 2>&1; [ $? -eq 2 ] ) \
    && ok "종료코드: 취약은 없고 '오류' 판정만 있음 → 2" || ng "종료코드: 취약은 없고 '오류' 판정만 있음 → 2" "rc 불일치"
( KISA_TEST_MODE=1 KISA_OUT_DIR="$WORK/rc2" bash kisa.sh scan --bogus >/dev/null 2>&1; [ $? -eq 2 ] ) && ok "종료코드: scan 잘못된 인자 → 2" || ng "종료코드: scan 잘못된 인자 → 2" "rc 불일치"
( KISA_TEST_MODE=1 KISA_OUT_DIR="$WORK/rc2" bash kisa.sh report /nonexistent.json >/dev/null 2>&1; [ $? -eq 2 ] ) && ok "종료코드: report 파일 없음 → 2" || ng "종료코드: report 파일 없음 → 2" "rc 불일치"
( KISA_TEST_MODE=1 KISA_STATE_DIR="$WORK/rs-empty" KISA_OUT_DIR="$WORK/rc2" bash kisa.sh rollback >/dev/null 2>&1; [ $? -eq 2 ] ) && ok "종료코드: 되돌릴 세션 없음 → 2" || ng "종료코드: 되돌릴 세션 없음 → 2" "rc 불일치"
if [ -n "$PY" ]; then
    jx="$("$PY" - "$jo/stdout" <<'PY' 2>&1
import json, sys
raw = open(sys.argv[1], encoding="utf-8").read()
assert raw.count("\n") == 1 and raw.endswith("\n"),"표준출력이 한 줄(JSON 1개)이 아님"
d = json.loads(raw)
assert [i["id"] for i in d["items"]] == ["U-01", "U-04"], d["items"]
for i in d["items"]:
    assert "item_id" not in i, "item_id 가 남아 있음"
    for k in ("id", "title", "result", "evidence"):
        assert k in i, k
    assert i["result"] in ("양호", "취약", "수동확인", "해당없음", "오류"), i["result"]
    assert isinstance(i["evidence"], list) and i["evidence"], "evidence 비어 있음"
assert d["summary"]["executed"] == 2
print("ok")
PY
)"
    [ "$jx" = ok ] && ok "scan --json: 표준출력 JSON 1개, 항목 키 id·title·result·evidence" || ng "scan --json 표준출력 계약" "rc=$jrc $jx $(head -c 200 "$jo/stdout")"
    grep -q '판정:' "$jo/stderr" && ! grep -q '판정:' "$jo/stdout" && ok "scan --json: 안내·요약은 표준오류로만" || ng "scan --json: 안내·요약은 표준오류로만" "$(head -3 "$jo/stderr")"
    f="$(ls "$jo"/*.json 2>/dev/null | head -n 1)"
    [ -n "$f" ] && grep -q '"item_id":"U-01"' "$f" && ! ls "$jo"/*.xlsx >/dev/null 2>&1 && ok "scan --json: 결과 파일은 기존 형식(item_id) 유지, Excel 생략" || ng "scan --json: 결과 파일 형식" "$f"
else SKIP=$((SKIP+1)); echo "  SKIP  python3 없음 (scan --json)"; fi

else skip "kisa.sh·report 없음 — 공개 발췌본"; fi
echo "H. 운영자 PC 도구 (ops/kisa_ops.py)"
if [ -f ops/test_ops.py ]; then
if command -v python3 >/dev/null 2>&1; then
    out="$(python3 -B ops/test_ops.py 2>&1)"; rc=$?
    printf '%s\n' "$out" | grep -E '^  (PASS|FAIL)' | while read -r st name; do :; done
    n_ok="$(printf '%s\n' "$out" | grep -c '^  PASS')"; n_ng="$(printf '%s\n' "$out" | grep -c '^  FAIL')"
    [ "$rc" -eq 0 ] && ok "ops 단위 테스트 ${n_ok}건" || ng "ops 단위 테스트 (실패 ${n_ng}건)" "$(printf '%s\n' "$out" | grep '^  FAIL' | head -5 | tr '\n' ' ')"
else SKIP=$((SKIP+1)); echo "  SKIP  python3 없음"; fi

else skip "ops 없음 — 공개 발췌본"; fi
echo "I. KISA 모니터링 (monitor/kisa_monitor.py)"
if command -v python3 >/dev/null 2>&1; then
    out="$(python3 -B monitor/test_monitor.py 2>&1)"; rc=$?
    n_ok="$(printf '%s
' "$out" | grep -c '^  PASS')"; n_ng="$(printf '%s
' "$out" | grep -c '^  FAIL')"
    [ "$rc" -eq 0 ] && ok "monitor 단위 테스트 ${n_ok}건" || ng "monitor 단위 테스트 (실패 ${n_ng}건)" "$(printf '%s
' "$out" | grep -v '^  PASS' | head -5 | tr '
' ' ')"
else SKIP=$((SKIP+1)); echo "  SKIP  python3 없음"; fi

echo
echo "결과: PASS ${PASS} / FAIL ${FAIL} / SKIP ${SKIP}"
[ "$FAIL" -eq 0 ]
