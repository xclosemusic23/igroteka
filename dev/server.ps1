# Игротека — мини-сервер. Хранит данные в папке data, запускает игры и сканирование.
# Слушает только этот компьютер (127.0.0.1), снаружи к нему подключиться нельзя.
param([switch]$Debug, [switch]$NoWindow, [int]$OwnerPid = 0)
$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
$root   = Split-Path -Parent $PSScriptRoot
$data   = Join-Path $root 'data'
$covers = Join-Path $data 'covers'
$dbFile = Join-Path $data 'igroteka.json'
$pcFile = Join-Path $data 'pc-games.js'
$log    = Join-Path $data 'server.log'
$prefsFile = Join-Path $data 'prefs.json'   # настройки вида и звуков (v13)
$port   = 17345
New-Item -ItemType Directory -Force -Path $covers | Out-Null
. (Join-Path $PSScriptRoot 'steam-key.ps1')

function Log($m) { try { Add-Content -Path $log -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) -Encoding UTF8 } catch {} ; if ($Debug) { Write-Host $m } }
if ((Test-Path $log) -and (Get-Item $log).Length -gt 1MB) { Remove-Item $log -Force }

function Open-Window {
  if ($NoWindow) { return }   # окно показывает Igroteka.exe
  $url = "http://localhost:$port/"
  try { Start-Process 'msedge' -ArgumentList "--app=$url", '--window-size=1400,900', '--autoplay-policy=no-user-gesture-required' }
  catch { try { Start-Process 'chrome' -ArgumentList "--app=$url", '--window-size=1400,900', '--autoplay-policy=no-user-gesture-required' } catch { Start-Process $url } }
}

# уже запущено? — просто открыть окно
try {
  $c = New-Object Net.Sockets.TcpClient
  $c.Connect('127.0.0.1', $port); $c.Close()
  Open-Window; exit
} catch {}

# ярлык на рабочем столе (один раз)
try {
  $desk = [Environment]::GetFolderPath('Desktop')
  $lnk = Join-Path $desk 'Игротека.lnk'
  if (-not $NoWindow -and -not (Test-Path $lnk) -and -not (Test-Path (Join-Path $root 'installed.flag'))) {
    $sh = New-Object -ComObject WScript.Shell
    $s = $sh.CreateShortcut($lnk)
    $s.TargetPath = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
    $s.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    $s.WorkingDirectory = $root
    $s.IconLocation = (Join-Path $root 'tools\igroteka.ico')
    $s.WindowStyle = 7
    $s.Save()
  }
} catch { Log "shortcut: $_" }

$token = [guid]::NewGuid().ToString('N')
$types = @{ '.html'='text/html; charset=utf-8'; '.js'='text/javascript; charset=utf-8'; '.css'='text/css; charset=utf-8'; '.json'='application/json; charset=utf-8';
            '.png'='image/png'; '.jpg'='image/jpeg'; '.jpeg'='image/jpeg'; '.webp'='image/webp'; '.gif'='image/gif'; '.bmp'='image/bmp'; '.avif'='image/avif'; '.ico'='image/x-icon'; '.svg'='image/svg+xml' }
$utf8 = New-Object System.Text.UTF8Encoding $false
$script:scanProc = $null
$ptFile = Join-Path $data 'playtime.json'
$script:sessions = @{}          # key "профиль:игра" -> @{ dir; start; seen; name }
$script:lastPoll = Get-Date
function Load-Playtime { if (Test-Path $ptFile) { try { return (Get-Content $ptFile -Raw -Encoding UTF8 | ConvertFrom-Json) } catch {} } ; return (New-Object PSObject) }
function Add-Playtime($key, [double]$minutes) {
  $pt = Load-Playtime
  $cur = $pt.$key
  $total = [double]0; if ($cur) { $total = [double]$cur.m }
  $val = [pscustomobject]@{ m = [Math]::Round($total + $minutes, 1); last = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss') }
  $pt | Add-Member -NotePropertyName $key -NotePropertyValue $val -Force
  Write-Atomic $ptFile ($utf8.GetBytes((ConvertTo-Json $pt -Depth 4 -Compress)))
  Log ("playtime {0}: +{1:N1} мин" -f $key, $minutes)
}
# следим за процессами из папки игры: пока хоть один работает — игра идёт
# программы, которые точно не игра — их не «запоминаем» как процесс игры
$script:notGame = '^(msedge|chrome|firefox|opera|browser|explorer|discord|steam|steamwebhelper|telegram|applicationframehost|systemsettings|textinputhost|shellexperiencehost|searchhost|startmenuexperiencehost|powershell|pwsh|conhost|windowsterminal|cmd|code|unity|unity hub|ableton.*|notepad|taskmgr|epicgameslauncher|galaxyclient|ubisoftconnect|eadesktop|nvcontainer|nvidia.*|obs64|lockapp)$'
function Snap-Pids { $h = New-Object 'System.Collections.Generic.HashSet[int]'; foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) { [void]$h.Add($p.Id) }; return ,$h }
function Poll-Sessions {
  if ($script:sessions.Count -eq 0) { return }
  $procs = @(Get-Process -ErrorAction SilentlyContinue | ForEach-Object { $pp = $null; try { $pp = $_.Path } catch {}; if ($pp) { [pscustomobject]@{ Id = $_.Id; Path = $pp; Win = ($_.MainWindowHandle -ne [IntPtr]::Zero); Name = $_.ProcessName } } })
  $winDir = $env:windir
  foreach ($k in @($script:sessions.Keys)) {
    $x = $script:sessions[$k]
    if ($x.steam) { $script:sessions.Remove($k); continue }
    if (-not $x.dirs) { $x.dirs = @($x.dir) }
    # первые 10 минут «запоминаем» новые окна, открывшиеся после запуска (лаунчер → настоящая игра в другой папке)
    if ($x.snap -and ((Get-Date) - $x.start).TotalMinutes -lt 10) {
      foreach ($p in $procs) {
        if (-not $p.Win -or $x.snap.Contains($p.Id)) { continue }
        if ($p.Path.StartsWith($winDir, [StringComparison]::OrdinalIgnoreCase) -or $p.Name -match $script:notGame) { continue }
        $d = (Split-Path -Parent $p.Path).TrimEnd('\') + '\'
        if (-not ($x.dirs | Where-Object { $d.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) })) { $x.dirs += $d; Log "session ${k}: игра в $d" }
      }
    }
    $learned = $x.dirs.Count -gt 1
    # если игра нашлась в другой папке — сам лаунчер считается «игрой», только пока у него открыто окно (в трее — уже нет)
    $alive = $procs | Where-Object { $pp = $_.Path; $i = 0; $hit = $false
      foreach ($d in $x.dirs) { if ($pp.StartsWith($d, [StringComparison]::OrdinalIgnoreCase)) { if ($i -gt 0 -or -not $learned -or $_.Win) { $hit = $true } }; $i++ }
      $hit } | Select-Object -First 1
    if ($alive) { $x.seen = Get-Date; $x.up = $true }
    elseif (-not $x.up) {
      # игра ещё не появилась (Steam запускается/обновляется) — ждём до 3 минут, потом перестаём следить
      if (((Get-Date) - $x.start).TotalSeconds -gt 180) { $script:sessions.Remove($k) }
    }
    elseif (((Get-Date) - $x.seen).TotalSeconds -gt 12) {
      $min = ((($x.seen) - $x.start).TotalMinutes)
      $script:sessions.Remove($k)
      if ($min -ge 1) { Add-Playtime $k $min }
    }
  }
}
# папка установленной Steam-игры по её номеру (appid) — чтобы следить, запущена ли она
function Get-SteamGameDir($appid) {
  try {
    $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
    if (-not $steam) { $steam = (Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam' -ErrorAction SilentlyContinue).InstallPath }
    if (-not $steam) { $steam = "${env:ProgramFiles(x86)}\Steam" }
    $steam = $steam -replace '/', '\'
    $libs = @($steam)
    $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
    if (Test-Path $vdf) { foreach ($m in [regex]::Matches((Get-Content $vdf -Raw -Encoding UTF8), '"path"\s+"([^"]+)"')) { $libs += ($m.Groups[1].Value -replace '\\\\', '\') } }
    foreach ($lib in ($libs | Select-Object -Unique)) {
      $acf = Join-Path $lib ("steamapps\appmanifest_{0}.acf" -f $appid)
      if (Test-Path -LiteralPath $acf) {
        $dirName = [regex]::Match((Get-Content -LiteralPath $acf -Raw -Encoding UTF8), '"installdir"\s+"([^"]+)"').Groups[1].Value
        if ($dirName) { $d = Join-Path $lib ("steamapps\common\" + $dirName); if (Test-Path -LiteralPath $d) { return ($d.TrimEnd('\') + '\') } }
      }
    }
  } catch { Log "steam dir: $_" }
  return $null
}
function Resolve-GameDir($t) {
  if ($t -match '(?i)\.lnk$') { try { $sc = (New-Object -ComObject WScript.Shell).CreateShortcut($t); if ($sc.TargetPath -match '(?i)\.exe$') { $t = $sc.TargetPath } } catch {} }
  if ($t -match '(?i)\.exe$') {
    $d = Split-Path -Parent $t
    # если exe лежит в подпапке вроде bin\x64 — следим за всей папкой игры
    if ((Split-Path -Leaf $d) -match '(?i)^(bin|binaries|win64|x64|win32|x86|game)$') { $d = Split-Path -Parent $d }
    if ((Split-Path -Leaf $d) -match '(?i)^(bin|binaries|win64|x64)$') { $d = Split-Path -Parent $d }
    return ($d.TrimEnd('\') + '\')
  }
  return $null
}
$script:lastPing = Get-Date
$script:everPinged = $false

function Send($stream, [string]$status, [string]$ctype, [byte[]]$body, [hashtable]$extra = @{}) {
  if ($null -eq $body) { $body = [byte[]]@() }
  $h = "HTTP/1.1 $status`r`nContent-Type: $ctype`r`nContent-Length: $($body.Length)`r`nConnection: close`r`nCache-Control: no-store`r`nX-Content-Type-Options: nosniff`r`n"
  foreach ($k in $extra.Keys) { $h += "${k}: $($extra[$k])`r`n" }
  $hb = [Text.Encoding]::ASCII.GetBytes($h + "`r`n")
  $stream.Write($hb, 0, $hb.Length)
  if ($body.Length) { $stream.Write($body, 0, $body.Length) }
  $stream.Flush()
}
function SendText($stream, $status, $text, $ctype = 'text/plain; charset=utf-8', $extra = @{}) { Send $stream $status $ctype ($utf8.GetBytes([string]$text)) $extra }
function SendJson($stream, $obj, $extra = @{}) { SendText $stream '200 OK' (ConvertTo-Json -InputObject $obj -Depth 8 -Compress) 'application/json; charset=utf-8' $extra }

function Read-Request($client) {
  $s = $client.GetStream(); $s.ReadTimeout = 4000
  $buf = New-Object byte[] 65536
  $ms = New-Object IO.MemoryStream
  $hEnd = -1
  while ($hEnd -lt 0) {
    $n = $s.Read($buf, 0, $buf.Length)
    if ($n -le 0) { return $null }
    $ms.Write($buf, 0, $n)
    $txt = [Text.Encoding]::ASCII.GetString($ms.GetBuffer(), 0, [int]$ms.Length)
    $hEnd = $txt.IndexOf("`r`n`r`n")
    if ($hEnd -lt 0 -and $ms.Length -gt 65536) { return $null }
  }
  $head = $txt.Substring(0, $hEnd)
  $lines = $head -split "`r`n"
  $first = $lines[0] -split ' '
  $hdr = @{}
  foreach ($l in ($lines | Select-Object -Skip 1)) { $i = $l.IndexOf(':'); if ($i -gt 0) { $hdr[$l.Substring(0, $i).Trim().ToLower()] = $l.Substring($i + 1).Trim() } }
  $len = 0; if ($hdr['content-length']) { $len = [int]$hdr['content-length'] }
  if ($len -gt 60MB) { return $null }
  $body = New-Object byte[] $len
  $have = [int]$ms.Length - ($hEnd + 4)
  if ($have -gt 0) { [Array]::Copy($ms.GetBuffer(), $hEnd + 4, $body, 0, [Math]::Min($have, $len)) }
  $got = [Math]::Min($have, $len)
  while ($got -lt $len) {
    $n = $s.Read($body, $got, $len - $got)
    if ($n -le 0) { break }
    $got += $n
  }
  if ($got -lt $len) { return $null }   # v17.9: соединение оборвалось посреди данных — не принимаем обрезанное (иначе мог записаться битый список)
  $url = $first[1]; $q = @{}
  $qi = $url.IndexOf('?')
  $path = if ($qi -ge 0) { $url.Substring(0, $qi) } else { $url }
  if ($qi -ge 0) { foreach ($p in $url.Substring($qi + 1) -split '&') { $kv = $p -split '=', 2; if ($kv.Length -eq 2) { $q[$kv[0]] = [Uri]::UnescapeDataString($kv[1].Replace('+', ' ')) } } }
  return @{ method = $first[0]; path = [Uri]::UnescapeDataString($path); query = $q; headers = $hdr; body = $body; stream = $s }
}

$sbRoot = Join-Path $data 'savebackups'
function Dir-Size($d) { try { return [long](Get-ChildItem -LiteralPath $d -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } catch { return 0 } }
function Backup-Saves($key, $dir, $why) {
  if (-not $dir -or -not (Test-Path -LiteralPath $dir -PathType Container)) { return $null }
  $size = Dir-Size $dir
  if ($size -gt 2GB) { Log "saves too big ($size): $dir"; return $null }
  $gdir = Join-Path $sbRoot (Safe-Name $key)
  $snap = Join-Path $gdir ((Get-Date -Format 'yyyy-MM-dd_HH-mm-ss') + $(if ($why) { "_$why" } else { '' }))
  New-Item -ItemType Directory -Force -Path $snap | Out-Null
  Copy-Item -Path (Join-Path $dir '*') -Destination $snap -Recurse -Force
  Get-ChildItem -LiteralPath $gdir -Directory | Sort-Object Name -Descending | Select-Object -Skip 10 | Remove-Item -Recurse -Force
  Log "saves backup $key -> $snap"
  return $snap
}
function Safe-Name($n) { return (($n -replace '[\\/:*?"<>|]', '_') -replace '\.\.', '_') }

function Write-Atomic($file, [byte[]]$bytes) {
  $tmp = "$file.tmp"
  [IO.File]::WriteAllBytes($tmp, $bytes)
  if (Test-Path $file) {
    try { [IO.File]::Replace($tmp, $file, $null) } catch { Copy-Item $tmp $file -Force; Remove-Item $tmp -Force }   # для флешек/FAT
  } else { [IO.File]::Move($tmp, $file) }
}
function Backup-Db {
  if (-not (Test-Path $dbFile)) { return }
  $bdir = Join-Path $data 'backups'
  New-Item -ItemType Directory -Force -Path $bdir | Out-Null
  $b = Join-Path $bdir ("igroteka-{0}.json" -f (Get-Date -Format 'yyyy-MM-dd'))
  if (-not (Test-Path $b)) {
    Copy-Item $dbFile $b
    Get-ChildItem $bdir -Filter 'igroteka-*.json' | Sort-Object Name -Descending | Select-Object -Skip 14 | Remove-Item -Force
  }
}

# v17.6: копия списка при каждом запуске (последние 10) — data\backups\start
function Backup-Start {
  if (-not (Test-Path $dbFile)) { return }
  $sdir = Join-Path $data 'backups\start'
  New-Item -ItemType Directory -Force -Path $sdir | Out-Null
  Copy-Item $dbFile (Join-Path $sdir ("igroteka-{0}.json" -f (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss')))
  Get-ChildItem $sdir -Filter 'igroteka-*.json' | Sort-Object Name -Descending | Select-Object -Skip 10 | Remove-Item -Force
}
# id всех игр во всех профилях (для защиты от подмены списка)
function Game-Ids([string]$text) {
  $ids = New-Object 'System.Collections.Generic.HashSet[string]'
  try {
    $o = ConvertFrom-Json $text
    if ($o.libs) { foreach ($p in $o.libs.PSObject.Properties) { foreach ($g in @($p.Value.games)) { if ($g.id) { [void]$ids.Add([string]$g.id) } } } }
  } catch {}
  return ,$ids
}
function Db-Info($file) {
  $n = 0; try { $n = (Game-Ids ([IO.File]::ReadAllText($file, $utf8))).Count } catch {}
  $f = Get-Item -LiteralPath $file
  return @{ name = $f.Name; kind = $(if ($f.Name -like '*before*') { 'before' } elseif ($f.DirectoryName -like '*start') { 'start' } else { 'day' }); time = $f.LastWriteTime.ToString('yyyy-MM-dd HH:mm'); games = $n; size = $f.Length }
}

function Handle($req) {
  $st = $req.stream; $m = $req.method; $p = $req.path
  # защита: отвечаем только окну Игротеки на этом компьютере (не чужим сайтам, подменившим адрес)
  $hostHdr = [string]$req.headers['host']
  if ($p -notlike '/api/migrate*' -and $hostHdr -notmatch "^(localhost|127\.0\.0\.1):$port$") { SendText $st '403 Forbidden' 'нет доступа'; return }
  $authed = ($req.headers['x-igroteka'] -eq $token)
  $cors = @{ 'Access-Control-Allow-Origin' = '*' }

  # ---------- перенос из прежней версии (страница tools/migrate.html, открытая как файл) ----------
  if ($p -like '/api/migrate*') {
    if ($m -eq 'OPTIONS') { Send $st '204 No Content' 'text/plain' $null @{ 'Access-Control-Allow-Origin'='*'; 'Access-Control-Allow-Methods'='POST'; 'Access-Control-Allow-Headers'='content-type' }; return }
    if (Test-Path $dbFile) { SendText $st '409 Conflict' 'Данные уже есть' 'text/plain; charset=utf-8' $cors; return }
    if ($p -eq '/api/migrate-cover') {
      $name = Safe-Name $req.query['name']
      $text = $utf8.GetString($req.body)
      $b64 = $text.Substring($text.IndexOf(',') + 1)
      [IO.File]::WriteAllBytes((Join-Path $covers $name), [Convert]::FromBase64String($b64))
      SendJson $st @{ path = "data/covers/$name" } $cors; return
    }
    if ($p -eq '/api/migrate') {
      $text = $utf8.GetString($req.body)
      $null = ConvertFrom-Json $text   # проверка, что это JSON
      Write-Atomic $dbFile $req.body
      Log 'migrate: ok'
      SendJson $st @{ ok = $true } $cors; return
    }
  }

  # ---------- API (только из окна Игротеки — с секретным токеном) ----------
  if ($p.StartsWith('/api/')) {
    if (-not $authed) { SendText $st '403 Forbidden' 'нет доступа'; return }
    $script:lastPing = Get-Date; $script:everPinged = $true
    switch ($p) {
      '/api/stop' {
        $j = ConvertFrom-Json ($utf8.GetString($req.body)); $k = [string]$j.key
        if ($k -and $script:sessions.ContainsKey($k)) { $x = $script:sessions[$k]; $script:sessions.Remove($k)
          if ($x.up) { $min = ((Get-Date) - $x.start).TotalMinutes; if ($min -ge 1) { Add-Playtime $k $min } }
          Log "stop $k (вручную)" }
        SendJson $st @{ ok = $true }; return
      }
      '/api/prefs' {
        $text = $utf8.GetString($req.body)
        $null = ConvertFrom-Json $text   # проверка, что это JSON
        Write-Atomic $prefsFile $req.body
        SendJson $st @{ ok = $true }; return
      }
      '/api/errlog' {
        # v17.9: журнал ошибок окна Игротеки — data\errors.log (до 512 КБ, потом errors-old.log)
        $ef = Join-Path $data 'errors.log'
        if ($m -eq 'GET') {
          if (Test-Path $ef) { $lines = @(Get-Content -LiteralPath $ef -Encoding UTF8 -Tail 300); SendText $st '200 OK' ($lines -join "`r`n") } else { SendText $st '200 OK' '' }
          return
        }
        if ($req.body.Length -gt 65536) { SendText $st '413 Payload Too Large' 'много'; return }
        $items = ConvertFrom-Json ($utf8.GetString($req.body))   # без @(): в PowerShell 5.1 массив иначе станет одним элементом
        if ((Test-Path $ef) -and ((Get-Item -LiteralPath $ef).Length -gt 524288)) { Move-Item -LiteralPath $ef (Join-Path $data 'errors-old.log') -Force }
        $out = foreach ($x in $items) { ("{0}  v{1}  [{2}] {3}  (вид: {4}, тема: {5}, список готов: {6})  {7}" -f $x.t, $x.v, $x.kind, $x.msg, $x.view, $x.skin, $x.ready, $x.stack) -replace "[\r\n]+", ' ' }
        if ($out) { Add-Content -LiteralPath $ef -Value $out -Encoding UTF8 }
        SendJson $st @{ ok = $true }; return
      }
      '/api/ping' { SendJson $st @{ ok = $true; playing = @($script:sessions.Keys); starting = @($script:sessions.Keys | Where-Object { -not $script:sessions[$_].up }) }; return }
      '/api/playtime' { if (Test-Path $ptFile) { Send $st '200 OK' 'application/json; charset=utf-8' ([IO.File]::ReadAllBytes($ptFile)) } else { SendText $st '200 OK' '{}' 'application/json; charset=utf-8' }; return }
      '/api/data' {
        if ($m -eq 'GET') {
          if (Test-Path $dbFile) { Send $st '200 OK' 'application/json; charset=utf-8' ([IO.File]::ReadAllBytes($dbFile)) } else { SendText $st '200 OK' 'null' 'application/json; charset=utf-8' }
        } else {
          $text = $utf8.GetString($req.body)
          if (-not $text.StartsWith('{')) { SendText $st '400 Bad Request' 'плохие данные'; return }
          # v17.6: защита — если из старого списка пропала большая часть игр (подмена/пустой список), спросить пользователя
          if ((Test-Path $dbFile) -and ($req.headers['x-igroteka-force'] -ne '1')) {
            $old = Game-Ids ([IO.File]::ReadAllText($dbFile, $utf8))
            if ($old.Count -ge 20) {
              $new = Game-Ids $text; $kept = 0; foreach ($id in $old) { if ($new.Contains($id)) { $kept++ } }
              if ($kept -lt [math]::Ceiling($old.Count * 0.6)) {
                Log ("save blocked: kept $kept of " + $old.Count + ", new " + $new.Count)
                Send $st '409 Conflict' 'application/json; charset=utf-8' ($utf8.GetBytes((ConvertTo-Json @{ shrink = $true; old = $old.Count; kept = $kept; new = $new.Count } -Compress))); return
              }
            }
          }
          Backup-Db
          Write-Atomic $dbFile $req.body
          SendJson $st @{ ok = $true }
        }
        return
      }
      '/api/cover' {
        $name = Safe-Name $req.query['name']
        if ($name -notmatch '\.(png|jpe?g|webp|gif|bmp|avif)$') { SendText $st '400 Bad Request' 'не картинка'; return }
        [IO.File]::WriteAllBytes((Join-Path $covers $name), $req.body)
        SendJson $st @{ path = "data/covers/$name" }; return
      }
      '/api/cover-delete' {
        $f = Join-Path $covers (Safe-Name $req.query['name'])
        if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force }
        SendJson $st @{ ok = $true }; return
      }
      '/api/pcgames' {
        if (Test-Path $pcFile) {
          $t = [IO.File]::ReadAllText($pcFile, $utf8)
          $a = $t.IndexOf('='); $b = $t.LastIndexOf(';')
          if ($a -gt 0 -and $b -gt $a) { SendText $st '200 OK' $t.Substring($a + 1, $b - $a - 1).Trim() 'application/json; charset=utf-8'; return }
        }
        SendText $st '200 OK' 'null' 'application/json; charset=utf-8'; return
      }
      '/api/launch' {
        $j = ConvertFrom-Json ($utf8.GetString($req.body))
        if ($j.steam -and $j.saveDir) { try { $null = Backup-Saves ([string]$j.key) ([string]$j.saveDir) '' } catch { Log "backup: $_" } }
        $sid = 0; if ($j.steam) { $sid = [int]$j.steam } elseif ([string]$j.path -match '^steam://(?:rungameid|run)/(\d+)') { $sid = [int]$Matches[1] }
        if ($sid) {
          Start-Process ("steam://rungameid/{0}" -f $sid)
          $gdir = Get-SteamGameDir $sid
          if ($gdir -and $j.key) { $script:sessions[[string]$j.key] = @{ dir = $gdir; dirs = @($gdir); start = Get-Date; seen = Get-Date; up = $false; snap = (Snap-Pids) } }
          Log "launch steam $sid (слежу: $gdir)"; SendJson $st @{ ok = $true; tracking = [bool]$gdir }; return
        }
        $t = [string]$j.path
        if ($t -match '^(steam|com\.epicgames\.launcher|goggalaxy|uplay|origin2?)://') { Start-Process $t; SendJson $st @{ ok = $true }; return }
        if ($t -match '^shell:AppsFolder\\') { Start-Process 'explorer.exe' -ArgumentList $t; SendJson $st @{ ok = $true }; return }
        if (-not (Test-Path -LiteralPath $t)) { SendText $st '404 Not Found' 'файл игры не найден — проверьте путь в окне игры'; return }
        if ($t -notmatch '(?i)\.(exe|lnk|url|bat|cmd)$') { SendText $st '400 Bad Request' 'это не программа'; return }
        if ($j.saveDir) { try { $null = Backup-Saves ([string]$j.key) ([string]$j.saveDir) '' } catch { Log "backup: $_" } }
        $snap = Snap-Pids
        Start-Process -FilePath $t -WorkingDirectory (Split-Path -Parent $t)
        $gdir = Resolve-GameDir $t
        if ($gdir -and $j.key) { $script:sessions[[string]$j.key] = @{ dir = $gdir; dirs = @($gdir); start = Get-Date; seen = Get-Date; up = $false; snap = $snap } }
        Log "launch $t (слежу: $gdir)"; SendJson $st @{ ok = $true; tracking = [bool]$gdir }; return
      }
      '/api/pick-file' {
        Add-Type -AssemblyName System.Windows.Forms
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Title = 'Игротека — выберите файл запуска игры'
        $dlg.Filter = 'Игры и ярлыки (*.exe;*.lnk;*.url)|*.exe;*.lnk;*.url|Все файлы (*.*)|*.*'
        $owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false }
        $res = $dlg.ShowDialog($owner); $owner.Dispose()
        if ($res -eq 'OK') { SendJson $st @{ path = $dlg.FileName } } else { SendJson $st @{ path = $null } }
        return
      }
      '/api/scan' {
        if ($script:scanProc -and -not $script:scanProc.HasExited) { SendJson $st @{ ok = $true; running = $true }; return }
        $scan = Join-Path $PSScriptRoot 'scan-games.ps1'
        $script:scanProc = Start-Process 'powershell.exe' -ArgumentList '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', "`"$scan`"", '-Silent' -WindowStyle Hidden -PassThru
        Log 'scan started'; SendJson $st @{ ok = $true }; return
      }
      '/api/battery' {
        # v17.8: заряд Bluetooth-устройств; опрос Windows — отдельным процессом, чтобы сервер не подвисал
        $bf = Join-Path $data 'battery.json'
        $old = -not (Test-Path $bf) -or (((Get-Date) - (Get-Item $bf).LastWriteTime).TotalSeconds -gt 50)
        if ($old -and -not ($script:batProc -and -not $script:batProc.HasExited)) {
          $bs = Join-Path $PSScriptRoot 'battery.ps1'
          if (Test-Path $bs) { $script:batProc = Start-Process 'powershell.exe' -ArgumentList '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', "`"$bs`"" -WindowStyle Hidden -PassThru }
        }
        if (Test-Path $bf) { Send $st '200 OK' 'application/json; charset=utf-8' ([IO.File]::ReadAllBytes($bf)) } else { SendText $st '200 OK' '{"devices":[],"pending":true}' 'application/json; charset=utf-8' }
        return
      }
      '/api/scan-status' {
        $running = [bool]($script:scanProc -and -not $script:scanProc.HasExited)
        $ra = Get-RAKey
        SendJson $st @{ running = $running; hasKey = [bool](Get-SteamKey); keySkipped = (Test-SteamKeySkipped); raUser = $(if ($ra) { $ra.user } else { $null }) }; return
      }
      '/api/steamkey' {
        $j = ConvertFrom-Json ($utf8.GetString($req.body))
        Set-SteamKey ([string]$j.key)
        SendJson $st @{ ok = $true; hasKey = [bool](Get-SteamKey) }; return
      }
      '/api/rakey' {
        $j = ConvertFrom-Json ($utf8.GetString($req.body))
        Set-RAKey ([string]$j.user) ([string]$j.key)
        $ra = Get-RAKey
        if ($ra) {   # проверим, что логин и ключ подходят
          try { $null = Invoke-RestMethod -UseBasicParsing -TimeoutSec 10 ("https://retroachievements.org/API/API_GetUserProfile.php?u=" + [uri]::EscapeDataString($ra.user) + "&y=" + $ra.key); SendJson $st @{ ok = $true } }
          catch { Set-RAKey '' ''; SendText $st '400 Bad Request' 'RetroAchievements не принял логин или ключ — проверьте их' }
        } else { SendJson $st @{ ok = $true; removed = $true } }
        return
      }
      '/api/proxy' {
        # только для каталога: магазины и сервисы цен, больше никуда
        $u = [string]$req.query['url']
        if ($u -notmatch '^https://(store-site-backend-static(-ipv4)?\.ak\.epicgames\.com|www\.cheapshark\.com|store\.steampowered\.com)/') { SendText $st '403 Forbidden' 'адрес не разрешён'; return }
        try {
          $rq = [Net.HttpWebRequest]::Create($u)
          $rq.Timeout = 12000; $rq.ReadWriteTimeout = 12000
          $rq.UserAgent = 'Igroteka/1.0'; $rq.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
          $rs = $rq.GetResponse()
          try { $sr = New-Object IO.StreamReader($rs.GetResponseStream(), [Text.Encoding]::UTF8); $body = $sr.ReadToEnd() } finally { $rs.Close() }
          SendText $st '200 OK' $body 'application/json; charset=utf-8'
        } catch { SendText $st '502 Bad Gateway' ('магазин не ответил: ' + $_.Exception.Message) }
        return
      }
      '/api/dbbackups' {
        $files = @()
        foreach ($d in @((Join-Path $data 'backups\start'), (Join-Path $data 'backups'))) { if (Test-Path $d) { $files += @(Get-ChildItem -LiteralPath $d -Filter 'igroteka-*.json' -File) } }
        $list = @($files | Where-Object { $_.Name -notlike '*broken*' } | Sort-Object LastWriteTime -Descending | ForEach-Object { Db-Info $_.FullName })
        SendJson $st @{ list = $list }; return
      }
      '/api/dbrestore' {
        $j = ConvertFrom-Json ($utf8.GetString($req.body))
        $nm = Safe-Name ([string]$j.name)
        $src = @((Join-Path $data "backups\start\$nm"), (Join-Path $data "backups\$nm")) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if (-not $src -or $nm -notmatch '^igroteka-.*\.json$') { SendText $st '404 Not Found' 'копия не найдена'; return }
        $t = [IO.File]::ReadAllText($src, $utf8); if (-not $t.TrimStart([char]0xFEFF).StartsWith('{')) { SendText $st '400 Bad Request' 'копия повреждена'; return }
        if (Test-Path $dbFile) { $sdir = Join-Path $data 'backups\start'; New-Item -ItemType Directory -Force -Path $sdir | Out-Null
          Copy-Item $dbFile (Join-Path $sdir ("igroteka-{0}-before-restore.json" -f (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'))) }
        Write-Atomic $dbFile ([IO.File]::ReadAllBytes($src))
        Log "list restored from $nm"; SendJson $st @{ ok = $true }; return
      }
      '/api/backups' {
        $gdir = Join-Path $sbRoot (Safe-Name $req.query['key'])
        $list = @()
        if (Test-Path $gdir) { $list = @(Get-ChildItem -LiteralPath $gdir -Directory | Sort-Object Name -Descending | ForEach-Object { @{ name = $_.Name; size = (Dir-Size $_.FullName) } }) }
        SendJson $st @{ list = $list }; return
      }
      '/api/backup-now' {
        $j = ConvertFrom-Json ($utf8.GetString($req.body))
        $r = Backup-Saves ([string]$j.key) ([string]$j.dir) 'вручную'
        if ($r) { SendJson $st @{ ok = $true } } else { SendText $st '400 Bad Request' 'папка сохранений не найдена или слишком большая (больше 2 ГБ)' }; return
      }
      '/api/restore' {
        $j = ConvertFrom-Json ($utf8.GetString($req.body))
        $dir = [string]$j.dir; $snap = Join-Path (Join-Path $sbRoot (Safe-Name ([string]$j.key))) (Safe-Name ([string]$j.name))
        if (-not (Test-Path -LiteralPath $snap) -or -not $dir) { SendText $st '404 Not Found' 'копия не найдена'; return }
        if ($script:sessions.ContainsKey([string]$j.key)) { SendText $st '409 Conflict' 'сначала закройте игру'; return }
        $null = Backup-Saves ([string]$j.key) $dir 'перед-восстановлением'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        Get-ChildItem -LiteralPath $dir -Force | Remove-Item -Recurse -Force
        Copy-Item -Path (Join-Path $snap '*') -Destination $dir -Recurse -Force
        Log "saves restored $($j.key) from $snap"; SendJson $st @{ ok = $true }; return
      }
      '/api/guess-saves' {
        $j = ConvertFrom-Json ($utf8.GetString($req.body))
        $want = (([string]$j.title).ToLower() -replace '[^a-zа-я0-9]', '')
        $c = @()
        if ($j.launch -and (Test-Path -LiteralPath ([string]$j.launch))) {
          $gd = Split-Path -Parent ([string]$j.launch)
          foreach ($d in @($gd, (Split-Path -Parent $gd))) { foreach ($n in 'user', 'savedata', 'saves', 'save', 'Saved', 'SaveGames', 'data\user') { $c += (Join-Path $d $n) } }
        }
        $docs = [Environment]::GetFolderPath('MyDocuments')
        foreach ($base in @((Join-Path $docs 'My Games'), $docs, (Join-Path $env:USERPROFILE 'Saved Games'), $env:LOCALAPPDATA, $env:APPDATA, (Join-Path $env:USERPROFILE 'AppData\LocalLow'))) {
          if (-not (Test-Path $base)) { continue }
          foreach ($d in (Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue)) {
            $n = ($d.Name.ToLower() -replace '[^a-zа-я0-9]', '')
            if ($n.Length -ge 4 -and $want.Length -ge 4 -and ($want.Contains($n) -or $n.Contains($want))) { $c += $d.FullName }
            foreach ($d2 in (Get-ChildItem -LiteralPath $d.FullName -Directory -ErrorAction SilentlyContinue)) {
              $n2 = ($d2.Name.ToLower() -replace '[^a-zа-я0-9]', '')
              if ($n2.Length -ge 4 -and $want.Length -ge 4 -and ($want.Contains($n2) -or $n2.Contains($want))) { $c += $d2.FullName }
            }
          }
        }
        SendJson $st @{ list = @($c | Where-Object { Test-Path -LiteralPath $_ -PathType Container } | Select-Object -Unique) }; return
      }
      '/api/pick-folder' {
        Add-Type -AssemblyName System.Windows.Forms
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        $dlg.Description = 'Игротека — выберите папку сохранений игры'
        $owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false }
        $res = $dlg.ShowDialog($owner); $owner.Dispose()
        if ($res -eq 'OK') { SendJson $st @{ path = $dlg.SelectedPath } } else { SendJson $st @{ path = $null } }; return
      }
      # >>> TEST-AURORA (живые обложки SteamGridDB — только тест у Ильи, в выпуск не идёт: вырезает dev/build-release.py)
      '/api/sgdb-key' {
        # v18-тест: ключ SteamGridDB (живые обложки) — хранится только тут, в data\sgdb-key.txt (по http не отдаётся)
        $kf = Join-Path $data 'sgdb-key.txt'
        if ($m -eq 'GET') { SendJson $st @{ has = [bool](Test-Path $kf) }; return }
        $j = ConvertFrom-Json ($utf8.GetString($req.body)); $k = ([string]$j.key).Trim()
        if ($k -and $k -notmatch '^[A-Za-z0-9]{16,64}$') { SendText $st '400 Bad Request' 'ключ не похож на ключ SteamGridDB'; return }
        if ($k) { [IO.File]::WriteAllText($kf, $k) } elseif (Test-Path $kf) { Remove-Item $kf -Force }
        SendJson $st @{ ok = $true }; return
      }
      '/api/sgdb' {
        # живая (анимированная) обложка с SteamGridDB: ищем по Steam-номеру или названию, качаем один раз в data\animcovers
        $kf = Join-Path $data 'sgdb-key.txt'
        if (-not (Test-Path $kf)) { SendJson $st @{ nokey = $true }; return }
        $key = ([IO.File]::ReadAllText($kf)).Trim()
        $appid = [string]$req.query['appid']; $name = [string]$req.query['name']
        if ($appid -notmatch '^\d{1,9}$') { $appid = '' }
        if (-not $appid -and -not $name) { SendText $st '400 Bad Request' 'нет игры'; return }
        $ad = Join-Path $data 'animcovers'; New-Item -ItemType Directory -Force -Path $ad | Out-Null
        $id = if ($appid) { "s$appid" } else { 'n' + ([BitConverter]::ToString([Security.Cryptography.MD5]::Create().ComputeHash($utf8.GetBytes($name.ToLower()))) -replace '-','').Substring(0,16) }
        $have = Get-ChildItem -LiteralPath $ad -Filter "$id.*" -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -ne '.tmp' } | Select-Object -First 1
        if ($have -and $have.Length -gt 15MB) { Remove-Item -LiteralPath $have.FullName -Force; $have = $null }   # слишком тяжёлая — заменим лёгкой
        if ($have) { if ($have.Extension -eq '.none') { SendJson $st @{ none = $true }; return }; SendJson $st @{ file = "data/animcovers/$($have.Name)" }; return }
        $hdr = @{ Authorization = "Bearer $key" }; $api = 'https://www.steamgriddb.com/api/v2'
        try {
          if ($appid) { $gu = "$api/grids/steam/$($appid)?types=animated&dimensions=600x900,342x482,660x930" }
          else {
            $sr = Invoke-RestMethod -Uri ("$api/search/autocomplete/" + [Uri]::EscapeDataString($name)) -Headers $hdr -TimeoutSec 15 -UseBasicParsing
            $gid = @($sr.data)[0].id; if (-not $gid) { [IO.File]::WriteAllText((Join-Path $ad "$id.none"), ''); SendJson $st @{ none = $true }; return }
            $gu = "$api/grids/game/$($gid)?types=animated&dimensions=600x900,342x482,660x930"
          }
          $gr = Invoke-RestMethod -Uri $gu -Headers $hdr -TimeoutSec 15 -UseBasicParsing
          # лёгкие сначала: видео webm, потом webp, потом png; меньший размер; лучшая оценка. Файл больше 12 МБ не берём.
          $rank = { param($x) $m = [string]$x.mime; $(if ($m -match 'webm') { 0 } elseif ($m -match 'webp') { 1 } else { 2 }) }
          $cands = @($gr.data | Where-Object { $_.url -and -not $_.nsfw -and -not $_.humor } | Sort-Object @{Expression={ & $rank $_ }}, @{Expression={ [int]$_.width }}, @{Expression={ [int]$_.score }; Descending=$true})
          $it = $null
          foreach ($c in ($cands | Select-Object -First 6)) {
            if ([string]$c.url -notmatch '^https://[a-z0-9.-]*steamgriddb\.com/') { continue }
            $len = 0; try { $hr = Invoke-WebRequest -Uri ([string]$c.url) -Method Head -TimeoutSec 10 -UseBasicParsing; $len = [long]($hr.Headers['Content-Length'] | Select-Object -First 1) } catch {}
            if ($len -gt 0 -and $len -le 12MB) { $it = $c; break }
          }
          if (-not $it) { [IO.File]::WriteAllText((Join-Path $ad "$id.none"), ''); SendJson $st @{ none = $true }; return }
          $ext = switch -regex ([string]$it.mime) { 'webm' { 'webm' } 'png' { 'png' } default { 'webp' } }
          if ([string]$it.url -notmatch '^https://[a-z0-9.-]*steamgriddb\.com/') { SendJson $st @{ none = $true }; return }
          $tmp = Join-Path $ad "$id.$ext.tmp"
          Invoke-WebRequest -Uri ([string]$it.url) -OutFile $tmp -TimeoutSec 60 -UseBasicParsing
          Move-Item -LiteralPath $tmp (Join-Path $ad "$id.$ext") -Force
          Log "sgdb: $id -> $ext"
          SendJson $st @{ file = "data/animcovers/$id.$ext" }; return
        } catch {
          if ("$_" -match '401|403') { SendJson $st @{ badkey = $true }; return }
          SendText $st '502 Bad Gateway' ("SteamGridDB: " + $_.Exception.Message); return
        }
      }
      # <<< TEST-AURORA
      '/api/img' {
        $u = [string]$req.query['url']
        if ($u -notmatch '^https://([a-z0-9.-]+\.)?(steamstatic\.com|akamaihd\.net|epicgames\.com|retroachievements\.org)/') { SendText $st '403 Forbidden' 'нет'; return }
        try {
          $rq = [Net.HttpWebRequest]::Create($u); $rq.Timeout = 12000; $rq.UserAgent = 'Igroteka/1.0'
          $rs = $rq.GetResponse(); try { $ms2 = New-Object IO.MemoryStream; $rs.GetResponseStream().CopyTo($ms2); $ct2 = $rs.ContentType } finally { $rs.Close() }
          Send $st '200 OK' $ct2 $ms2.ToArray()
        } catch { SendText $st '502 Bad Gateway' 'нет картинки' }
        return
      }
      '/api/update' {
        # скачать новую версию с GitHub и поставить её (Игротека перезапустится сама)
        $j = ConvertFrom-Json ($utf8.GetString($req.body))
        $u = [string]$j.url
        if ($u -notmatch '^https://(raw\.githubusercontent\.com|github\.com)/xclosemusic23/igroteka/[^\s"]+\.zip$') { SendText $st '400 Bad Request' 'неверная ссылка'; return }
        $dir = Join-Path $data 'update'; New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $zip = Join-Path $dir 'igroteka-update.zip'
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -Uri $u -OutFile $zip -UseBasicParsing
        if ((Get-Item $zip).Length -lt 10000) { SendText $st '500 Internal Server Error' 'скачался пустой файл'; return }
        Log "update: скачано $u"
        $upd = Join-Path $PSScriptRoot 'apply-update.ps1'
        Start-Process 'powershell.exe' -ArgumentList '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', "`"$upd`"", '-Zip', "`"$zip`"" -WindowStyle Hidden
        SendJson $st @{ ok = $true }; return
      }
      '/api/open-url' {
        # ссылки открываются в браузере, который выбран в Windows по умолчанию
        $j = ConvertFrom-Json ($utf8.GetString($req.body))
        $u = [string]$j.url
        if ($u -notmatch '^https?://[^\s"]+$') { SendText $st '400 Bad Request' 'неверная ссылка'; return }
        Start-Process $u
        SendJson $st @{ ok = $true }; return
      }
      '/api/open-migrate' {
        $u = ([Uri](Join-Path $PSScriptRoot 'migrate.html')).AbsoluteUri + "#port=$port"
        try { Start-Process 'msedge' -ArgumentList "--app=$u", '--window-size=640,520' } catch { Start-Process $u }
        SendJson $st @{ ok = $true }; return
      }
    }
    SendText $st '404 Not Found' 'нет такого'; return
  }

  # ---------- файлы программы ----------
  if ($m -ne 'GET') { SendText $st '405 Method Not Allowed' 'нет'; return }
  $rel = if ($p -eq '/') { 'index.html' } else { $p.TrimStart('/') }
  $full = [IO.Path]::GetFullPath((Join-Path $root ($rel -replace '/', '\')))
  if (-not $full.StartsWith($root.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $full -PathType Leaf)) { SendText $st '404 Not Found' 'не найдено'; return }
  $rel = $full.Substring($root.TrimEnd('\').Length + 1).Replace('\', '/')
  if ($rel -match '(?i)^(tools/|data/savebackups|data/(igroteka\.json|prefs\.json|pc-games\.js|playtime\.json|battery\.json|sgdb-key\.txt|backups/|server\.log|errors(-old)?\.log|.*\.tmp$))') { SendText $st '403 Forbidden' 'нет доступа'; return }
  $ext = [IO.Path]::GetExtension($full).ToLower()
  $ct = $types[$ext]; if (-not $ct) { $ct = 'application/octet-stream' }
  if ($rel -eq 'index.html' -or $rel -eq 'prefs-export.html') {
    $prefs = 'null'
    if (Test-Path $prefsFile) { try { $prefs = [IO.File]::ReadAllText($prefsFile, $utf8); $null = ConvertFrom-Json $prefs; if (-not $prefs.Trim()) { $prefs = 'null' } } catch { $prefs = 'null' } }
    $html = [IO.File]::ReadAllText($full, $utf8).Replace('__IGROTEKA_TOKEN__', $token).Replace('__IGROTEKA_PREFS__', $prefs)
    SendText $st '200 OK' $html $ct
  } else {
    Send $st '200 OK' $ct ([IO.File]::ReadAllBytes($full))
  }
}

# ---------- запуск ----------
$listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $port)
try { $listener.Start() } catch { Log "не удалось занять порт $port : $_"; Open-Window; exit }
Log ("server started" + $(if ($NoWindow) { " (окно: Igroteka.exe)" } else { "" }))
try { Backup-Start } catch { Log "start backup failed: $_" }
Open-Window
$started = Get-Date
$conns = New-Object System.Collections.ArrayList   # соединения ждут, пока браузер пришлёт запрос
# v17.9.2: окно Игротеки уехало заголовком за край экрана (после смены разрешения/второго монитора) — вернуть его, чтобы было за что ухватиться
$script:winFixReady = $null
function Fix-WindowPos {
  if ($OwnerPid -le 0) { return }
  if ($null -eq $script:winFixReady) {
    try {
      Add-Type -ErrorAction Stop -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class IgroWin {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  [StructLayout(LayoutKind.Sequential)] public struct MONITORINFO { public int cbSize; public RECT rcMonitor; public RECT rcWork; public int dwFlags; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr MonitorFromPoint(POINT p, int flags);
  [DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr h, int flags);
  [DllImport("user32.dll")] public static extern bool GetMonitorInfo(IntPtr m, ref MONITORINFO mi);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr a, int x, int y, int cx, int cy, int f);
  // 1 — окно сдвинуто, 0 — всё в порядке
  public static int Fix(IntPtr h) {
    if (h == IntPtr.Zero || !IsWindowVisible(h) || IsIconic(h) || IsZoomed(h)) return 0;
    RECT r; if (!GetWindowRect(h, out r)) return 0;
    int w = r.R - r.L, ht = r.B - r.T;
    // точки на полосе заголовка: если хоть одна на рабочей области какого-то экрана — ухватиться можно
    int y = r.T + 12;
    foreach (int x in new int[] { r.L + w / 2, r.L + 120, r.R - 160 }) {
      POINT p; p.X = x; p.Y = y;
      IntPtr m = MonitorFromPoint(p, 0);
      if (m != IntPtr.Zero) { MONITORINFO mi = new MONITORINFO(); mi.cbSize = Marshal.SizeOf(mi);
        if (GetMonitorInfo(m, ref mi) && y >= mi.rcWork.T && y < mi.rcWork.B - 8 && x >= mi.rcWork.L && x < mi.rcWork.R) return 0; }
    }
    MONITORINFO n = new MONITORINFO(); n.cbSize = Marshal.SizeOf(n);
    if (!GetMonitorInfo(MonitorFromWindow(h, 2), ref n)) return 0;
    RECT a = n.rcWork;
    int nw = Math.Min(w, a.R - a.L), nh = Math.Min(ht, a.B - a.T);
    int nx = Math.Max(a.L, Math.Min(r.L, a.R - nw)), ny = Math.Max(a.T, Math.Min(r.T, a.B - nh));
    SetWindowPos(h, IntPtr.Zero, nx, ny, nw, nh, 0x0014); // NOZORDER | NOACTIVATE
    return 1;
  }
}
'@
      $script:winFixReady = $true
    } catch { $script:winFixReady = $false; Log "winfix: $_" }
  }
  if (-not $script:winFixReady) { return }
  try {
    $h = (Get-Process -Id $OwnerPid -ErrorAction Stop).MainWindowHandle
    if ([IgroWin]::Fix($h) -eq 1) { Log 'winfix: окно было за краем экрана — возвращено' }
  } catch {}
}

while ($true) {
  while ($listener.Pending()) { [void]$conns.Add(@{ c = $listener.AcceptTcpClient(); t = Get-Date }) }
  $did = $false
  foreach ($x in @($conns)) {
    $client = $x.c
    if ($client.Available -gt 0) {
      $conns.Remove($x); $did = $true
      try {
        $req = Read-Request $client
        if ($req) {
          try { Handle $req }
          catch { Log ("error {0} {1}: {2}" -f $req.method, $req.path, $_); try { SendText $req.stream '500 Internal Server Error' ("Ошибка: " + $_.Exception.Message) } catch {} }
        }
      } catch { Log "conn: $_" }
      finally { $client.Close() }
    } elseif (((Get-Date) - $x.t).TotalSeconds -gt 15) { $conns.Remove($x); $client.Close() }
  }
  if (((Get-Date) - $script:lastPoll).TotalSeconds -ge 5) { $script:lastPoll = Get-Date; try { Poll-Sessions } catch { Log "poll: $_" }
    # пока открыта программа Igroteka.exe (даже свёрнутая к часам) — сервер не выключается
    if ($OwnerPid -gt 0) { if (Get-Process -Id $OwnerPid -ErrorAction SilentlyContinue) { $script:lastPing = Get-Date; $script:everPinged = $true; Fix-WindowPos } else { $OwnerPid = 0 } } }
  if (-not $did) {
    Start-Sleep -Milliseconds 20
    $idle = ((Get-Date) - $script:lastPing).TotalSeconds
    # окно закрыли — через минуту без сигналов сервер выключается (если не идёт сканирование)
    if ($script:everPinged -and $idle -gt 60 -and $script:sessions.Count -eq 0 -and -not ($script:scanProc -and -not $script:scanProc.HasExited)) { break }
    if (-not $script:everPinged -and ((Get-Date) - $started).TotalSeconds -gt 180) { break }
  }
}
$listener.Stop()
Log 'server stopped'
