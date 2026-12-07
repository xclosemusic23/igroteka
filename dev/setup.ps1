# Установщик Игротеки — окно «Установить», копирует программу, создаёт ярлыки.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$src = Split-Path -Parent $PSScriptRoot

$bg = [Drawing.Color]::FromArgb(22, 25, 32); $panel = [Drawing.Color]::FromArgb(29, 33, 41)
$fg = [Drawing.Color]::FromArgb(231, 233, 238); $muted = [Drawing.Color]::FromArgb(138, 145, 160)
$accent = [Drawing.Color]::FromArgb(240, 164, 66)
$font = New-Object Drawing.Font('Segoe UI', 10)

$f = New-Object Windows.Forms.Form
$f.Text = 'Установка Игротеки'; $f.ClientSize = New-Object Drawing.Size(560, 430)
$f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false; $f.StartPosition = 'CenterScreen'
$f.BackColor = $bg; $f.ForeColor = $fg; $f.Font = $font
try { $f.Icon = New-Object Drawing.Icon (Join-Path $PSScriptRoot 'igroteka.ico') } catch {}

function L($text, $x, $y, $w, $h, $size = 10, $bold = $false, $color = $null) {
  $l = New-Object Windows.Forms.Label
  $l.Text = $text; $l.Location = New-Object Drawing.Point($x, $y); $l.Size = New-Object Drawing.Size($w, $h)
  $style = if ($bold) { [Drawing.FontStyle]::Bold } else { [Drawing.FontStyle]::Regular }
  $l.Font = New-Object Drawing.Font('Segoe UI', $size, $style)
  if ($color) { $l.ForeColor = $color }
  $f.Controls.Add($l); return $l
}
try {
  $pic = New-Object Windows.Forms.PictureBox
  $pic.Image = (New-Object Drawing.Icon (Join-Path $PSScriptRoot 'igroteka.ico'), 64, 64).ToBitmap()
  $pic.Location = New-Object Drawing.Point(28, 24); $pic.Size = New-Object Drawing.Size(64, 64)
  $f.Controls.Add($pic)
} catch {}
L 'ИГРОТЕКА' 108 26 400 34 18 $true | Out-Null
L 'Твоя полка игр: обложки, статусы, оценки, часы и достижения' 110 62 430 24 10 $false $muted | Out-Null

L 'Куда установить' 28 110 300 22 10 $true | Out-Null
$path = New-Object Windows.Forms.TextBox
$path.Location = New-Object Drawing.Point(30, 136); $path.Size = New-Object Drawing.Size(390, 26)
$path.BackColor = $panel; $path.ForeColor = $fg; $path.BorderStyle = 'FixedSingle'
$path.Text = Join-Path $env:LOCALAPPDATA 'Programs\Igroteka'
$f.Controls.Add($path)
$browse = New-Object Windows.Forms.Button
$browse.Text = 'Изменить…'; $browse.Location = New-Object Drawing.Point(430, 134); $browse.Size = New-Object Drawing.Size(100, 30)
$browse.FlatStyle = 'Flat'; $browse.BackColor = $panel
$browse.Add_Click({
  $d = New-Object Windows.Forms.FolderBrowserDialog
  $d.Description = 'Папка для Игротеки (внутри будет создана папка Igroteka)'
  if ($d.ShowDialog($f) -eq 'OK') { $path.Text = Join-Path $d.SelectedPath 'Igroteka' }
})
$f.Controls.Add($browse)
L 'Можно выбрать и внешний диск — программа переносится вместе с папкой.' 28 168 500 20 9 $false $muted | Out-Null

function C($text, $y, $checked) {
  $c = New-Object Windows.Forms.CheckBox
  $c.Text = $text; $c.Location = New-Object Drawing.Point(30, $y); $c.Size = New-Object Drawing.Size(500, 26); $c.Checked = $checked
  $f.Controls.Add($c); return $c
}
$cDesk  = C 'Ярлык на рабочем столе' 204 $true
$cStart = C 'Ярлык в меню «Пуск»' 232 $true
$cAuto  = C 'Обновлять часы и достижения при включении компьютера' 260 $true
$cRun   = C 'Запустить Игротеку после установки' 288 $true

$bar = New-Object Windows.Forms.ProgressBar
$bar.Location = New-Object Drawing.Point(30, 330); $bar.Size = New-Object Drawing.Size(500, 8); $bar.Visible = $false
$f.Controls.Add($bar)
$status = L '' 28 342 500 22 9 $false $muted

$go = New-Object Windows.Forms.Button
$go.Text = 'Установить'; $go.Location = New-Object Drawing.Point(400, 374); $go.Size = New-Object Drawing.Size(130, 36)
$go.FlatStyle = 'Flat'; $go.BackColor = $accent; $go.ForeColor = [Drawing.Color]::FromArgb(26, 18, 6)
$go.Font = New-Object Drawing.Font('Segoe UI', 10.5, [Drawing.FontStyle]::Bold); $go.FlatAppearance.BorderSize = 0
$f.Controls.Add($go); $f.AcceptButton = $go
$cancel = New-Object Windows.Forms.Button
$cancel.Text = 'Отмена'; $cancel.Location = New-Object Drawing.Point(290, 374); $cancel.Size = New-Object Drawing.Size(100, 36)
$cancel.FlatStyle = 'Flat'; $cancel.BackColor = $panel
$cancel.Add_Click({ $f.Close() })
$f.Controls.Add($cancel)

function New-Shortcut($lnk, $target, $arguments, $icon, $wd) {
  $sh = New-Object -ComObject WScript.Shell
  $s = $sh.CreateShortcut($lnk)
  $s.TargetPath = $target; $s.Arguments = $arguments; $s.IconLocation = $icon; $s.WorkingDirectory = $wd; $s.WindowStyle = $(if ($target -like '*Igroteka.exe') { 1 } else { 7 })
  $s.Save()
}

$go.Add_Click({
  try {
    $dst = $path.Text.Trim()
    if (-not $dst) { return }
    $go.Enabled = $false; $cancel.Enabled = $false; $bar.Visible = $true
    # закрыть запущенную Игротеку (окно Igroteka.exe и её сервер), иначе её файлы заняты
    $status.Text = 'Закрываю запущенную Игротеку…'; $f.Refresh()
    Get-Process -Name 'Igroteka' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
      Where-Object { $_.CommandLine -like '*server.ps1*' -and $_.ProcessId -ne $PID } |
      ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 1200
    $status.Text = 'Копирую файлы…'; $f.Refresh()
    New-Item -ItemType Directory -Force -Path $dst | Out-Null
    $same = ([IO.Path]::GetFullPath($dst).TrimEnd('\') -ieq [IO.Path]::GetFullPath($src).TrimEnd('\'))
    if (-not $same) {
      # файлы программы — копируем; данные пользователя (если уже есть) — не трогаем
      $files = Get-ChildItem $src -Recurse -File | Where-Object {
        $rel = $_.FullName.Substring($src.Length).TrimStart('\')
        $rel -notmatch '^(data\\(igroteka\.json|prefs\.json|covers|backups|pc-games\.js|server\.log)|tools\\steam-key\.(dat|skip|txt)|installed\.flag)'
      }
      $i = 0
      foreach ($file in $files) {
        $rel = $file.FullName.Substring($src.Length).TrimStart('\')
        $to = Join-Path $dst $rel
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $to) | Out-Null
        Copy-Item -LiteralPath $file.FullName -Destination $to -Force
        $i++; $bar.Value = [int]($i * 80 / [Math]::Max(1, $files.Count)); [Windows.Forms.Application]::DoEvents()
      }
      # перенести данные из папки, откуда запущен установщик, если в новой папке их ещё нет
      foreach ($d in 'data\igroteka.json', 'data\prefs.json', 'data\covers', 'data\pc-games.js', 'tools\steam-key.dat', 'tools\steam-key.skip', 'tools\steam-key.txt') {
        $a = Join-Path $src $d; $b = Join-Path $dst $d
        if ((Test-Path $a) -and -not (Test-Path $b)) { Copy-Item $a $b -Recurse -Force }
      }
    }
    Set-Content (Join-Path $dst 'installed.flag') (Get-Date -Format 'yyyy-MM-dd') -Encoding ASCII
    $status.Text = 'Создаю ярлыки…'; $bar.Value = 90; $f.Refresh()
    $ps = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
    $server = Join-Path $dst 'tools\server.ps1'
    $runArgs = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$server`""
    $icon = Join-Path $dst 'tools\igroteka.ico'
    $exe = Join-Path $dst 'Igroteka.exe'
    $launch = $ps; $launchArgs = $runArgs
    if (Test-Path $exe) { $launch = $exe; $launchArgs = '' }   # своё окно программы (v13+)
    if ($cDesk.Checked) { New-Shortcut (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Игротека.lnk') $launch $launchArgs $icon $dst }
    if ($cStart.Checked) { New-Shortcut (Join-Path ([Environment]::GetFolderPath('Programs')) 'Игротека.lnk') $launch $launchArgs $icon $dst }
    $startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'Igroteka - обновление.lnk'
    if ($cAuto.Checked) {
      $scan = Join-Path $dst 'tools\scan-games.ps1'
      New-Shortcut $startup $ps "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -Command `"Start-Sleep 90; & '$scan' -Silent`"" $icon $dst
    } else { Remove-Item $startup -ErrorAction SilentlyContinue }
    $bar.Value = 100
    $status.ForeColor = [Drawing.Color]::FromArgb(76, 195, 138); $status.Text = 'Готово! Игротека установлена.'
    $f.Refresh(); Start-Sleep -Milliseconds 700
    if ($cRun.Checked) { if ($launchArgs) { Start-Process $launch -ArgumentList $launchArgs -WindowStyle Hidden } else { Start-Process $launch } }
    $f.Close()
  } catch {
    $status.ForeColor = [Drawing.Color]::FromArgb(239, 91, 91); $status.Text = 'Ошибка: ' + $_.Exception.Message
    $go.Enabled = $true; $cancel.Enabled = $true
  }
})
[void]$f.ShowDialog()
