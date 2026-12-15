param([switch]$Silent)
# Игротека: ищет установленные игры (Steam, Epic, GOG) и готовит их для импорта.
# v16.2: купленные, но не запускавшиеся игры Steam помечаются unplayed (статус «Не начато»).
# Ничего не меняет на компьютере — только читает списки игр и пишет файл data\pc-games.js
$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
$root = Split-Path -Parent $PSScriptRoot
$out  = Join-Path $root 'data\pc-games.js'
$games = New-Object System.Collections.ArrayList
$skip = '(?i)(obs studio|toolkit|mod tools|modding tool|editor$|\bsdk\b|wallpaper|redistributable|steamworks|proton|steam linux runtime|steamvr|soundtrack|dedicated server|\bsdk\b|benchmark|wallpaper engine|demo$)'

Write-Host ''
Write-Host '  ИГРОТЕКА — поиск игр на этом компьютере' -ForegroundColor Yellow
Write-Host ''

# ---------- Steam ----------
$steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam').SteamPath
if (-not $steam) { $steam = (Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam').InstallPath }
if (-not $steam) { $steam = "${env:ProgramFiles(x86)}\Steam" }
$steam = $steam -replace '/', '\'
$libs = @()
if (Test-Path $steam) {
  $libs += $steam
  $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
  if (Test-Path $vdf) {
    foreach ($m in [regex]::Matches((Get-Content $vdf -Raw -Encoding UTF8), '"path"\s+"([^"]+)"')) {
      $libs += ($m.Groups[1].Value -replace '\\\\', '\')
    }
  }
}
$libs = $libs | Select-Object -Unique
$steamFound = @()
foreach ($lib in $libs) {
  foreach ($f in (Get-ChildItem (Join-Path $lib 'steamapps') -Filter 'appmanifest_*.acf')) {
    $t = Get-Content $f.FullName -Raw -Encoding UTF8
    $id = [regex]::Match($t, '"appid"\s+"(\d+)"').Groups[1].Value
    $name = [regex]::Match($t, '"name"\s+"([^"]+)"').Groups[1].Value
    if (-not $id -or -not $name -or $name -match $skip -or $id -eq '228980') { continue }
    $steamFound += [pscustomobject]@{ id = [int]$id; name = $name }
  }
}
$steamFound = $steamFound | Sort-Object id -Unique
Write-Host ("  Steam: найдено игр — {0}" -f @($steamFound).Count)

function Get-LocalCover($appid) {
  $cache = Join-Path $steam 'appcache\librarycache'
  $cands = @()
  $dir = Join-Path $cache "$appid"
  if (Test-Path $dir) { $cands += Get-ChildItem $dir -Recurse -File | Where-Object { $_.Name -match '^library_(600x900|capsule)' } }
  $cands += Get-ChildItem $cache -File -Filter "${appid}_library_600x900*.jpg"
  $best = $cands | Sort-Object Length -Descending | Select-Object -First 1
  if ($best -and $best.Length -gt 3000) { return [IO.File]::ReadAllBytes($best.FullName) }
  return $null
}
function Get-SteamInfo($appid) {
  $info = @{ genres = @(); cover = $null }
  try {
    $r = Invoke-RestMethod -UseBasicParsing -TimeoutSec 10 "https://store.steampowered.com/api/appdetails?appids=$appid&l=english&filters=genres"
    $d = $r."$appid"
    if ($d.success -and $d.data.genres) { $info.genres = @($d.data.genres | ForEach-Object { $_.description }) }
  } catch {}
  try {
    $q = '{"ids":[{"appid":' + $appid + '}],"context":{"language":"english","country_code":"US"},"data_request":{"include_assets":true}}'
    $r = Invoke-RestMethod -UseBasicParsing -TimeoutSec 10 ("https://api.steampowered.com/IStoreBrowseService/GetItems/v1?input_json=" + [uri]::EscapeDataString($q))
    $a = $r.response.store_items[0].assets
    $file = $a.library_capsule_2x; if (-not $file) { $file = $a.library_capsule }
    if ($file) { $info.cover = 'https://shared.cloudflare.steamstatic.com/store_item_assets/' + ($a.asset_url_format -replace '\$\{FILENAME\}', $file) }
  } catch {}
  return $info
}

$i = 0
foreach ($g in $steamFound) {
  $i++
  Write-Host ("  [{0}/{1}] {2}" -f $i, @($steamFound).Count, $g.name)
  $info = Get-SteamInfo $g.id
  $img = Get-LocalCover $g.id
  $obj = [ordered]@{ key = "steam:$($g.id)"; name = $g.name; source = 'Steam'; steam = $g.id; genres = $info.genres; coverUrl = $info.cover; image = $null }
  if ($img) { $obj.image = 'data:image/jpeg;base64,' + [Convert]::ToBase64String($img) }
  [void]$games.Add($obj)
  Start-Sleep -Milliseconds 300
}

# ---------- Статистика Steam: часы (всегда) и достижения (если есть ключ) ----------
$stats = @{}
$acc = $null
$ud = Join-Path $steam 'userdata'
$lc = Get-ChildItem $ud -Directory | Where-Object { $_.Name -match '^\d+$' -and (Test-Path (Join-Path $_.FullName 'config\localconfig.vdf')) } |
      Sort-Object { (Get-Item (Join-Path $_.FullName 'config\localconfig.vdf')).LastWriteTime } -Descending | Select-Object -First 1
if ($lc) {
  $acc = [long]$lc.Name
  $text = [IO.File]::ReadAllText((Join-Path $lc.FullName 'config\localconfig.vdf'))
  $rx = [regex]'"(\d+)"\s*\{((?:[^{}]|\{(?:[^{}]|\{[^{}]*\})*\})*)\}'
  foreach ($m in $rx.Matches($text)) {
    $pt = [regex]::Match($m.Groups[2].Value, '"Playtime"\s+"(\d+)"')
    if ($pt.Success) {
      $o = @{ h = [Math]::Round([int]$pt.Groups[1].Value / 60, 1) }
      $lp = [regex]::Match($m.Groups[2].Value, '"LastPlayed"\s+"(\d+)"')
      if ($lp.Success -and [long]$lp.Groups[1].Value -gt 0) { $o.l = [DateTimeOffset]::FromUnixTimeSeconds([long]$lp.Groups[1].Value).LocalDateTime.ToString('yyyy-MM-ddTHH:mm:ss') }
      $stats[$m.Groups[1].Value] = $o
    }
  }
  Write-Host ("  Steam: время в играх прочитано — {0} игр" -f $stats.Count)
}
$owned = @()
. (Join-Path $PSScriptRoot 'steam-key.ps1')
$key = Get-SteamKey
if (-not $key) { $key = '' }
if (-not $key -and -not (Test-SteamKeySkipped) -and $acc -and -not $Silent) {
  Write-Host ''
  Write-Host '  Достижения Steam: нужен бесплатный ключ (один раз).' -ForegroundColor Yellow
  Write-Host '  1) Сейчас откроется страница Steam — войдите, в поле «Domain Name» напишите localhost,'
  Write-Host '     поставьте галочку и нажмите Register.'
  Write-Host '  2) Скопируйте ключ (Key) и вставьте сюда правой кнопкой мыши, потом Enter.'
  Write-Host '  Просто Enter — пропустить (ключ можно добавить потом в Игротеке: «🔑 Steam-ключ»).'
  Start-Process 'https://steamcommunity.com/dev/apikey'
  $key = (Read-Host '  Ключ').Trim()
  Set-SteamKey $key
  if ($key -notmatch '^[0-9A-Fa-f]{32}$') { $key = '' }
}
if ($acc -and $key -match '^[0-9A-Fa-f]{32}$') {
  $sid = 76561197960265728 + $acc
  try {
    $r = Invoke-RestMethod -UseBasicParsing -TimeoutSec 20 "https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/?key=$key&steamid=$sid&include_appinfo=1&include_played_free_games=1"
    $owned = @($r.response.games)
    foreach ($o in $owned) {
      $k = "$($o.appid)"; if (-not $stats.ContainsKey($k)) { $stats[$k] = @{} }
      $stats[$k].h = [Math]::Round([int]$o.playtime_forever / 60, 1)
    }
    Write-Host ("  Steam: игр в библиотеке — {0}" -f $owned.Count)
  } catch { Write-Host '  Steam: не удалось получить библиотеку (проверьте ключ и что профиль открыт)' -ForegroundColor Red }
  $played = @($owned | Where-Object { $_.playtime_forever -gt 0 })
  $i = 0
  foreach ($o in $played) {
    $i++
    Write-Progress -Activity 'Достижения Steam' -Status $o.name -PercentComplete ($i * 100 / [Math]::Max(1, $played.Count))
    try {
      $r = Invoke-RestMethod -UseBasicParsing -TimeoutSec 10 "https://api.steampowered.com/ISteamUserStats/GetPlayerAchievements/v1/?key=$key&steamid=$sid&appid=$($o.appid)"
      $list = @($r.playerstats.achievements)
      if ($list.Count) { $stats["$($o.appid)"].a = @($list | Where-Object { $_.achieved -eq 1 }).Count; $stats["$($o.appid)"].t = $list.Count }
    } catch {}
    Start-Sleep -Milliseconds 150
  }
  Write-Progress -Activity 'Достижения Steam' -Completed
  Write-Host ("  Steam: достижения прочитаны — {0} игр" -f @($stats.Values | Where-Object { $_.t }).Count)
  # игры из библиотеки, которые не установлены, но в них играли, — тоже предложим (без галочки)
  $inst = @{}; foreach ($g in $games) { $inst["$($g.steam)"] = 1 }
  foreach ($o in $played) {
    if ($inst.ContainsKey("$($o.appid)") -or $o.name -match $skip) { continue }
    [void]$games.Add([ordered]@{ key = "steam:$($o.appid)"; name = $o.name; source = 'Steam (не установлена)'; steam = [int]$o.appid; genres = @(); coverUrl = $null; image = $null; optional = $true })
  }
  # купленные, но ни разу не запущенные (v16.2) — Игротека добавит их со статусом «Не начато»
  $n = 0
  foreach ($o in @($owned | Where-Object { -not $_.playtime_forever })) {
    if ($inst.ContainsKey("$($o.appid)") -or $o.name -match $skip) { continue }
    $inst["$($o.appid)"] = 1
    [void]$games.Add([ordered]@{ key = "steam:$($o.appid)"; name = $o.name; source = 'Steam (не начато)'; steam = [int]$o.appid; genres = @(); coverUrl = $null; image = $null; unplayed = $true })
    $n++
  }
  Write-Host ("  Steam: куплено, но не запускалось — {0}" -f $n)
}
# установленные, но ни разу не запущенные
foreach ($g in $games) {
  if ($g.source -ne 'Steam') { continue }
  $st = $stats["$($g.steam)"]
  if (-not $st -or -not $st.h) { $g.unplayed = $true }
}

# ---------- Epic Games (v17.9: установленные + купленные/забранные из кэша лаунчера, часы, обложки; без входа в аккаунт) ----------
function NormS($n) { return (($n.ToLower() -replace '[™®©]', '') -replace '[^a-zа-я0-9]+', ' ').Trim() }
$steamNames = @{}; foreach ($g in $games) { if ($g.steam) { $steamNames[(NormS $g.name)] = 1 } }
function Parse-Json([string]$t) {
  try { Add-Type -AssemblyName System.Web.Extensions -ErrorAction Stop; $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer; $js.MaxJsonLength = [int]::MaxValue; $r = $js.DeserializeObject($t); return ,$r }
  catch { $r = $t | ConvertFrom-Json -AsHashtable; return ,$r }
}
function Read-Json($path) { $r = Parse-Json ([IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)); return ,$r }
function G($d, $k) {   # безопасно взять поле словаря (нет поля — $null)
  if ($null -eq $d -or $d -isnot [Collections.IDictionary]) { return $null }
  try { if ($d.ContainsKey($k)) { return $d[$k] } ; return $null } catch { try { return $d[$k] } catch { return $null } }
}
$eg = @{}; $egInst = @{}; $egTime = @{}; $cat = @{}
# v17.9: Epic — ТОЛЬКО если игрок сам подключил (⚙ → «🎮 Epic Games» / галочка в «Игры с этого ПК»); иначе файлы Epic не читаем вообще
$epicOn = $false
try { $pr = Get-Content (Join-Path $root 'data\prefs.json') -Raw -Encoding UTF8 | ConvertFrom-Json; $sc = [string]$pr.'igroteka.stores'; if ($sc) { $epicOn = [bool]($sc | ConvertFrom-Json).epic } } catch {}
if (-not $epicOn) { Write-Host '  Epic Games: не подключён — пропускаю' }
# установленные — старый лаунчер (манифесты в ProgramData)
$epicMan = Join-Path $env:ProgramData 'Epic\EpicGamesLauncher\Data\Manifests'
if ($epicOn -and (Test-Path $epicMan)) {
  foreach ($f in (Get-ChildItem $epicMan -Filter '*.item')) {
    try { $j = Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { continue }
    if (-not $j.AppName) { continue }
    if ($j.AppCategories -and -not ($j.AppCategories -contains 'games')) { continue }
    if ($j.InstallLocation -and -not (Test-Path -LiteralPath $j.InstallLocation)) { continue }
    $an = [string]$j.AppName; $egInst[$an] = 1
    if (-not $eg.ContainsKey($an)) { $eg[$an] = @{ name = $j.DisplayName; ns = $j.CatalogNamespace; item = $j.CatalogItemId; genres = @() } }
  }
}
# установленные — новый лаунчер (com.epicgames.eglv2\installations.jsonl, последняя запись по каждой установке)
$egl2 = Join-Path $env:LOCALAPPDATA 'com.epicgames.eglv2'
$instF = Join-Path $egl2 'installations.jsonl'
if ($epicOn -and (Test-Path $instF)) {
  $last = @{}
  foreach ($line in [IO.File]::ReadAllLines($instF, [Text.Encoding]::UTF8)) {
    if ($line -notmatch '"installationId"') { continue }
    try { $j = $line | ConvertFrom-Json } catch { continue }
    if ($j.installationId) { $last[[string]$j.installationId] = $j }
  }
  foreach ($j in $last.Values) {
    if (-not $j.artifactId -or -not $j.dir -or $j.removed -or $j.uninstalled) { continue }
    if (-not (Test-Path -LiteralPath $j.dir)) { continue }
    $an = [string]$j.artifactId; $egInst[$an] = 1
    if (-not $eg.ContainsKey($an)) { $eg[$an] = @{ name = $null; ns = $j.namespace; item = $j.itemId; genres = @() } }
  }
}
# каталог (названия, обложки, категории) и библиотека аккаунта — из кэша нового лаунчера
$catF = Join-Path $egl2 'cache\prod\catalog-cache.json'
if ($epicOn -and (Test-Path $catF)) { try { $c = G (Read-Json $catF) 'items'; if ($c) { foreach ($k in @($c.Keys)) { $it = G $c[$k] 'item'; if ($it) { $cat[[string]$k] = $it } } } } catch {} }
foreach ($acc in @(if ($epicOn) { Get-ChildItem (Join-Path $egl2 'cache\prod\account') -Directory -ErrorAction SilentlyContinue })) {
  $lf = Join-Path $acc.FullName 'library-cache.json'
  if (Test-Path $lf) {
    try {
      foreach ($x in @(G (Read-Json $lf) 'items')) {
        if (-not $x -or (G $x 'recordType') -ne 'APPLICATION') { continue }
        $ai = G $x 'appId'; $an = [string](G $ai 'appName'); if (-not $an) { continue }
        $gen = @(); foreach ($t in @(G $x 'tags')) { if ($t -and (G $t 'groupName') -eq 'genre') { $gen += [string](G $t 'name') } }
        $eg[$an] = @{ name = (G $x 'title'); ns = (G $ai 'namespaceId'); item = (G $ai 'itemId'); genres = $gen; owned = $true }
      }
    } catch {}
  }
  $pf = Join-Path $acc.FullName 'playtime-cache.json'
  if (Test-Path $pf) { try { foreach ($q in @(G (Read-Json $pf) 'items')) { if ($q) { $egTime[[string](G $q 'artifactId')] = [double](G $q 'totalTime') } } } catch {} }
}
# старый лаунчер: купленные — из catcache.bin (base64 JSON), если нового кэша нет
$cc = Join-Path $env:LOCALAPPDATA 'EpicGamesLauncher\Saved\Data\Catalog\catcache.bin'
if ($epicOn -and (Test-Path $cc) -and -not @($eg.Values | Where-Object { $_.owned }).Count) {
  try {
    $arr = Parse-Json ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(([IO.File]::ReadAllText($cc)).Trim())))
    foreach ($it in @($arr)) {
      if (-not $it) { continue }
      $id = [string](G $it 'id'); if ($id) { $cat[$id] = $it }
      $ri = @(G $it 'releaseInfo'); $an = $null; if ($ri.Count -and $ri[0]) { $an = [string](G $ri[0] 'appId') }
      if (-not $an -or $eg.ContainsKey($an)) { continue }
      $eg[$an] = @{ name = (G $it 'title'); ns = (G $it 'namespace'); item = $id; genres = @(); owned = $true }
    }
  } catch {}
}
$n = 0; $nOwn = 0; $egSeen = @{}
foreach ($an in @(@($eg.Keys) | Sort-Object { -not $egInst.ContainsKey($_) })) {
  $e = $eg[$an]; $ci = $null; if ($e.item -and $cat.ContainsKey([string]$e.item)) { $ci = $cat[[string]$e.item] }
  $name = $e.name; if (-not $name -and $ci) { $name = G $ci 'title' }
  if (-not $name) { continue }
  if ($ci) {
    $cats = @(foreach ($c in @(G $ci 'categories')) { if ($c) { G $c 'path' } })
    if ($cats.Count -and (-not ($cats -contains 'games') -or ($cats -contains 'addons') -or ($cats -contains 'engines'))) { continue }
    if (G $ci 'mainGameItem') { continue }
  }
  if ($name -match $skip -or $name -match '(?i)unreal engine|epic games launcher') { continue }
  if ($steamNames.ContainsKey((NormS $name))) { continue }   # уже есть в Steam — Steam главнее
  if ($egSeen.ContainsKey((NormS $name))) { continue }       # два издания с одним названием — одна запись
  $egSeen[(NormS $name)] = 1
  $cover = $null; $wide = $null
  if ($ci) { foreach ($im in @(G $ci 'keyImages')) { if (-not $im) { continue }; $tp = G $im 'type'
      if ($tp -eq 'DieselGameBoxTall') { $cover = G $im 'url' } elseif ($tp -eq 'OfferImageTall' -and -not $cover) { $cover = G $im 'url' } elseif ($tp -eq 'DieselGameBox' -and -not $wide) { $wide = G $im 'url' } } }
  if (-not $cover) { $cover = $wide }
  $key = "epic:$an"; $h = 0
  if ($egTime.ContainsKey($an)) { $h = [Math]::Round($egTime[$an] / 3600, 1) }   # totalTime — в секундах
  if ($h -gt 0) { $stats[$key] = @{ h = $h; src = 'epic' } }
  $inst = $egInst.ContainsKey($an)
  $launch = if ($e.ns -and $e.item) { "com.epicgames.launcher://apps/$($e.ns)%3A$($e.item)%3A$($an)?action=launch&silent=true" } else { "com.epicgames.launcher://apps/$($an)?action=launch&silent=true" }
  $src = if ($inst) { 'Epic' } elseif ($h -gt 0) { 'Epic (не установлена)' } else { 'Epic (не начато)' }
  $o = [ordered]@{ key = $key; name = $name; source = $src; steam = 0; genres = @($e.genres | Where-Object { $_ }); coverUrl = $cover; image = $null; launch = $launch }
  if (-not $inst -and $h -gt 0) { $o.optional = $true }
  if ($h -le 0 -and (-not $inst -or $egTime.Count)) { $o.unplayed = $true }   # установленную без данных о часах (старый лаунчер) «Не начато» не считаем
  [void]$games.Add($o)
  if ($inst) { $n++ } else { $nOwn++ }
}
if ($epicOn) { Write-Host ("  Epic Games: установлено — {0}, в библиотеке ещё — {1}" -f $n, $nOwn) }

# ---------- GOG ----------
$n = 0
foreach ($k in (Get-ChildItem 'HKLM:\SOFTWARE\WOW6432Node\GOG.com\Games')) {
  $p = Get-ItemProperty $k.PSPath
  $name = $p.gameName; if (-not $name) { $name = $p.GAMENAME }
  if (-not $name -or $name -match $skip) { continue }
  if ($steamNames.ContainsKey((NormS $name))) { continue }
  $exe = $p.exe; if (-not $exe -and $p.path -and $p.exeFile) { $exe = Join-Path $p.path $p.exeFile }
  [void]$games.Add([ordered]@{ key = "gog:$($k.PSChildName)"; name = $name; source = 'GOG'; steam = 0; genres = @(); coverUrl = $null; image = $null; launch = $exe })
  $n++
}
Write-Host ("  GOG: найдено игр — {0}" -f $n)

# ---------- Рабочий стол и папки с играми (репаки, порты, скачанные игры) ----------
# программы, которые точно не игры
$notGame = '(?i)(^(google chrome|chrome|firefox|microsoft edge|opera gx|opera browser|yandex|яндекс|браузер|browser|telegram|discord|whatsapp|viber|spotify|steam|epic games launcher|gog galaxy|battle\.net|ubisoft connect|ea app|origin|rockstar games launcher|riot client|vk play|игровой центр|lesta game center|wargaming\.net game center|game center|gaijin|launcher|xbox app|obs studio|obs|photoshop|illustrator|premiere pro|after effects|microsoft word|word|excel|powerpoint|outlook|onedrive|microsoft teams|zoom|skype|vlc|media player|winrar|7-zip|utorrent|qbittorrent|bittorrent|notepad\+\+|notepad|visual studio|vs code|visual studio code|code|cursor|unity hub|unity|blender|ableton live|ableton|fl studio|audacity|nvidia|geforce experience|amd software|radeon software|msi afterburner|rivatuner|cpu-z|gpu-z|hwmonitor|aida64|anydesk|teamviewer|claude|chatgpt|корзина|recycle bin|этот компьютер|this pc|панель управления|control panel|документы|загрузки|downloads|documents)(\s.*)?$|\b(setup|install|uninstall|unins\d*|redist|vcredist|directx|драйвер|driver|retroarch|rpcs3|pcsx2|duckstation|ppsspp|dolphin emu|yuzu|ryujinx|citra|cemu|xenia|shadps4|vita3k|epsxe|emulator|эмулятор)\b)'
function Clean-Name($n) {
  $n = $n -replace '(?i)\s*-\s*(ярлык|shortcut)$', ''
  $n = $n -replace '(?i)[\[\(][^\]\)]*(repack|fitgirl|xatab|mechanics|r\.g\.|elamigos|dodi|steamrip|portable|by |gog|build|v\d|rus|eng|multi|torrent)[^\]\)]*[\]\)]', ''
  if ($n -notmatch ' ') { $n = $n -replace '[._]+', ' ' }
  $n = $n -replace '(?i)\s+(v|ver\.?|version|build)\s*\d[\w.\-]*$', ''
  $n = $n -replace '(?i)\s+(repack|portable|rus|eng)$', ''
  return ($n -replace '\s+', ' ').Trim(' ', '-', '_')
}
function NormN($n) { return (($n.ToLower() -replace '[™®©]', '') -replace '[^a-zа-я0-9]+', ' ').Trim() }
$haveNames = @{}; foreach ($g in $games) { $haveNames[(NormN $g.name)] = 1 }
$extra = New-Object System.Collections.ArrayList
function Add-Extra($name, $where, $path) {
  $name = Clean-Name $name
  if (-not $name -or $name.Length -lt 2 -or $name -match $notGame) { return }
  $k = NormN $name
  if ($haveNames.ContainsKey($k)) { return }
  $haveNames[$k] = 1
  [void]$extra.Add([pscustomobject]@{ name = $name; where = $where; path = $path })
}
# главный .exe игры в папке: самый большой, не установщик/не служебный
function Find-MainExe($dir, $depth) {
  $e = Get-ChildItem $dir -Recurse -Depth $depth -Filter '*.exe' -File |
       Where-Object { $_.Name -notmatch '(?i)(unins|setup|install|redist|vc_?redist|dxsetup|directx|crash|report|helper|launcherpatch|updater|dotnet|ue4prereq|uninst|cleanup|touchup)' } |
       Sort-Object Length -Descending | Select-Object -First 1
  if ($e) { return $e.FullName } else { return $null }
}
$shell = New-Object -ComObject WScript.Shell

# ---------- Другие лаунчеры: Ubisoft, EA, Battle.net, Riot, Rockstar, Lesta/VK Play и т.д. (по списку установленных программ) ----------
$pubs = '(?i)(ubisoft|electronic arts|\bea\b|blizzard|activision|riot games|rockstar|bethesda|cd projekt|square enix|wargaming|lesta|vk play|mail\.ru|my\.games|gaijin|mihoyo|hoyoverse|cognosphere|krafton|bandai namco|sega|capcom|2k games|paradox|warner bros|deep silver|focus|thq|devolver|kalypso|team17|frontier|koei|konami|nexon|pearl abyss|kuro|hypergryph|game science|remedy|ubisoft entertainment)'
$uninst = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
$n = 0
foreach ($e in (Get-ItemProperty $uninst)) {
  $name = $e.DisplayName; if (-not $name) { continue }
  if ($e.PSChildName -match '^Steam App' -or "$($e.UninstallString)" -match '(?i)steam://|epicgames') { continue }
  $loc = "$($e.InstallLocation)"
  $isGame = ($e.Publisher -match $pubs) -or ($loc -match '(?i)\\(games|игры)\\|ubisoft game launcher\\games|\\ea games\\|riot games\\')
  if (-not $isGame -or $e.SystemComponent -eq 1) { continue }
  $launch = $null
  $icon = "$($e.DisplayIcon)" -replace '^"|"?,\s*-?\d+$|"$', ''
  if ($icon -match '(?i)\.exe$' -and $icon -notmatch '(?i)unins|setup|install' -and (Test-Path -LiteralPath $icon)) { $launch = $icon }
  elseif ($loc -and (Test-Path -LiteralPath $loc)) { $launch = Find-MainExe $loc 2 }
  $src = 'Установлено'
  if ($e.Publisher -match '(?i)ubisoft') { $src = 'Ubisoft' } elseif ($e.Publisher -match '(?i)electronic arts|\bea\b') { $src = 'EA' }
  elseif ($e.Publisher -match '(?i)blizzard|activision') { $src = 'Battle.net' } elseif ($e.Publisher -match '(?i)riot') { $src = 'Riot' }
  elseif ($e.Publisher -match '(?i)lesta|vk play|mail\.ru|my\.games') { $src = 'VK Play / Lesta' }
  $before = $extra.Count
  Add-Extra $name $src $launch
  if ($extra.Count -gt $before) { $n++ }
}
# Ubisoft Connect: точный запуск через лаунчер
foreach ($k in (Get-ChildItem 'HKLM:\SOFTWARE\WOW6432Node\Ubisoft\Launcher\Installs')) {
  $dir = (Get-ItemProperty $k.PSPath).InstallDir
  if (-not $dir) { continue }
  $nm = Split-Path ($dir.TrimEnd('/', '\')) -Leaf
  $hit = $extra | Where-Object { (NormN $_.name) -eq (NormN $nm) } | Select-Object -First 1
  if ($hit) { $hit.path = "uplay://launch/$($k.PSChildName)/0"; $hit.where = 'Ubisoft' }
  else { $before = $extra.Count; Add-Extra $nm 'Ubisoft' "uplay://launch/$($k.PSChildName)/0"; if ($extra.Count -gt $before) { $n++ } }
}
Write-Host ("  Другие лаунчеры (Ubisoft, EA, Battle.net и др.): найдено — {0}" -f $n)

# ---------- Xbox / Microsoft Store (Game Pass) ----------
$n = 0
foreach ($pk in (Get-AppxPackage | Where-Object { -not $_.IsFramework -and $_.SignatureKind -eq 'Store' -and $_.InstallLocation })) {
  if (-not (Test-Path (Join-Path $pk.InstallLocation 'MicrosoftGame.config'))) { continue }   # так помечены игры
  try {
    $mf = Get-AppxPackageManifest $pk
    $app = @($mf.Package.Applications.Application)[0]
    $nm = $mf.Package.Properties.DisplayName
    if (-not $nm -or $nm -match '^ms-resource') { $nm = $app.VisualElements.DisplayName }
    if (-not $nm -or $nm -match '^ms-resource') { $nm = ($pk.Name -split '\.')[-1] }
    $before = $extra.Count
    Add-Extra $nm 'Xbox' ("shell:AppsFolder\" + $pk.PackageFamilyName + "!" + $app.Id)
    if ($extra.Count -gt $before) { $n++ }
  } catch {}
}
Write-Host ("  Xbox / Microsoft Store: найдено — {0}" -f $n)
$desktops = @([Environment]::GetFolderPath('Desktop'), (Join-Path $env:PUBLIC 'Desktop')) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique
foreach ($d in $desktops) {
  # ярлыки
  foreach ($f in (Get-ChildItem $d -File | Where-Object { $_.Extension -in '.lnk', '.url' })) {
    $target = ''
    if ($f.Extension -eq '.lnk') { $target = $shell.CreateShortcut($f.FullName).TargetPath }
    else { $target = [regex]::Match((Get-Content $f.FullName -Raw), 'URL=(.+)').Groups[1].Value }
    if ($target -match '(?i)^(steam|com\.epicgames|goggalaxy|uplay|origin)') { continue }
    if ($f.BaseName -match '(?i)игротека|igroteka' -or $target -match '(?i)\\(powershell|cmd|pwsh)\.exe$') { continue }   # ярлык самой Игротеки
    if ($f.Extension -eq '.lnk' -and $target -notmatch '(?i)\.exe$') { continue }
    if ([IO.Path]::GetFileNameWithoutExtension($target) -match $notGame -and $target -notmatch '(?i)(shadps4|rpcs3|yuzu|ryujinx|cemu|xenia|pcsx2|duckstation|ppsspp|dolphin|citra|vita3k|retroarch)') { continue }   # ярлык на программу (не на игру через эмулятор)
    Add-Extra $f.BaseName 'Рабочий стол' $f.FullName
  }
  # папки с игрой (внутри есть .exe)
  foreach ($dir in (Get-ChildItem $d -Directory)) {
    if ($dir.Name -match $notGame) { continue }
    $exe = Find-MainExe $dir.FullName 2
    if ($exe) { Add-Extra $dir.Name 'Рабочий стол' $exe }
  }
}
# папки Games / Игры в корне дисков
foreach ($drv in (Get-PSDrive -PSProvider FileSystem)) {
  foreach ($gf in 'Games', 'Игры', 'Game', 'Игры ПК') {
    $gp = Join-Path $drv.Root $gf
    if (-not (Test-Path $gp)) { continue }
    foreach ($dir in (Get-ChildItem $gp -Directory)) {
      $exe = Find-MainExe $dir.FullName 3
      if ($exe) { Add-Extra $dir.Name ("Папка " + $gp) $exe }
    }
  }
}
Write-Host ("  Рабочий стол и папки игр: найдено — {0}" -f $extra.Count)

# для каждой — пробуем найти обложку и жанр в Steam по названию
$i = 0
foreach ($e in $extra) {
  $i++
  Write-Host ("  [{0}/{1}] {2}" -f $i, $extra.Count, $e.name)
  $obj = [ordered]@{ key = "pc:" + (NormN $e.name); name = $e.name; source = $e.where; steam = 0; genres = @(); coverUrl = $null; image = $null; launch = $e.path }
  try {
    $r = Invoke-RestMethod -UseBasicParsing -TimeoutSec 10 ("https://store.steampowered.com/api/storesearch/?term=" + [uri]::EscapeDataString($e.name) + "&cc=us&l=english")
    $want = NormN $e.name
    $hit = $r.items | Where-Object { $_.type -eq 'app' } | Where-Object {
      $h = NormN $_.name
      $h -eq $want -or (($h.StartsWith($want) -or $want.StartsWith($h)) -and [Math]::Min($h.Length, $want.Length) / [Math]::Max($h.Length, $want.Length) -ge 0.6)
    } | Select-Object -First 1
    if ($hit) {
      $obj.steam = [int]$hit.id
      $info = Get-SteamInfo $hit.id
      $obj.genres = $info.genres; $obj.coverUrl = $info.cover
      $img = Get-LocalCover $hit.id
      if ($img) { $obj.image = 'data:image/jpeg;base64,' + [Convert]::ToBase64String($img) }
    }
  } catch {}
  [void]$games.Add($obj)
  Start-Sleep -Milliseconds 300
}

# ---------- Достижения скачанных (не из магазина) версий игр ----------
# Такие версии хранят полученные достижения в своих файлах. Читаем — ничего не меняем.
function Count-Ini($file) {
  $got = @(); $sec = $null
  foreach ($line in (Get-Content -LiteralPath $file -Encoding UTF8)) {
    if ($line -match '^\s*\[(.+?)\]') { $sec = $Matches[1]; continue }
    if ($sec -and $sec -notmatch '(?i)^(steamachievements|stats|achievements)$' -and $line -match '(?i)^\s*(achieved|unlocked|state|haveachieved)\s*=\s*(1|true)\s*$') { $got += $sec }
  }
  # формат «[Achievements] NAME=1» (часть эмуляторов)
  if (-not $got.Count) {
    $in = $false
    foreach ($line in (Get-Content -LiteralPath $file -Encoding UTF8)) {
      if ($line -match '^\s*\[(.+?)\]') { $in = ($Matches[1] -match '(?i)achievements'); continue }
      if ($in -and $line -match '^\s*([^=;#]+?)\s*=\s*(1|true)\s*$') { $got += $Matches[1] }
    }
  }
  return @($got | Select-Object -Unique)
}
function Count-Json($file) {
  try { $j = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return @() }
  $got = @()
  if ($j -is [array]) { foreach ($a in $j) { if ($a.achieved -or $a.earned) { $got += $a.name } } }
  else { foreach ($pr in $j.PSObject.Properties) { $v = $pr.Value; if ($v.earned -or $v.achieved -or $v.unlocked) { $got += $pr.Name } } }
  return @($got | Select-Object -Unique)
}
$roots = @(
  @{ dir = Join-Path $env:APPDATA 'Goldberg SteamEmu Saves'; file = 'achievements.json' },
  @{ dir = Join-Path $env:APPDATA 'GSE Saves'; file = 'achievements.json' },
  @{ dir = Join-Path $env:PUBLIC 'Documents\Steam\CODEX'; file = 'achievements.ini' },
  @{ dir = Join-Path $env:PUBLIC 'Documents\Steam\RUNE'; file = 'achievements.ini' },
  @{ dir = Join-Path $env:APPDATA 'Steam\CODEX'; file = 'achievements.ini' },
  @{ dir = Join-Path $env:APPDATA 'EMPRESS'; file = 'remote\*\achievements.json' },
  @{ dir = Join-Path $env:PUBLIC 'Documents\EMPRESS'; file = 'remote\*\achievements.json' },
  @{ dir = Join-Path $env:PUBLIC 'Documents\OnlineFix'; file = 'Stats\Achievements.ini' },
  @{ dir = Join-Path $env:LOCALAPPDATA 'SKIDROW'; file = 'SteamEmu\UserStats\achiev.ini' },
  @{ dir = Join-Path $env:ProgramData 'Steam\*\*'; file = 'stats\achievements.ini' }
)
$local = @{}
foreach ($r in $roots) {
  foreach ($d in (Get-ChildItem -Path $r.dir -Directory)) {
    if ($d.Name -notmatch '^\d+$') { continue }
    foreach ($f in (Get-ChildItem -Path (Join-Path $d.FullName $r.file) -File)) {
      $names = if ($f.Extension -eq '.json') { Count-Json $f.FullName } else { Count-Ini $f.FullName }
      if (-not $local.ContainsKey($d.Name) -or $names.Count -gt $local[$d.Name].Count) { $local[$d.Name] = $names }
    }
  }
}
$n = 0
foreach ($appid in $local.Keys) {
  $names = $local[$appid]
  if (-not $stats.ContainsKey($appid)) { $stats[$appid] = @{} }
  if ($stats[$appid].t) { continue }   # у лицензионной копии уже есть настоящие данные Steam
  $o = $stats[$appid]; $o.a = $names.Count; $o.src = 'local'
  if ($key -match '^[0-9A-Fa-f]{32}$') {
    try {
      $sc = Invoke-RestMethod -UseBasicParsing -TimeoutSec 10 "https://api.steampowered.com/ISteamUserStats/GetSchemaForGame/v2/?key=$key&appid=$appid&l=russian"
      $all = @($sc.game.availableGameStats.achievements)
      if ($all.Count) {
        $o.t = $all.Count
        $set = @{}; foreach ($x in $names) { $set[$x.ToLower()] = 1 }
        $o.list = @($all | Where-Object { $set.ContainsKey($_.name.ToLower()) } | ForEach-Object { @{ n = $_.displayName; i = $_.icon } })
      }
    } catch {}
    Start-Sleep -Milliseconds 200
  }
  $n++
}
Write-Host ("  Достижения скачанных версий: найдено игр — {0}" -f $n)

# ---------- Порты с PS4 (Bloodborne bbport, shadPS4 и т.п.): трофеи из их файлов ----------
function Add-PortTrophies($name, $key, $got, $total, $launch) {
  if ($got -le 0) { return }
  $stats[$key] = @{ a = $got; src = 'port' }; if ($total) { $stats[$key].t = $total }
  $same = $games | Where-Object { (NormN $_.name) -eq (NormN $name) } | Select-Object -First 1
  if ($same) { $same.statKey = $key; if ($launch -and -not $same.launch) { $same.launch = $launch } }
  else { [void]$games.Add([ordered]@{ key = $key; name = $name; source = 'Порт'; steam = 0; genres = @(); coverUrl = $null; image = $null; launch = $launch; statKey = $key }) }
  Write-Host ("  Трофеи порта {0}: {1}" -f $name, $got)
}
# Bloodborne (bbport): user\trophies.txt рядом с Bloodborne.exe или в папке сохранений из настроек лаунчера
$bbDirs = @()
$bbSet = Join-Path $env:APPDATA 'bbport-launcher\settings.json'
if (Test-Path $bbSet) {
  try { $txt = Get-Content $bbSet -Raw -Encoding UTF8; foreach ($m in [regex]::Matches($txt, '"([A-Za-z]:\\\\[^"]+)"')) { $bbDirs += ($m.Groups[1].Value -replace '\\\\', '\') } } catch {}
}
$bbExe = @()
foreach ($drv in (Get-PSDrive -PSProvider FileSystem)) {
  foreach ($d in (Get-ChildItem $drv.Root -Directory -ErrorAction SilentlyContinue)) {
    foreach ($c in @($d.FullName) + @(Get-ChildItem $d.FullName -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })) {
      if (Test-Path (Join-Path $c 'bbport.ini')) { $bbExe += $c }
      foreach ($c2 in @(Get-ChildItem $c -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '(?i)bbport' } | ForEach-Object { $_.FullName })) { if (Test-Path (Join-Path $c2 'bbport.ini')) { $bbExe += $c2 } }
    }
  }
}
$bbExe = $bbExe | Select-Object -Unique
foreach ($b in $bbExe) { $bbDirs += (Join-Path $b 'user') }
$best = 0; $bbLaunch = $null
foreach ($d in ($bbDirs | Select-Object -Unique)) {
  $t = Join-Path $d 'trophies.txt'
  if (-not (Test-Path -LiteralPath $t)) { $t2 = Get-ChildItem -LiteralPath $d -Filter 'trophies.txt' -Recurse -Depth 2 -File -ErrorAction SilentlyContinue | Select-Object -First 1; if ($t2) { $t = $t2.FullName } else { continue } }
  $lines = @(Get-Content -LiteralPath $t -Encoding UTF8 | Where-Object { $_.Trim() -and $_ -notmatch '^\s*[#;]' })
  if ($lines.Count -gt $best) { $best = $lines.Count }
}
foreach ($b in $bbExe) { $pl = Join-Path $b 'Play Bloodborne.exe'; if (Test-Path $pl) { $bbLaunch = $pl; break } }
Add-PortTrophies 'Bloodborne' 'port:bloodborne' $best 0 $bbLaunch

# shadPS4 и похожие: файлы TROP*.XML со статусом unlockstate
$tropRoots = @((Join-Path $env:APPDATA 'shadPS4')) + @($bbExe)
foreach ($r in $tropRoots) {
  foreach ($x in (Get-ChildItem -LiteralPath $r -Recurse -Filter 'TROP*.XML' -File -ErrorAction SilentlyContinue)) {
    try {
      $xml = [xml](Get-Content -LiteralPath $x.FullName -Raw -Encoding UTF8)
      $all = @($xml.SelectNodes('//trophy')); if (-not $all.Count) { continue }
      $got = @($all | Where-Object { $_.unlockstate -eq 'true' }).Count
      $title = $xml.SelectSingleNode('//title-name'); $nm = if ($title) { $title.InnerText } else { $x.Directory.Parent.Name }
      Add-PortTrophies $nm ("port:" + (NormN $nm)) $got $all.Count $null
    } catch {}
  }
}

# ---------- RetroAchievements (эмуляторы: DuckStation, PCSX2, RetroArch и др.) ----------
$ra = Get-RAKey
if ($ra) {
  try {
    $u = [uri]::EscapeDataString($ra.user)
    $r = Invoke-RestMethod -UseBasicParsing -TimeoutSec 20 "https://retroachievements.org/API/API_GetUserCompletionProgress.php?u=$u&y=$($ra.key)&c=500"
    $n = 0
    foreach ($g in @($r.Results)) {
      if (-not $g.GameID) { continue }
      $id = "ra:$($g.GameID)"
      $stats[$id] = @{ a = [int]$g.NumAwarded; t = [int]$g.MaxPossible; src = 'ra' }
      if ($g.MostRecentAwardedDate) { try { $stats[$id].l = ([datetime]$g.MostRecentAwardedDate).ToString('yyyy-MM-ddTHH:mm:ss') } catch {} }
      $title = ($g.Title -replace '\s*\|.*$', '').Trim()
      $cover = $null
      try {
        $gi = Invoke-RestMethod -UseBasicParsing -TimeoutSec 10 "https://retroachievements.org/API/API_GetGame.php?i=$($g.GameID)&y=$($ra.key)"
        if ($gi.ImageBoxArt) { $cover = "https://media.retroachievements.org" + $gi.ImageBoxArt }
      } catch {}
      if (-not $cover -and $g.ImageIcon) { $cover = "https://media.retroachievements.org" + $g.ImageIcon }
      [void]$games.Add([ordered]@{ key = $id; name = $title; source = "RetroAchievements · $($g.ConsoleName)"; steam = 0; ra = [int]$g.GameID; genres = @(); coverUrl = $cover; image = $null })
      $n++
      Start-Sleep -Milliseconds 250
    }
    Write-Host ("  RetroAchievements: игр с достижениями — {0}" -f $n)
  } catch { Write-Host '  RetroAchievements: не удалось получить данные' -ForegroundColor Red }
}

# ---------- v17.9: значки магазинов для плиток — из установленных лаунчеров (data\storeicons\*.png) ----------
try { Add-Type -AssemblyName System.Drawing } catch {}
$icDir = Join-Path $root 'data\storeicons'
try { New-Item -ItemType Directory -Force -Path $icDir | Out-Null } catch {}
function Ic-Paths($bases, $rel) { foreach ($b in $bases) { if ($b) { try { Join-Path $b $rel } catch {} } } }
$icSrc = [ordered]@{
  steam = @(Ic-Paths @($steam) 'steam.exe')
  epic  = @((Ic-Paths @($env:LOCALAPPDATA) 'Epic Games\Launcher\EpicGamesLauncher.exe') + (Ic-Paths @(${env:ProgramFiles(x86)}, $env:ProgramFiles) 'Epic Games\Launcher\Portal\Binaries\Win64\EpicGamesLauncher.exe') + (Ic-Paths @(${env:ProgramFiles(x86)}) 'Epic Games\Launcher\Portal\Binaries\Win32\EpicGamesLauncher.exe'))
  gog   = @(Ic-Paths @(${env:ProgramFiles(x86)}, $env:ProgramFiles) 'GOG Galaxy\GalaxyClient.exe')
}
foreach ($k in @($icSrc.Keys)) {
  try {
    if ($k -eq 'epic' -and -not $epicOn) { continue }   # Epic — только если подключён
    $png = Join-Path $icDir "$k.png"
    if (Test-Path $png) { continue }
    $exe = @($icSrc[$k]) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    if (-not $exe) { continue }
    $ic = [System.Drawing.Icon]::ExtractAssociatedIcon($exe)
    if ($ic) { $bmp = $ic.ToBitmap(); $bmp.Save($png, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose(); $ic.Dispose() }
  } catch {}
}

# ---------- запись ----------
$json = ConvertTo-Json -InputObject ([ordered]@{ scanned = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss'); games = @($games); stats = $stats }) -Depth 6 -Compress
$text = "// Игры, найденные на компьютере $(Get-Date -Format 'yyyy-MM-dd HH:mm'). Создаётся программой «Найти игры на ПК».`nwindow.PC_GAMES = $json;`n"
[IO.File]::WriteAllText($out, $text, (New-Object System.Text.UTF8Encoding $false))
Write-Host ''
Write-Host ("  Готово! Всего игр: {0}. Сейчас откроется Игротека — там нажмите «Добавить» в окне импорта." -f $games.Count) -ForegroundColor Green
if (-not $Silent) {
  Start-Sleep -Seconds 2
  Start-Process (Join-Path $root 'Igroteka.bat')
}
