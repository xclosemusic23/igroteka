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
      $name = ([string]$d.FriendlyName).Trim()
      if (-not $name) { continue }
      # адрес Bluetooth — один у всех записей одного устройства (наушники = «наушники» + «Hands-Free» + …)
      $mac = ''; if ([string]$d.InstanceId -match '(?:DEV_|&0&)([0-9A-Fa-f]{12})(?:\\|_|$)') { $mac = $Matches[1].ToUpper() }
      $list += [pscustomobject]@{ id = [string]$d.InstanceId; name = $name; pct = [int]$pr.Data; ok = ("$($d.Status)" -eq 'OK'); mac = $mac }
    }
  }
} catch {}
# ---------- диагностика «подключено или нет» (v17.9.1, только если есть data\battery-diag.flag) ----------
try {
  $df = Join-Path $root 'data\battery-diag.flag'
  if ((Test-Path $df) -and (([IO.File]::ReadAllText($df)).Trim() -eq '1')) {
    $diag = @()
    foreach ($d in @(Get-PnpDevice | Where-Object { $_.InstanceId -like 'BTHLE\DEV_*' -or $_.InstanceId -like 'BTHENUM\*' -or $_.InstanceId -like 'BTHLEDevice\*' -or $_.InstanceId -like 'HID\{00001124*' -or $_.InstanceId -like 'HID\{00001812*' })) {
      $pp = @(Get-PnpDeviceProperty -InstanceId $d.InstanceId -ErrorAction SilentlyContinue | Where-Object { $_.Data -ne $null -and "$($_.Type)" -ne 'Empty' -and "$($_.KeyName)" -match '(?i)status|problem|present|connect|battery|container|last|reported|{83DA6326|{2BD67D8B|{104EA319|{4340A6C5|{A35996AB|{540B947E|{78C34FC8' })
      $diag += [pscustomobject]@{ id = [string]$d.InstanceId; name = [string]$d.FriendlyName; status = [string]$d.Status; present = [bool]$d.Present;
        props = @($pp | ForEach-Object { [pscustomobject]@{ k = [string]$_.KeyName; t = [string]$_.Type; v = ([string]($_.Data -join ',')).Substring(0, [Math]::Min(120, ([string]($_.Data -join ',')).Length)) } }) }
    }
    [IO.File]::WriteAllText((Join-Path $root 'data\battery-diag.json'), (ConvertTo-Json -InputObject @{ at = (Get-Date).ToString('o'); devices = $diag } -Depth 6), (New-Object Text.UTF8Encoding($false)))
  }
} catch {}
# ---------- DualSense / DualSense Edge: заряд прямо из сигнала геймпада (Windows его не отдаёт) ----------
$dsInfo = @()
try {
  if (-not ('IgroHid' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using Microsoft.Win32.SafeHandles;
public static class IgroHid {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
  static extern SafeFileHandle CreateFile(string n, uint acc, uint share, IntPtr sa, uint disp, uint flags, IntPtr tpl);
  [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetFeature(SafeFileHandle h, byte[] b, int len);
  [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetPreparsedData(SafeFileHandle h, out IntPtr p);
  [DllImport("hid.dll")] static extern bool HidD_FreePreparsedData(IntPtr p);
  [DllImport("hid.dll")] static extern int HidP_GetCaps(IntPtr p, byte[] caps);
  // ответ: "pct|status|reportId|len" или "ERR:..."
  public static string Read(string path, bool bt) {
    SafeFileHandle h = CreateFile(path, 0xC0000000, 3, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero);
    if (h.IsInvalid) h = CreateFile(path, 0x80000000, 3, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero);
    if (h.IsInvalid) return "ERR:open " + Marshal.GetLastWin32Error();
    try {
      int inLen = 100, featLen = 41;
      IntPtr pp;
      if (HidD_GetPreparsedData(h, out pp)) {
        byte[] caps = new byte[64];
        HidP_GetCaps(pp, caps);
        inLen = BitConverter.ToUInt16(caps, 4); featLen = BitConverter.ToUInt16(caps, 8);
        HidD_FreePreparsedData(pp);
      }
      if (bt) { // по Bluetooth геймпад шлёт полный сигнал (с зарядом) только после запроса калибровки
        byte[] f = new byte[Math.Max(featLen, 41)]; f[0] = 0x05; HidD_GetFeature(h, f, f.Length);
      }
      using (FileStream fs = new FileStream(h, FileAccess.Read, 1, true)) {
        byte[] buf = new byte[Math.Max(inLen, 80)];
        for (int i = 0; i < 12; i++) {
          Task<int> t = fs.ReadAsync(buf, 0, buf.Length);
          if (!t.Wait(700)) return "ERR:timeout";
          int n = t.Result;
          int off = -1;
          if (buf[0] == 0x31 && n >= 56) off = 54;        // Bluetooth, полный сигнал
          else if (buf[0] == 0x01 && n >= 54 && !bt) off = 53; // провод (USB)
          if (off < 0) continue;
          int st = buf[off], lvl = st & 0x0F, chg = (st & 0xF0) >> 4;
          int pct = Math.Min(lvl * 10 + 5, 100);
          if (chg == 2) pct = 100;
          return pct + "|" + chg + "|" + buf[0] + "|" + n;
        }
        return "ERR:noreport " + buf[0];
      }
    } catch (Exception e) { return "ERR:" + e.Message; }
    finally { if (!h.IsClosed) h.Dispose(); }
  }
}
'@
  }
  $hidGuid = '#{4d1e55b2-f16f-11cf-88cb-001111000030}'
  $pads = @(Get-PnpDevice -PresentOnly -Class HIDClass | Where-Object { $_.Status -eq 'OK' -and $_.InstanceId -match '054C&PID_(0CE6|0DF2)' -and $_.InstanceId -like 'HID\*' })
  $done = @{}
  foreach ($pd in $pads) {
    $bt = $pd.InstanceId -like 'HID\{00001124*'
    $kind = $(if ($bt) { 'bt' } else { 'usb' })
    if ($done.ContainsKey($kind)) { continue }
    $path = '\\?\' + ($pd.InstanceId -replace '\\', '#') + $hidGuid
    $r = [IgroHid]::Read($path, $bt)
    $dsInfo += [pscustomobject]@{ id = [string]$pd.InstanceId; r = $r }
    if ($r -like 'ERR:*') { continue }
    $a = $r.Split('|'); $chg = [int]$a[1]
    $nm = $(if ($pd.InstanceId -match 'PID_0DF2') { 'DualSense Edge' } else { 'DualSense' })
    $list += [pscustomobject]@{ id = 'ds-' + $kind; name = $nm; pct = [int]$a[0]; ok = $true; chg = ($chg -eq 1 -or $chg -eq 2); wired = (-not $bt); approx = $true }
    $done[$kind] = 1
  }
} catch { $dsInfo += [pscustomobject]@{ id = '(ошибка)'; r = "$($_.Exception.Message)" } }
# одно устройство может быть записано дважды (BTHLE и BTHENUM) — оставляем по имени
$seen = @{}; $res = @()
foreach ($x in ($list | Sort-Object -Property @{Expression='ok';Descending=$true})) {
  $k = if ($x.mac) { 'mac:' + $x.mac } else { 'name:' + $x.name }
  if ($seen.ContainsKey($k) -or $seen.ContainsKey('name:' + $x.name)) { continue }
  $seen[$k] = 1; $seen['name:' + $x.name] = 1; $res += $x
}
$json = ConvertTo-Json -InputObject @{ at = (Get-Date).ToString('o'); devices = @($res); ds = @($dsInfo) } -Depth 5 -Compress
$tmp = $out + '.tmp'
[IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding($false)))
Move-Item -LiteralPath $tmp -Destination $out -Force
