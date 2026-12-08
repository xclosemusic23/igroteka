import re, json, sys
d='/home/claude/igroteka/dev/'
ver=sys.argv[1]
src=open(d+'index-v15.2.html',encoding='utf-8').read(); mod=open(d+'online-module-wip.html',encoding='utf-8').read()
news=open(d+'news-module.html',encoding='utf-8').read().replace('__NEWS__', json.dumps(open(d+'CHANGELOG.txt',encoding='utf-8-sig').read(),ensure_ascii=False).replace('</','<\\/'))
a=src.index('<!-- ===================== ОНЛАЙН (v14)'); b=src.index('<!-- ===================== АВТООБНОВЛЕНИЕ (v15)')
out=src[:a]+mod.rstrip('\n')+'\n\n'+src[b:]
out=out.replace('const IGROTEKA_VERSION = "15.2";',f'const IGROTEKA_VERSION = "{ver}";',1)
pp=open(d+'passport-module.html',encoding='utf-8').read()
i=out.rindex('</body>'); out=out[:i]+news+'\n'+pp+'\n'+out[i:]
open(f'/tmp/rel/index-v{ver}.html','w',encoding='utf-8').write(out)
for i,x in enumerate(re.findall(r'<script>(.*?)</script>',out,re.S)): open(f'/tmp/b{i}.js','w').write(x)
t=out.replace('  return {init, openLogin, openFriends};','''  window.__T = {friends, view, shelfCache, renderFr, openChat, updateChat, showFriend, openFriendGame, bigAvatar, extendCh,
    setMe:(u,m)=>{me=u;myUser=m;seen=new Set();seen.ready=true;}, setF:x=>{F=x;}, setBox:(a,b)=>{inbox=a;outbox=b;}, foot};
  return {init, openLogin, openFriends};''').replace('const TOKEN = "__IGROTEKA_TOKEN__";','const TOKEN = "test";')
open('/tmp/t/index.html','w',encoding='utf-8').write(t)
