# Сборка Igroteka.exe — своё окно Игротеки (WinForms + Microsoft Edge WebView2).
# Нужен только встроенный в Windows компилятор C# (.NET Framework 4.x) и пакет Microsoft.Web.WebView2 с nuget.org.
param([string]$Version = '1.0.4370.26')
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Split-Path -Parent $here
$pkg  = Join-Path $here 'pkg'
$log  = Join-Path $here 'build.log'
function Say($m) { Write-Host $m; Add-Content -Path $log -Value $m -Encoding UTF8 }
Set-Content -Path $log -Value ("Сборка " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8

# 1. компилятор
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw 'Не найден компилятор csc.exe (.NET Framework 4)' }
Say "Компилятор: $csc"

# 2. пакет WebView2 (скачивается один раз)
$nupkg = Join-Path $pkg "microsoft.web.webview2.$Version.zip"
$unz   = Join-Path $pkg "webview2-$Version"
if (-not (Test-Path $unz)) {
  New-Item -ItemType Directory -Force -Path $pkg | Out-Null
  if (-not (Test-Path $nupkg)) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $url = "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/$Version/microsoft.web.webview2.$Version.nupkg"
    Say "Скачиваю $url"
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $url -OutFile $nupkg -UseBasicParsing
  }
  Expand-Archive -LiteralPath $nupkg -DestinationPath $unz -Force
}
$lib = @('lib\net462', 'lib\net45') | ForEach-Object { Join-Path $unz $_ } | Where-Object { Test-Path (Join-Path $_ 'Microsoft.Web.WebView2.WinForms.dll') } | Select-Object -First 1
if (-not $lib) { throw 'В пакете не нашлась папка lib\net462 / lib\net45' }
$loader = Join-Path $unz 'runtimes\win-x64\native\WebView2Loader.dll'
Say "Библиотеки: $lib"

# 3. закрыть запущенную Игротеку (exe и её сервер), иначе файл exe занят
Get-Process -Name 'Igroteka' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
  Where-Object { $_.CommandLine -like '*Igroteka*server.ps1*' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 800

foreach ($f in 'Microsoft.Web.WebView2.Core.dll', 'Microsoft.Web.WebView2.WinForms.dll') { Copy-Item (Join-Path $lib $f) (Join-Path $root $f) -Force }
Copy-Item $loader (Join-Path $root 'WebView2Loader.dll') -Force

# 4. компиляция
$out = Join-Path $root 'Igroteka.exe'
$fw = Split-Path -Parent $csc
$cargs = @('/nologo', '/target:winexe', '/platform:x64', '/optimize+', '/codepage:65001',
  "/out:$out", ("/win32icon:" + (Join-Path $root 'tools\igroteka.ico')),
  '/r:System.dll', '/r:System.Core.dll', '/r:System.Drawing.dll', '/r:System.Windows.Forms.dll',
  ("/r:" + (Join-Path $root 'Microsoft.Web.WebView2.Core.dll')),
  ("/r:" + (Join-Path $root 'Microsoft.Web.WebView2.WinForms.dll')))
if (Test-Path (Join-Path $fw 'netstandard.dll')) { $cargs += ('/r:' + (Join-Path $fw 'netstandard.dll')) }
$cargs += (Join-Path $here 'IgrotekaApp.cs')
$res = & $csc @cargs 2>&1
$res | ForEach-Object { Say "  $_" }
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $out)) { throw "Компиляция не удалась (код $LASTEXITCODE)" }
Say ("Готово: $out  (" + [math]::Round((Get-Item $out).Length / 1KB) + ' КБ)')
