# Игротека — установка обновления. Запускается сервером Игротеки после скачивания новой версии.
# Закрывает Игротеку, копирует новые файлы поверх (данные пользователя не трогает) и запускает её снова.
param([Parameter(Mandatory=$true)][string]$Zip)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$log  = Join-Path $root 'data\update.log'
function Log($m) { try { Add-Content -Path $log -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) -Encoding UTF8 } catch {} }

try {
  Log "обновление: $Zip"
  # распаковка внутрь папки Игротеки (не в TEMP): у пользователей с русским именем TEMP бывает в коротком виде
  # (C:\Users\75BD~1\…), и пути файлов не совпадали — файлы копировались с обрезанными именами (исправлено в v17.2)
  $tmp = Join-Path $root ("data\update\x-" + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Force -Path $tmp | Out-Null
  Expand-Archive -LiteralPath $Zip -DestinationPath $tmp -Force
  $src = Join-Path $tmp 'Igroteka'
  if (-not (Test-Path (Join-Path $src 'index.html'))) { $src = $tmp }
  if (-not (Test-Path (Join-Path $src 'index.html'))) { throw 'в архиве нет index.html' }
  $src = (Get-Item -LiteralPath $src).FullName.TrimEnd('\')
  # проверка до копирования: относительные пути должны указывать на настоящие файлы архива
  foreach ($f in Get-ChildItem -LiteralPath $src -Recurse -File) {
    if (-not $f.FullName.StartsWith($src + '\', [StringComparison]::OrdinalIgnoreCase)) { throw "путь не совпал: $($f.FullName)" }
  }

  # закрыть окно Игротеки и её сервер (но не себя)
  Start-Sleep -Milliseconds 800
  Get-Process -Name 'Igroteka' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*server.ps1*' -and $_.ProcessId -ne $PID } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Milliseconds 1500

  # копировать всё, кроме данных пользователя
  $skip = '^(data\\(igroteka\.json|prefs\.json|playtime\.json|pc-games\.js|server\.log|update\.log|covers|backups|savebackups|update)|tools\\(steam-key\.(dat|skip|txt)|ra-key\.dat)|installed\.flag)'
  $n = 0
  foreach ($f in Get-ChildItem -LiteralPath $src -Recurse -File) {
    $rel = $f.FullName.Substring($src.Length + 1)
    if ($rel -match $skip) { continue }
    $to = Join-Path $root $rel
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $to) | Out-Null
    $ok = $false
    for ($i = 0; $i -lt 10 -and -not $ok; $i++) { try { Copy-Item -LiteralPath $f.FullName -Destination $to -Force; $ok = $true } catch { Start-Sleep -Milliseconds 500 } }
    if (-not $ok) { throw "не удалось заменить $rel" }
    $n++
  }
  Log "обновлено файлов: $n"
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $Zip -Force -ErrorAction SilentlyContinue
} catch {
  Log "ошибка обновления: $_"
}

# запустить Игротеку снова
$exe = Join-Path $root 'Igroteka.exe'
if (Test-Path $exe) { Start-Process $exe } else { Start-Process (Join-Path $root 'Igroteka.bat') }
