#!/usr/bin/env python3
"""Игротека — автопроверка перед выпуском.

Запуск:  python3 dev/release-check.py ВЕРСИЯ
Что делает:
  1) собирает сборку (dev/build-release.py) и проверяет её (токен-заглушка, версия, «Что нового»);
  2) node --check для каждого встроенного <script>;
  3) разбор всех .ps1 настоящим PowerShell (pwsh скачивается в /tmp/pwsh, если его нет);
  4) прогон в браузере (Playwright) с подменённым сервером: запуск, 4 темы, меню, настройки, справочник,
     тур, «Прогресс», импорт с ПК, подключение Epic, значки магазинов, защита списка при ошибке загрузки.
Итог: список ПРОЙДЕНО / ОШИБКА. Код выхода 1, если есть ошибки.
"""
import json, os, re, subprocess, sys, tarfile, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEV = os.path.join(ROOT, "dev")
ver = sys.argv[1] if len(sys.argv) > 1 else "0.0.0-check"
results = []
def ok(name, cond, detail=""):
    results.append((bool(cond), name, detail)); print(("  ✔ " if cond else "  ✘ ") + name + (f" — {detail}" if detail and not cond else ""))

print(f"== Сборка {ver}")
os.makedirs("/tmp/rel", exist_ok=True); os.makedirs("/tmp/t", exist_ok=True)
r = subprocess.run([sys.executable, os.path.join(DEV, "build-release.py"), ver], cwd=ROOT, capture_output=True, text=True)
ok("build-release.py отработал", r.returncode == 0, r.stderr[-300:])
REL = f"/tmp/rel/index-v{ver}.html"; SANDBOX = "/tmp/t/index.html"
rel = open(REL, encoding="utf-8").read()
ok("в сборке для ПК токен-заглушка (не «test»)", 'const TOKEN = "__IGROTEKA_TOKEN__";' in rel and 'const TOKEN = "test"' not in rel)
ok("версия подставлена", f'const IGROTEKA_VERSION = "{ver}";' in rel)
cl = open(os.path.join(DEV, "CHANGELOG.txt"), encoding="utf-8-sig").read()
ok("«Что нового» начинается с заголовка", cl.startswith("ИГРОТЕКА"))

print("== Синтаксис JavaScript")
scripts = re.findall(r'<script(?![^>]*\bsrc=)(?:\s[^>]*)?>(.*?)</script>', rel, re.S)
bad = []
for i, b in enumerate(scripts):
    p = f"/tmp/rc-s{i}.js"; open(p, "w").write(b)
    r = subprocess.run(["node", "--check", p], capture_output=True, text=True)
    if r.returncode: bad.append(f"script {i}: {r.stderr.strip().splitlines()[-1] if r.stderr.strip() else '?'}")
ok(f"node --check: {len(scripts)} скриптов", not bad, "; ".join(bad))

print("== PowerShell")
pw = "/tmp/pwsh/pwsh"
if not os.path.exists(pw):
    try:
        os.makedirs("/tmp/pwsh", exist_ok=True)
        urllib.request.urlretrieve("https://github.com/PowerShell/PowerShell/releases/download/v7.4.6/powershell-7.4.6-linux-x64.tar.gz", "/tmp/pwsh/p.tgz")
        tarfile.open("/tmp/pwsh/p.tgz").extractall("/tmp/pwsh"); os.chmod(pw, 0o755)
    except Exception as e:
        print("  (pwsh не скачался — разбор .ps1 пропущен:", e, ")")
if os.path.exists(pw):
    ps1 = [os.path.join(dp, f) for dp, _, fs in os.walk(DEV) for f in fs if f.endswith(".ps1")]
    cmd = "foreach($f in $args){ $e=$null;$t=$null; [void][System.Management.Automation.Language.Parser]::ParseFile($f,[ref]$t,[ref]$e); foreach($x in $e){ \"$f`:$($x.Extent.StartLineNumber): $($x.Message)\" } }"
    r = subprocess.run([pw, "-NoProfile", "-Command", cmd] + ps1, capture_output=True, text=True)
    errs = [l for l in r.stdout.splitlines() if l.strip()]
    ok(f"разбор {len(ps1)} файлов .ps1", not errs, "; ".join(errs[:3]))

print("== Браузер (сервер подменён)")
from playwright.sync_api import sync_playwright
html = open(SANDBOX, encoding="utf-8").read()
GAMES = [
    {"id": "a", "title": "Hollow Knight", "status": "done", "genre": "Метроидвания", "appid": 367520, "rating": 9, "hours": 40, "finished": "2026-03-01"},
    {"id": "b", "title": "Subnautica", "status": "playing", "genre": "Выживание", "pcKey": "epic:Jaguar", "launch": "com.epicgames.launcher://apps/x"},
    {"id": "c", "title": "Witcher <b>3</b> & \"co\"", "status": "notdone", "genre": "RPG", "pcKey": "gog:1", "launch": "C:\\GOG\\w.exe"},
    {"id": "d", "title": "GT2 Port", "status": "playing", "genre": "Гонки", "launch": "C:\\g\\gt2.exe"},
    {"id": "e", "title": "Crash", "status": "done", "genre": "Платформер", "raId": 11},
    {"id": "f", "title": "Хочу", "status": "wish", "genre": "RPG"},
    {"id": "g", "title": "Консольная", "status": "done", "genre": "RPG", "steam": 12345},
]
DATA = {"version": 2, "profiles": [{"id": "main", "name": "Тест"}], "current": "main", "libs": {"main": {"games": GAMES}}}
PC = {"scanned": "2026-12-15T17:00:00", "games": [
    {"key": "steam:367520", "name": "Hollow Knight", "source": "Steam", "steam": 367520, "genres": []},
    {"key": "epic:Jaguar", "name": "Subnautica", "source": "Epic", "steam": 0, "genres": [], "coverUrl": "https://cdn1.epicgames.com/x.jpg", "launch": "com.epicgames.launcher://apps/a%3Ab%3AJaguar"},
    {"key": "epic:A1", "name": "Limbo", "source": "Epic (не начато)", "steam": 0, "genres": ["Puzzle"], "launch": "com.epicgames.launcher://apps/A1", "unplayed": True},
    {"key": "epic:A1b", "name": "Limbo", "source": "Epic (не начато)", "steam": 0, "genres": [], "unplayed": True},
    {"key": "epic:A2", "name": "Dead Space", "source": "Epic (не установлена)", "steam": 0, "genres": [], "optional": True}],
    "stats": {"epic:Jaguar": {"h": 18.1, "src": "epic"}, "epic:A2": {"h": 28.7, "src": "epic"}}}

def run_page(p, mode="normal", stores=None):
    st = {"posts": [], "errors": []}
    b = p.chromium.launch(); pg = b.new_page(viewport={"width": 1366, "height": 860})
    pg.on("pageerror", lambda e: st["errors"].append(str(e)))
    pre = "localStorage.setItem('igroteka.tour179','1');" + (f"localStorage.setItem('igroteka.stores',{json.dumps(json.dumps(stores))});" if stores else "")
    pg.add_init_script(pre)
    def h(r):
        u = r.request.url
        if u.startswith("https://"): return r.abort()
        if u.rstrip("/").endswith("igro.test"): return r.fulfill(body=html, content_type="text/html")
        if "library.js" in u: return r.fulfill(body="window.LIBRARY={games:[{id:'x1',title:'Пример',status:'done',genre:'x'}]};", content_type="text/javascript")
        if "/api/data" in u:
            if r.request.method != "GET": st["posts"].append(r.request.post_data or ""); return r.fulfill(body='{"ok":true}', content_type="application/json")
            if mode == "403": return r.fulfill(status=403, body="нет доступа")
            return r.fulfill(body=json.dumps(DATA), content_type="application/json")
        if "/api/pcgames" in u: return r.fulfill(body=json.dumps(PC), content_type="application/json")
        if "/api/scan-status" in u: return r.fulfill(body='{"running":false,"hasKey":true}', content_type="application/json")
        if "/api/errlog" in u: st.setdefault("errlog", []).append(r.request.post_data); return r.fulfill(body='{"ok":true}', content_type="application/json")
        if "/api/" in u: return r.fulfill(body="{}", content_type="application/json")
        return r.fulfill(status=404, body="")
    pg.route("**/*", h); pg.goto("http://igro.test/"); pg.wait_for_timeout(3500)
    return b, pg, st

def click_ask(pg, rx):
    return pg.evaluate("(rx)=>{const b=[...document.querySelectorAll('#askBack.show button')].find(b=>new RegExp(rx).test(b.textContent)); if(b){b.click(); return true} return false}", rx)

with sync_playwright() as p:
    # 1) обычный запуск
    b, pg, st = run_page(p)
    ok("список загружен (7 игр, не пример)", pg.evaluate("window.libReady && lib.games.length===7 && !lib.games.some(g=>g.title==='Пример')"))
    ok("название с HTML-символами экранировано", pg.evaluate("!document.querySelector('#content b') || ![...document.querySelectorAll('.card .name')].some(e=>e.innerHTML.includes('<b>'))"))
    ok("значки магазинов на плитках", pg.evaluate("['a','b','c','d','e'].every(id=>document.querySelector(`.card[data-id=${id}] .store-dot`)) && !document.querySelector('.card[data-id=f] .store-dot') && !document.querySelector('.card[data-id=g] .store-dot')"))
    for sk in ["2026", "terraria", "ps1", "classic"]:
        pg.click("#skinBtn"); pg.wait_for_timeout(250); pg.click(f'[data-sk="{sk}"]'); pg.wait_for_timeout(400); pg.keyboard.press("Escape"); pg.wait_for_timeout(250)
        ok(f"тема {sk}: плитки на месте", pg.evaluate(f"document.body.classList.contains('skin-{sk}') || '{sk}'==='classic'") and pg.evaluate("document.querySelectorAll('.card').length>=7"))
    for k in ["contBtn", "pickBtn", "progBtn", "catBtn"]:
        try:
            pg.click(f"#{k}"); pg.wait_for_timeout(350); pg.keyboard.press("Escape"); pg.wait_for_timeout(150)
            ok(f"меню слева: #{k}", True)
        except Exception as e: ok(f"меню слева: #{k}", False, str(e)[:120])
    pg.click("#progBtn"); pg.wait_for_timeout(300)
    tabs = pg.evaluate("[...document.querySelectorAll('.prog-tabs button')].length")
    for i in range(tabs):
        pg.evaluate(f"document.querySelectorAll('.prog-tabs button')[{i}].click()"); pg.wait_for_timeout(350)
        pg.keyboard.press("Escape"); pg.wait_for_timeout(150); pg.click("#progBtn"); pg.wait_for_timeout(200)
    ok(f"«Прогресс»: {tabs} вкладок открываются", tabs >= 3)
    pg.click("#contBtn"); pg.wait_for_timeout(200)
    pg.click("#setBtn"); pg.wait_for_timeout(200)
    for t in pg.evaluate("[...document.querySelectorAll('#setTabs [data-st]')].map(b=>b.dataset.st)"):
        pg.evaluate(f"document.querySelector('#setTabs [data-st={t}]').click()"); pg.wait_for_timeout(150)
    ok("⚙ Настройки: вкладки и кнопки", pg.evaluate("!!document.querySelector('#setBack [data-sp=pc] #epicBtn') && !!document.querySelector('#errLogBtn') && !!document.querySelector('#helpBtn')"))
    pg.click("#helpBtn"); pg.wait_for_timeout(300)
    secs = pg.evaluate("[...document.querySelectorAll('#guideNav [data-gs]')].map(x=>x.dataset.gs)")
    for s in secs: pg.evaluate(f"document.querySelector('[data-gs={s}]').click()")
    ok(f"справочник: {len(secs)} разделов", len(secs) >= 9 and pg.evaluate("document.getElementById('guideC').textContent.length>100"))
    pg.click("#guideTour"); pg.wait_for_timeout(500); n = 0
    while pg.evaluate("document.getElementById('tourTip').style.display!=='none'") and n < 30:
        pg.click("#tourTip [data-t=next]"); pg.wait_for_timeout(120); n += 1
    ok(f"тур проходится до конца ({n} шагов)", 5 <= n < 30)
    ok("без ошибок JS (обычный запуск)", not st["errors"], "; ".join(st["errors"][:3]))
    ok("ни одной записи списка без действий игрока", all(len(json.loads(x).get("libs", {}).get("main", {}).get("games", [])) >= 7 for x in st["posts"] if x.startswith("{")))
    b.close()
    # 2) Epic выключен — нет пункта Epic, есть «＋ Подключить»
    b, pg, st = run_page(p, stores={"steam": True})
    ok("Epic выключен: только «＋ Подключить Epic Games»", pg.evaluate("!!document.getElementById('epicAdd') && ![...document.querySelectorAll('#srcList [data-src=epic]')].length"))
    ok("Epic выключен: часы Epic не берутся", pg.evaluate("!(lib.games.find(g=>g.id==='b').hours)"))
    # подключение
    pg.click("#epicAdd"); pg.wait_for_timeout(400); ok("подключение спрашивает разрешение", click_ask(pg, "Подключить"))
    pg.wait_for_timeout(4500)
    ok("окно вопроса поверх окна импорта", pg.evaluate("(()=>{const b=[...document.querySelectorAll('#askBack.show button')].pop(); if(!b) return false; const r=b.getBoundingClientRect(); return document.elementFromPoint(r.x+r.width/2, r.y+r.height/2)===b || b.contains(document.elementFromPoint(r.x+r.width/2, r.y+r.height/2)); })()"))
    asked = pg.evaluate("document.querySelector('#askBack.show') ? document.getElementById('askTitle').textContent : ''")
    ok("перед добавлением «Не начато» из Epic — вопрос", "Epic" in asked, asked)
    click_ask(pg, "^Добавить$"); pg.wait_for_timeout(1200)
    ok("Epic: Limbo добавлена как «Не начато» — один раз", pg.evaluate("lib.games.filter(g=>g.title==='Limbo' && g.status==='unstarted').length===1"))
    ok("Epic: часы Subnautica подтянулись", pg.evaluate("lib.games.find(g=>g.id==='b').hours===18.1"))
    ok("Epic: пункт «Где игра» появился", pg.evaluate("!!document.querySelector('#srcList [data-src=epic]')"))
    ok("Epic-игры не попадают в «Порты и скачанные»", pg.evaluate("!lib.games.filter(SRC.other[1]).some(g=>String(g.pcKey||'').startsWith('epic:'))"))
    ok("без ошибок JS (Epic)", not st["errors"], "; ".join(st["errors"][:3]))
    b.close()
    # 3) сервер отказал в загрузке — окно ошибки, список не перезаписан
    b, pg, st = run_page(p, mode="403"); pg.wait_for_timeout(6000)
    ok("ошибка загрузки: окно «Не получилось загрузить список»", pg.evaluate("(document.getElementById('bootBox')||{}).textContent||''").find("Не получилось") >= 0)
    ok("ошибка загрузки: ни одной записи /api/data", not st["posts"])
    b.close()

fails = [r for r in results if not r[0]]
print(f"\nИТОГ: {len(results) - len(fails)} из {len(results)} проверок пройдено" + (" — ЕСТЬ ОШИБКИ" if fails else " ✔"))
sys.exit(1 if fails else 0)
