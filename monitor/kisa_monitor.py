#!/usr/bin/env python3
"""kisa monitor — KISA 보안공지·가이드 개정 일일 모니터링 (표준 라이브러리만 사용)

무엇을 보는가
  1. 보호나라(KrCERT/CC) 보안공지   새 공지 → 상세 본문에서 CVE 추출 → 감시 목록(watchlist.tsv)과 대조
  2. KISA 「기술적 취약점 분석·평가 방법 상세가이드」 게시물   새 글·날짜 변경 → 항목표(guide/unix.tsv) 재대조 필요

분류
  대상   공지 제목이 감시 목록과 일치하고, (설치 목록이 있으면) 해당 패키지가 설치된 서버가 있다
  참고   본문에서만 일치하거나, 감시 대상이지만 설치된 서버가 없다
  무관   감시 목록과 일치하지 않는다

명령
  kisa monitor [run]      새 공지 확인 → data/reports/<날짜>.md, data/latest.md
  kisa monitor status     마지막 실행과 최근 '대상' 공지

옵션
  --data 경로      상태·보고서 폴더 (기본: monitor/data)
  --offline 경로   네트워크 대신 저장된 페이지 사용 (rss.xml, list-<n>.html, view-<nttId>.html, guide.html) — 테스트용
  --no-detail      상세 본문을 받지 않는다 (제목으로만 분류)
  --max-pages N    RSS 가 전부 새 공지일 때 목록 페이지를 거슬러 올라갈 한도 (기본 5)

종료코드 (kisa 공통 규칙: 0 정상 / 1 확인할 것 있음 / 2 오류)
  0   새 '대상' 공지·가이드 변경 없음
  1   새 '대상' 공지 또는 가이드 변경 있음 (스케줄러·CI 가 알림을 띄우는 신호)
  2   수집 실패 (응답 없음·형식 변경). "새 공지 없음" 으로 읽지 않는다

원칙: 수집 결과가 비었으면 '이상 없음' 이 아니라 '확인 불가' 다. (진단 엔진의 '빈 출력 ≠ 양호' 와 같은 규칙)
"""
import argparse, datetime, glob, html, json, os, re, sys, time, urllib.request
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
UA = "kisa-ciip-monitor/0.1 (python-urllib)"
RSS_URL = "https://www.boho.or.kr/kr/rss.do?bbsId=B0000133"
LIST_URL = "https://www.boho.or.kr/kr/bbs/list.do?menuNo=205020&bbsId=B0000133&pageIndex={page}"
VIEW_URL = "https://www.boho.or.kr/kr/bbs/view.do?bbsId=B0000133&menuNo=205020&nttId={ntt}"
GUIDE_URL = "https://www.kisa.or.kr/2060204"
GUIDE_RE = re.compile(r"취약점\s*분석\s*[·ㆍ・.]?\s*평가")
CVE_RE = re.compile(r"CVE-\d{4}-\d{4,}")
EXIT_OK, EXIT_ALERT, EXIT_FETCH = 0, 1, 2
LEVELS = ("대상", "참고", "무관")


class FetchError(Exception):
    pass


# ---------------------------------------------------------------------------
# 수집
# ---------------------------------------------------------------------------
class Source:
    """네트워크 또는 --offline 폴더에서 페이지를 가져온다"""

    def __init__(self, offline="", delay=1.0):
        self.offline, self.delay, self._last = offline, delay, 0.0

    def get(self, url, name):
        if self.offline:
            p = os.path.join(self.offline, name)
            if not os.path.isfile(p):
                raise FetchError(f"{name} 없음 (offline)")
            with open(p, "rb") as f:
                return f.read().decode("utf-8", "replace")
        wait = self.delay - (time.time() - self._last)
        if wait > 0:
            time.sleep(wait)          # 공공 사이트에 부담을 주지 않는다
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=30) as r:
                raw = r.read()
        except Exception as e:
            raise FetchError(f"{url} — {e}")
        finally:
            self._last = time.time()
        return raw.decode("utf-8", "replace")


def clean(s):
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", s or ""))).strip()


def parse_rss(text):
    try:
        root = ET.fromstring(text.strip())
    except ET.ParseError as e:
        raise FetchError(f"RSS 형식 오류: {e}")
    out = []
    for it in root.iter("item"):
        link = (it.findtext("link") or "") + " " + (it.findtext("guid") or "")
        m = re.search(r"nttId=(\d+)", link)
        if not m:
            continue
        out.append({"id": m.group(1), "title": clean(it.findtext("title")), "date": clean(it.findtext("pubDate"))[:10]})
    if not out:
        raise FetchError("RSS 에 공지가 0건 — 형식이 바뀌었을 수 있음")
    return out


def parse_list(text):
    out = []
    for row in re.findall(r"<tr\b.*?</tr>", text, re.S):
        m = re.search(r'<a href="[^"]*nttId=(\d+)[^"]*">(.*?)</a>', row, re.S)
        d = re.search(r'class="date"[^>]*>\s*(\d{4}-\d{2}-\d{2})', row)
        if m:
            out.append({"id": m.group(1), "title": clean(m.group(2)), "date": d.group(1) if d else "",
                        "pinned": bool(re.search(r'class="num"[^>]*>\s*공지', row))})   # 상단 고정 글은 오래된 글이다
    return out


def parse_view(text):
    """상세 페이지 → (본문 텍스트, CVE 목록). 본문 영역을 못 찾으면 빈 본문"""
    i = text.find('class="content_html"')
    if i < 0:
        return "", []
    ends = [x for x in (text.find(m, i) for m in ("<script", 'class="share"', 'class="b_file"', "</article>")) if x > 0]
    body = clean(text[i + 20:min(ends) if ends else i + 60000])
    seen, cves = set(), []
    for c in CVE_RE.findall(body):
        if c not in seen:
            seen.add(c)
            cves.append(c)
    return body, cves


def parse_guide(text):
    out = []
    for row in re.findall(r"<tr\b.*?</tr>", text, re.S):
        m = re.search(r'<a href="[^"]*postSeq=(\d+)[^"]*">(.*?)</a>', row, re.S)
        if not m or not GUIDE_RE.search(clean(m.group(2))):
            continue
        d = re.search(r'class="date"[^>]*>\s*(\d{4}-\d{2}-\d{2})', row)
        out.append({"id": m.group(1), "title": clean(m.group(2)), "date": d.group(1) if d else ""})
    return out


# ---------------------------------------------------------------------------
# 감시 목록 · 설치 패키지
# ---------------------------------------------------------------------------
def load_watchlist(path):
    """TSV: keyword_regex <TAB> packages(,) <TAB> items(,) <TAB> action"""
    rules = []
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.rstrip("\n")
            if not line.strip() or line.startswith("#") or line.startswith("keyword\t"):
                continue
            c = (line.split("\t") + ["", "", ""])[:4]
            try:
                rx = re.compile(c[0], re.I | re.A)      # re.A: 단어 경계가 한글 조사 앞에서도 동작한다 (sudo의, SNMP를)
            except re.error as e:
                raise SystemExit(f"watchlist {n}행 정규식 오류: {e}")
            rules.append({"name": c[0].replace(r"\b", "").replace(r"\s*", " "), "rx": rx, "packages": [x.strip() for x in c[1].split(",") if x.strip()],
                          "items": [x.strip() for x in c[2].split(",") if x.strip()], "action": c[3].strip()})
    if not rules:
        raise SystemExit(f"감시 목록이 비어 있습니다: {path}")
    return rules


def load_inventory(data_dir):
    """data/inventory/<서버>.pkgs (rpm -qa --qf '%{NAME}\\n' 출력) → {서버: {패키지}}. 없으면 {}"""
    inv = {}
    for p in sorted(glob.glob(os.path.join(data_dir, "inventory", "*.pkgs"))):
        with open(p, encoding="utf-8", errors="replace") as f:
            inv[os.path.splitext(os.path.basename(p))[0]] = {x.strip() for x in f if x.strip()}
    return inv


def classify(title, body, rules, inventory):
    """→ (level, [일치 규칙 이름], [관련 항목], [설치 서버], [조치 안내])"""
    hit_t = [r for r in rules if r["rx"].search(title)]
    hit_b = [r for r in rules if r not in hit_t and body and r["rx"].search(body)]
    if not hit_t and not hit_b:
        return "무관", [], [], [], []
    hits = hit_t or hit_b
    servers = sorted({s for s, pk in inventory.items() for r in hits if any(p in pk for p in r["packages"])})
    level = "대상" if hit_t else "참고"
    if level == "대상" and inventory and not servers and all(r["packages"] for r in hit_t):
        level = "참고"                      # 감시 대상이지만 설치된 서버가 없다
    items = sorted({i for r in hits for i in r["items"]})
    return level, [r["name"] for r in hits], items, servers, [r["action"] for r in hits if r["action"]]


# ---------------------------------------------------------------------------
# 상태 · 보고서
# ---------------------------------------------------------------------------
def load_state(data_dir):
    p = os.path.join(data_dir, "state.json")
    if os.path.isfile(p):
        with open(p, encoding="utf-8") as f:
            return json.load(f)
    return {"seen": {}, "guide": {}, "last_run": "", "last_ok": ""}


def save_state(data_dir, st):
    os.makedirs(data_dir, exist_ok=True)
    tmp = os.path.join(data_dir, "state.json.tmp")
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        json.dump(st, f, ensure_ascii=False, indent=1, sort_keys=True)
    os.replace(tmp, os.path.join(data_dir, "state.json"))


def render(now, new, guide_changes, warnings, first_run, has_inventory):
    L = [f"# KISA 모니터링 — {now[:10]}", "",
         f"- 실행 시각: {now}",
         f"- 새 공지: {len(new)}건 (대상 {sum(n['level'] == '대상' for n in new)} · 참고 {sum(n['level'] == '참고' for n in new)} · 무관 {sum(n['level'] == '무관' for n in new)})",
         f"- 가이드 변경: {len(guide_changes)}건",
         f"- 설치 패키지 대조: {'사용' if has_inventory else '미사용 (data/inventory/*.pkgs 없음 → 제목 기준으로만 분류)'}"]
    if first_run:
        L.append("- 첫 실행: 현재 게시된 공지를 기준선으로 기록했습니다. 아래 목록은 검토용이며 알림 대상이 아닙니다.")
    for w in warnings:
        L.append(f"- **경고**: {w}")
    if guide_changes:
        L += ["", "## 가이드 변경 — 항목표 재대조 필요", ""]
        for g in guide_changes:
            L.append(f"- [{g['kind']}] {g['title']} ({g['date']}) — {GUIDE_URL}/form?postSeq={g['id']}")
        L.append("- 할 일: 새 PDF 의 U-01~U-67 항목명·중요도·판단 기준을 `guide/unix.tsv` 와 대조하고, 달라진 항목의 check·fix 를 검토한다")
    for lv in ("대상", "참고"):
        rows = [n for n in new if n["level"] == lv]
        if not rows:
            continue
        L += ["", f"## {lv} ({len(rows)}건)", ""]
        for n in rows:
            L.append(f"### {n['title']} ({n['date']})")
            L.append(f"- 링크: {VIEW_URL.format(ntt=n['id'])}")
            L.append(f"- 일치: {', '.join(n['matched'])}")
            if n["cves"]:
                L.append(f"- CVE {len(n['cves'])}건: {', '.join(n['cves'][:12])}{' …' if len(n['cves']) > 12 else ''}")
            if n["items"]:
                L.append(f"- 관련 진단 항목: {', '.join(n['items'])}")
            if n["servers"]:
                L.append(f"- 설치된 서버: {', '.join(n['servers'])}")
            for a in n["actions"]:
                L.append(f"- 조치: {a}")
            L.append("")
    rest = [n for n in new if n["level"] == "무관"]
    if rest:
        L += ["", f"## 무관 ({len(rest)}건)", ""] + [f"- {n['title']} ({n['date']})" for n in rest]
    return "\n".join(L).rstrip() + "\n"


# ---------------------------------------------------------------------------
# 실행
# ---------------------------------------------------------------------------
def collect_new(src, seen, max_pages, warnings):
    items = parse_rss(src.get(RSS_URL, "rss.xml"))
    new = [i for i in items if i["id"] not in seen]
    if seen and len(new) == len(items):
        # RSS(최근 10건)가 전부 새 공지 → 그 사이 놓친 공지가 있을 수 있다. 목록을 거슬러 올라간다
        ids, reached = {i["id"] for i in items}, False
        for page in range(1, max_pages + 1):
            rows = parse_list(src.get(LIST_URL.format(page=page), f"list-{page}.html"))
            if not rows:
                break
            fresh = [r for r in rows if r["id"] not in seen and r["id"] not in ids]
            new += fresh
            ids |= {r["id"] for r in fresh}
            if any(r["id"] in seen and not r.get("pinned") for r in rows):
                reached = True
                break
        if not reached:
            warnings.append(f"목록 {max_pages}쪽까지 이미 본 공지에 닿지 못했습니다. 빠진 공지가 있을 수 있으니 보호나라에서 직접 확인하세요")
    return new


def cmd_run(a):
    now = datetime.datetime.now().astimezone().strftime("%Y-%m-%dT%H:%M:%S%z")
    rules = load_watchlist(a.watchlist)
    inventory = load_inventory(a.data)
    st = load_state(a.data)
    st["last_run"] = now
    first_run = not st["seen"]
    src = Source(a.offline)
    warnings, new, guide_changes = [], [], []
    try:
        for n in collect_new(src, st["seen"], a.max_pages, warnings):
            body, cves = "", []
            if not a.no_detail:
                try:
                    body, cves = parse_view(src.get(VIEW_URL.format(ntt=n["id"]), f"view-{n['id']}.html"))
                    if not body:
                        warnings.append(f"본문을 읽지 못해 제목으로만 분류: {n['title']}")
                except FetchError as e:
                    warnings.append(f"상세 수집 실패, 제목으로만 분류: {n['title']} ({e})")
            level, matched, items, servers, actions = classify(n["title"], body, rules, inventory)
            n.update(level=level, matched=matched, items=items, servers=servers, actions=actions, cves=cves)
            new.append(n)
    except FetchError as e:
        save_state(a.data, st)
        print(f"[수집 실패] 보안공지: {e}\n  → 새 공지가 없다는 뜻이 아닙니다. 네트워크·사이트 상태를 확인하세요.", file=sys.stderr)
        return EXIT_FETCH
    try:
        g_now = parse_guide(src.get(GUIDE_URL, "guide.html"))
        if not g_now:
            warnings.append("KISA 자료실 목록에서 가이드 게시물을 찾지 못했습니다 (페이지 구조 변경 가능) — 가이드 개정 여부 확인 불가")
        had_baseline = bool(st["guide"])
        for g in g_now:
            old = st["guide"].get(g["id"])
            if old is None and had_baseline:
                guide_changes.append(dict(g, kind="새 게시물"))
            elif old and (old["date"], old["title"]) != (g["date"], g["title"]):
                guide_changes.append(dict(g, kind=f"변경 ({old['date']} → {g['date']})"))
            st["guide"][g["id"]] = {"title": g["title"], "date": g["date"]}
    except FetchError as e:
        warnings.append(f"가이드 페이지 수집 실패 — 개정 여부 확인 불가 ({e})")

    for n in new:
        st["seen"][n["id"]] = {"title": n["title"], "date": n["date"], "level": n["level"], "matched": n["matched"],
                               "cves": n["cves"], "first_seen": now, "baseline": first_run}
    st["last_ok"] = now
    save_state(a.data, st)

    report = render(now, new, guide_changes, warnings, first_run, bool(inventory))
    os.makedirs(os.path.join(a.data, "reports"), exist_ok=True)
    with open(os.path.join(a.data, "latest.md"), "w", encoding="utf-8", newline="\n") as f:
        f.write(report)
    if new or guide_changes:
        with open(os.path.join(a.data, "reports", now[:10] + ".md"), "a", encoding="utf-8", newline="\n") as f:
            f.write(report + "\n")
    targets = [n for n in new if n["level"] == "대상"]
    print(f"새 공지 {len(new)}건 (대상 {len(targets)}) · 가이드 변경 {len(guide_changes)}건" + (" · 첫 실행(기준선 기록)" if first_run else ""))
    for n in targets:
        print(f"  [대상] {n['title']} ({n['date']})  {', '.join(n['items'])}")
    for g in guide_changes:
        print(f"  [가이드] {g['kind']}: {g['title']} ({g['date']})")
    for w in warnings:
        print(f"  [경고] {w}")
    print(f"보고서: {os.path.join(a.data, 'latest.md')}")
    return EXIT_ALERT if (guide_changes or (targets and not first_run)) else EXIT_OK


def cmd_status(a):
    st = load_state(a.data)
    if not st["last_run"]:
        print("아직 실행한 적이 없습니다.  kisa monitor run")
        return 0
    print(f"마지막 실행 {st['last_run']} · 마지막 성공 {st['last_ok'] or '없음'} · 기록된 공지 {len(st['seen'])}건")
    for g in st["guide"].values():
        print(f"  가이드: {g['title']} ({g['date']})")
    rows = sorted(((v["date"], k, v) for k, v in st["seen"].items() if v["level"] == "대상"), reverse=True)[:15]
    for d, k, v in rows:
        print(f"  [대상] {d} {v['title']}  {VIEW_URL.format(ntt=k)}")
    return 0


def main(argv=None):
    if os.name == "nt":
        for s in (sys.stdout, sys.stderr):
            try:
                s.reconfigure(encoding="utf-8")
            except Exception:
                pass
    ap = argparse.ArgumentParser(prog="kisa monitor", description="KISA 보안공지·가이드 개정 모니터링")
    ap.add_argument("command", nargs="?", default="run", choices=["run", "status"])
    ap.add_argument("--data", default=os.path.join(HERE, "data"))
    ap.add_argument("--watchlist", default=os.path.join(HERE, "watchlist.tsv"))
    ap.add_argument("--offline", default="")
    ap.add_argument("--no-detail", action="store_true")
    ap.add_argument("--max-pages", type=int, default=5)
    a = ap.parse_args(argv)
    return cmd_status(a) if a.command == "status" else cmd_run(a)


if __name__ == "__main__":
    sys.exit(main())
