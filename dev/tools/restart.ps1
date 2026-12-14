# Полный перезапуск Игротеки: закрыть окно и её сервер, запустить заново. Данные не трогает.
$root = Split-Path -Parent $PSScriptRoot
Get-Process -Name 'Igroteka' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
  Where-Object { $_.CommandLine -like '*server.ps1*' -and $_.ProcessId -ne $PID } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 1500
Start-Process -FilePath (Join-Path $root 'Igroteka.bat') -WorkingDirectory $root
