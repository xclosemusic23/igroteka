import re, json, sys
d='/home/claude/igroteka/dev/'
ver=sys.argv[1]
src=open(d+'index-v15.2.html',encoding='utf-8').read(); mod=open(d+'online-module-wip.html',encoding='utf-8').read()
news=open(d+'news-module.html',encoding='utf-8').read().replace('__NEWS__', json.dumps(open(d+'CHANGELOG.txt',encoding='utf-8-sig').read(),ensure_ascii=False).replace('</','<\\/'))
a=src.index('<!-- ===================== ОНЛАЙН (v14)'); b=src.index('<!-- ===================== АВТООБНОВЛЕНИЕ (v15)')
out=src[:a]+mod.rstrip('\n')+'\n\n'+src[b:]
out=out.replace('const IGROTEKA_VERSION = "15.2";',f'const IGROTEKA_VERSION = "{ver}";',1)
pp=open(d+'passport-module.html',encoding='utf-8').read()
import base64
cm=open(d+'cards-module.html',encoding='utf-8').read()
fr={k:'data:image/webp;base64,'+base64.b64encode(open(d+'cards/frame-'+k+'.webp','rb').read()).decode() for k in ['common','rare','epic','plat','ch']}
cm=cm.replace('__CARD_FRAMES__',json.dumps(fr)).replace('__CARD_FONT__',base64.b64encode(open(d+'cards/montserrat-italic.woff','rb').read()).decode())
sk=open(d+'skins-module.html',encoding='utf-8').read().replace('__TERRA_BG__','data:image/webp;base64,'+base64.b64encode(open(d+'cards/skin-terraria-bg.webp','rb').read()).decode()).replace('__PS1_CASE__','data:image/webp;base64,'+base64.b64encode(open(d+'cards/ps1-case.webp','rb').read()).decode()).replace('__PS1_SPINE__','data:image/webp;base64,'+base64.b64encode(open(d+'cards/ps1-spine.webp','rb').read()).decode())
pp=pp+'\n'+cm+'\n'+sk+'\n'+open(d+'menu-module.html',encoding='utf-8').read()
i=out.rindex('</body>'); out=out[:i]+news+'\n'+pp+'\n'+out[i:]
open(f'/tmp/rel/index-v{ver}.html','w',encoding='utf-8').write(out)
for i,x in enumerate(re.findall(r'<script>(.*?)</script>',out,re.S)): open(f'/tmp/b{i}.js','w').write(x)
t=out.replace('  return {init, openLogin, openFriends};','''  window.__T = {friends, view, shelfCache, renderFr, openChat, updateChat, showFriend, openFriendGame, bigAvatar, extendCh,
    setMe:(u,m)=>{me=u;myUser=m;seen=new Set();seen.ready=true;}, setF:x=>{F=x;}, setBox:(a,b)=>{inbox=a;outbox=b;}, foot, fbListen, openFb, closeFb, getFb:()=>fbList};
  return {init, openLogin, openFriends};''').replace('const TOKEN = "__IGROTEKA_TOKEN__";','const TOKEN = "test";')
open('/tmp/t/index.html','w',encoding='utf-8').write(t)

# v17.9.1: серверный файл для выпуска — без тестовых кусков (живые обложки и т.п.), помеченных # >>> TEST-AURORA … # <<< TEST-AURORA
import re as _re
_srv = open(d+'server.ps1', encoding='utf-8-sig').read()
_srv = _re.sub(r'[ \t]*# >>> TEST-AURORA.*?# <<< TEST-AURORA[^\n]*\n', '', _srv, flags=_re.S)
open('/tmp/rel/server.ps1', 'w', encoding='utf-8-sig').write(_srv)
print('server.ps1 для выпуска → /tmp/rel/server.ps1 (без TEST-AURORA)')
