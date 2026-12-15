#!/usr/bin/env python3
"""Тестовая сборка с легендарной темой «Северное сияние» (только для Ильи, в релиз не идёт).
   python3 dev/build-aurora-test.py ВЕРСИЯ  →  /tmp/rel/index-vВЕРСИЯ-aurora.html (для ПК) и /tmp/t/index-aurora.html (песочница)."""
import os, subprocess, sys
D = os.path.dirname(os.path.abspath(__file__)); ver = sys.argv[1]
subprocess.run([sys.executable, os.path.join(D, "build-release.py"), ver], check=True, cwd=os.path.dirname(D))
mod = open(os.path.join(D, "skin-aurora-module.html"), encoding="utf-8").read()
def inject(src, dst):
    s = open(src, encoding="utf-8").read()
    a = '    {id:"ps1", name:"Ретро PS1"'
    assert a in s
    s = s.replace(a, '    {id:"aurora", name:"✨ Северное сияние", desc:"Легендарная тема (тест): живое сияние над зимним лесом, звёзды и падающие звёзды, снег, который разлетается от мышки, иней на обложках, день и ночь по часам."},\n' + a, 1)
    i = s.rindex("</body>"); s = s[:i] + mod + s[i:]
    open(dst, "w", encoding="utf-8").write(s); print("→", dst)
inject(f"/tmp/rel/index-v{ver}.html", f"/tmp/rel/index-v{ver}-aurora.html")
inject("/tmp/t/index.html", "/tmp/t/index-aurora.html")
