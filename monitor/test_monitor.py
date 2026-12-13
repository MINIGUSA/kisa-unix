#!/usr/bin/env python3
"""kisa_monitor.py 단위 테스트 (네트워크 불필요). tests/run_tests.sh 가 부른다

fixtures/ 는 2026-12-07 에 받은 실제 페이지에서 표·본문 부분만 잘라 둔 것이다.
"""
import contextlib, io, os, shutil, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import kisa_monitor as m

if os.name == "nt":
    sys.stdout.reconfigure(encoding="utf-8")
FX = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures")
fails = 0


def check(name, cond):
    global fails
    print(("  PASS  " if cond else "  FAIL  ") + name)
    fails += 0 if cond else 1


def read(name):
    with open(os.path.join(FX, name), encoding="utf-8") as f:
        return f.read()


def run(data, offline, *extra):
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
        rc = m.main(["run", "--data", data, "--offline", offline, *extra])
    return rc, buf.getvalue()


def rss(items):
    body = "".join(f"<item><title><![CDATA[ {t} ]]></title><link><![CDATA[ https://x/view.do?nttId={i} ]]></link>"
                   f"<pubDate><![CDATA[ 2026-12-08 ]]></pubDate></item>" for i, t in items)
    return f'<rss version="2.0"><channel>{body}</channel></rss>'


def listing(rows):
    return "<table>" + "".join(
        f'<tr><td class="num">{"공지" if pin else "1"}</td><td class="sbj"><a href="/kr/bbs/view.do?nttId={i}">{t}</a></td>'
        f'<td class="date">2026-12-08</td></tr>' for i, t, pin in rows) + "</table>"


def put(d, name, text):
    with open(os.path.join(d, name), "w", encoding="utf-8") as f:
        f.write(text)


# --- 파서 (실제 페이지 표본) -------------------------------------------------
r = m.parse_rss(read("rss.xml"))
check("RSS: 10건·nttId·제목·날짜", len(r) == 10 and r[0]["id"].isdigit() and r[0]["title"] and len(r[0]["date"]) == 10)
body, cves = m.parse_view(read("view-72340.html"))
check("상세: 본문과 CVE 추출(중복 제거)", "OpenSSL" in body and len(cves) >= 5 and len(cves) == len(set(cves)))
check("상세: 스크립트·공유 영역은 본문에서 제외", "sendSns" not in body and "function" not in body)
lst = m.parse_list(read("list-2.html"))
check("목록: 행 추출·상단 고정 구분", len(lst) >= 10 and any(x["pinned"] for x in lst) and any(not x["pinned"] for x in lst))
g = m.parse_guide(read("guide.html"))
check("가이드: 기술적 취약점 상세가이드 게시물 인식", any("기술적 취약점" in x["title"] and x["date"] for x in g))
for bad, name in [("<rss><channel></channel></rss>", "RSS 0건 → 수집 실패(빈 결과를 '새 공지 없음'으로 읽지 않음)"), ("<html>점검 중</html>", "RSS 형식 아님 → 수집 실패")]:
    try:
        m.parse_rss(bad)
        check(name, False)
    except m.FetchError:
        check(name, True)

# --- 분류 --------------------------------------------------------------------
rules = m.load_watchlist(os.path.join(os.path.dirname(FX), "watchlist.tsv"))
c = lambda t, b="", inv=None: m.classify(t, b, rules, inv or {})
check("분류: 제목 일치 → 대상 + 관련 항목", c("OpenSSH 제품 보안 업데이트 권고")[0] == "대상" and "U-01" in c("OpenSSH 제품 보안 업데이트 권고")[2])
check("분류: 본문만 일치 → 참고", c("A사 제품 보안 업데이트 권고", "영향받는 제품: sudo 1.9 이전")[0] == "참고")
check("분류: 불일치 → 무관", c("TeamViewer 제품 보안 업데이트 권고", "원격 제어")[0] == "무관")
check("분류: 한글 조사가 붙어도 단어 경계 인식", c("sudo의 권한 상승 취약점 주의")[0] == "대상")
check("분류: 부분 문자열은 일치 아님 (pseudo)", c("pseudo 제품 권고")[0] == "무관")
inv = {"web01": {"openssl-libs", "bash"}, "db01": {"bash"}}
check("분류: 설치 목록 대조 → 설치된 서버 표시", c("OpenSSL 제품 보안 업데이트 권고", "", inv)[3] == ["web01"])
check("분류: 설치된 서버 없음 → 참고로 낮춤", c("Samba 제품 보안 업데이트 권고", "", inv)[0] == "참고")
check("감시 목록: 항목 번호 형식", all(i[:2] == "U-" and i[2:].isdigit() and 1 <= int(i[2:]) <= 67 for r_ in rules for i in r_["items"]))

# --- 실행 흐름 ---------------------------------------------------------------
work = tempfile.mkdtemp(prefix="kisa-mon-")
try:
    data, d1 = os.path.join(work, "data"), os.path.join(work, "d1")
    os.makedirs(d1)
    for n in ("rss.xml", "guide.html", "view-72340.html"):
        shutil.copy(os.path.join(FX, n), d1)
    rc, out = run(data, d1)
    check("첫 실행: 기준선 기록, 알림 없음(종료 0)", rc == 0 and "첫 실행" in out)
    st = m.load_state(data)
    check("첫 실행: 공지 10건·가이드 기록", len(st["seen"]) == 10 and st["guide"] and all(v["baseline"] for v in st["seen"].values()))
    rc, out = run(data, d1)
    check("같은 내용 재실행: 새 공지 0건(종료 0)", rc == 0 and "새 공지 0건" in out)
    check("새 공지가 없으면 날짜별 보고서를 늘리지 않음", len(os.listdir(os.path.join(data, "reports"))) == 1)

    # 다음 날: 새 공지 2건 (대상 1 · 무관 1)
    d2 = os.path.join(work, "d2"); os.makedirs(d2)
    old = [(k, v["title"]) for k, v in st["seen"].items()][:8]
    put(d2, "rss.xml", rss([("90001", "OpenSSH 제품 보안 업데이트 권고"), ("90002", "TeamViewer 제품 보안 업데이트 권고")] + old))
    shutil.copy(os.path.join(FX, "guide.html"), d2)
    rc, out = run(data, d2, "--no-detail")
    check("새 '대상' 공지 → 종료 1", rc == 1 and "[대상] OpenSSH" in out and "새 공지 2건" in out)
    rep = open(os.path.join(data, "latest.md"), encoding="utf-8").read()
    check("보고서: 대상·관련 항목·조치 안내", "## 대상 (1건)" in rep and "U-01" in rep and "- 조치:" in rep)

    # 가이드 개정
    d3 = os.path.join(work, "d3"); os.makedirs(d3)
    shutil.copy(os.path.join(d2, "rss.xml"), d3)
    put(d3, "guide.html", read("guide.html").replace("2025-12-24", "2026-12-20"))
    rc, out = run(data, d3, "--no-detail")
    check("가이드 날짜 변경 → 종료 1 + 재대조 안내", rc == 1 and "[가이드]" in out and "guide/unix.tsv" in open(os.path.join(data, "latest.md"), encoding="utf-8").read())

    # RSS 10건이 전부 새 공지 → 목록을 거슬러 올라가 놓친 공지를 채운다
    d4 = os.path.join(work, "d4"); os.makedirs(d4)
    fresh = [(str(91000 + i), f"제품{i} 보안 업데이트 권고") for i in range(10)]
    put(d4, "rss.xml", rss(fresh))
    shutil.copy(os.path.join(FX, "guide.html"), d4)
    put(d4, "list-1.html", listing([("72207", "상단 고정", True)] + [(i, t, False) for i, t in fresh]))
    put(d4, "list-2.html", listing([("72207", "상단 고정", True), ("90950", "sudo 제품 보안 업데이트 권고", False), ("90001", "이미 본 공지", False)]))
    rc, out = run(data, d4, "--no-detail")
    check("목록 거슬러 올라가기: RSS 밖의 공지 회수", rc == 1 and "새 공지 12건" in out and "[대상] sudo" in out and "[경고]" not in out)
    shutil.copytree(d4, os.path.join(work, "d5"))
    d5 = os.path.join(work, "d5")
    put(d5, "rss.xml", rss([(str(92000 + i), f"제품{i} 권고") for i in range(10)]))
    put(d5, "list-1.html", listing([(str(92000 + i), f"제품{i} 권고", False) for i in range(10)]))
    os.remove(os.path.join(d5, "list-2.html")); put(d5, "list-2.html", listing([("93000", "더 오래된 새 글", False)]))
    rc, out = run(data, d5, "--no-detail", "--max-pages", "2")
    check("한도까지 이미 본 공지에 닿지 못함 → 경고", "빠진 공지가 있을 수 있으니" in out)

    # 수집 실패는 '새 공지 없음' 이 아니다
    d6 = os.path.join(work, "d6"); os.makedirs(d6)
    before = len(m.load_state(data)["seen"])
    rc, out = run(data, d6)
    check("RSS 수집 실패 → 종료 2, 상태 보존", rc == 2 and "수집 실패" in out and len(m.load_state(data)["seen"]) == before)
    put(d6, "rss.xml", rss(old))
    rc, out = run(data, d6)
    check("가이드 수집 실패 → 경고(확인 불가)로 남김", rc == 0 and "개정 여부 확인 불가" in out)
finally:
    shutil.rmtree(work, ignore_errors=True)

print(f"monitor: 실패 {fails}건")
sys.exit(1 if fails else 0)
