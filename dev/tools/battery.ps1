# Игротека — заряд Bluetooth-устройств (клавиатура, мышь, наушники).
# Берёт то же значение, что Windows показывает в «Параметры → Bluetooth и устройства».
# Запускается сервером в фоне раз в ~минуту, пишет data\battery.json.
$ErrorActionPreference = 'SilentlyContinue'
$root = Split-Path -Parent $PSScriptRoot
$out  = Join-Path $root 'data\battery.json'
$key  = '{104EA319-6EE2-4701-BD47-8DDBF425BBE5} 2'   # DEVPKEY_Bluetooth_Battery
$list = @()
try {
  $devs = @(Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -like 'BTHLE\DEV_*' -or $_.InstanceId -like 'BTHENUM\*' })
  if ($devs.Count) {
    $props = @($devs | Get-PnpDeviceProperty -KeyName $key)
    foreach ($pr in $props) {
      if ($pr.Data -eq $null -or "$($pr.Type)" -eq 'Empty') { continue }
      $d = $devs | Where-Object { $_.InstanceId -eq $pr.InstanceId } | Select-Object -First 1
      if (-not $d) { continue }
      $name = [string]$d.FriendlyName
      if (-not $name) { continue }
      $list += [pscustomobject]@{ id = [string]$d.InstanceId; name = $name; pct = [int]$pr.Data; ok = ("$($d.Status)" -eq 'OK') }
    }
  }
} catch {}
# одно устройство может быть записано дважды (BTHLE и BTHENUM) — оставляем по имени
$seen = @{}; $res = @()
foreach ($x in ($list | Sort-Object -Property @{Expression='ok';Descending=$true})) { if (-not $seen.ContainsKey($x.name)) { $seen[$x.name] = 1; $res += $x } }
$json = ConvertTo-Json -InputObject @{ at = (Get-Date).ToString('o'); devices = @($res) } -Depth 4 -Compress
$tmp = $out + '.tmp'
[IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding($false)))
Move-Item -LiteralPath $tmp -Destination $out -Force
