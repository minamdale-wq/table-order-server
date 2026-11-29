@echo off
chcp 65001 >nul
title Table Order - order alert helper (taskbar flash)
set "TOD_SELF=%~f0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$t=[IO.File]::ReadAllText($env:TOD_SELF); iex ($t.Substring($t.IndexOf('#PS'+'START#')))"
echo.
pause
exit /b

#PSSTART#
$ErrorActionPreference = 'Stop'
try {
  Write-Host ''
  Write-Host ' 주문·호출 알림(작업표시줄 깜빡임) 도우미를 설치합니다.' -ForegroundColor Cyan
  $prof = Join-Path $env:LOCALAPPDATA 'TableOrderCounter'
  New-Item -ItemType Directory -Force -Path $prof | Out-Null
  $ps1 = Join-Path $prof 'alert-helper.ps1'

  $helper = @'
$ErrorActionPreference = 'SilentlyContinue'
$dir = Join-Path $env:LOCALAPPDATA 'TableOrderCounter'
$log = Join-Path $dir 'alert-helper-log.txt'
function Log($m) {
  try {
    if ((Test-Path $log) -and ((Get-Item $log).Length -gt 200000)) { Remove-Item $log -Force }
    Add-Content -Path $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $m) -Encoding UTF8
  } catch {}
}
try {
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class TodWin {
  [StructLayout(LayoutKind.Sequential)]
  public struct FLASHWINFO { public uint cbSize; public IntPtr hwnd; public uint dwFlags; public uint uCount; public uint dwTimeout; }
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool FlashWindowEx(ref FLASHWINFO pwfi);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
  public static IntPtr FindTop(uint pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows(delegate (IntPtr h, IntPtr l) {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid && IsWindowVisible(h) && GetWindow(h, 4) == IntPtr.Zero && GetWindowTextLength(h) > 0) { found = h; return false; }
      return true;
    }, IntPtr.Zero);
    return found;
  }
  public static void Flash(IntPtr h, uint flags) {
    FLASHWINFO f = new FLASHWINFO();
    f.cbSize = (uint)Marshal.SizeOf(typeof(FLASHWINFO)); f.hwnd = h; f.dwFlags = flags; f.uCount = 0; f.dwTimeout = 0;
    FlashWindowEx(ref f);
  }
}
"@ -ErrorAction Stop
} catch { Log ('초기화 오류: ' + $_.Exception.Message); exit }

function Get-CounterWindow {
  $procs = Get-CimInstance Win32_Process -Filter "Name='chrome.exe' OR Name='msedge.exe'" | Where-Object { $_.CommandLine -match '--app=\S*:8765' -and $_.CommandLine -notmatch '--type=' }
  foreach ($p in $procs) {
    $h = [TodWin]::FindTop([uint32]$p.ProcessId)
    if ($h -ne [IntPtr]::Zero) { return $h }
  }
  return [IntPtr]::Zero
}

Log '도우미 시작'
$lastFlash = [DateTime]::MinValue; $lastToken = [int64]0; $noWin = $false
while ($true) {
  Start-Sleep -Seconds 2
  try { $r = Invoke-RestMethod -Uri 'http://127.0.0.1:8765/api/alert-state' -TimeoutSec 3 } catch { continue }
  $pending = [int]$r.pending; $last = [int64]$r.last
  if ($pending -le 0) { $lastToken = [int64]0; $noWin = $false; continue }
  $h = Get-CounterWindow
  if ($h -eq [IntPtr]::Zero) {
    if (-not $noWin) { Log '주문받기 창을 찾지 못했습니다 (오더 아이콘으로 연 창이어야 합니다)'; $noWin = $true }
    continue
  }
  $noWin = $false
  if ([TodWin]::GetForegroundWindow() -eq $h) { [TodWin]::Flash($h, 0); continue }
  if (($last -ne $lastToken) -or (((Get-Date) - $lastFlash).TotalSeconds -gt 30)) {
    [TodWin]::Flash($h, 15)   # 작업표시줄 + 창 제목 깜빡임, 창을 앞으로 가져올 때까지 계속
    $lastFlash = Get-Date; $lastToken = $last
    Log ('깜빡임: 대기 ' + $pending + '건 (주문 ' + $r.orders + ', 호출 ' + $r.calls + ')')
  }
}
'@
  [IO.File]::WriteAllText($ps1, $helper, (New-Object Text.UTF8Encoding $true))
  Write-Host (' 도우미 파일: ' + $ps1)

  # 이미 돌고 있는 도우미는 끄고 새로 켬
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*alert-helper.ps1*' } | ForEach-Object { Invoke-CimMethod -InputObject $_ -MethodName Terminate | Out-Null }

  # 로그인하면 자동으로 켜지도록 시작 프로그램에 등록 (관리자 권한 필요 없음)
  $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $argStr = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $ps1 + '"'
  $ws = New-Object -ComObject WScript.Shell
  $lnk = $ws.CreateShortcut((Join-Path ([Environment]::GetFolderPath('Startup')) 'Table Order Alert.lnk'))
  $lnk.TargetPath = $psExe; $lnk.Arguments = $argStr; $lnk.WindowStyle = 7; $lnk.Save()
  Write-Host ' 시작 프로그램에 등록했습니다. (로그인하면 자동으로 켜집니다)'

  Start-Process -FilePath $psExe -ArgumentList $argStr -WindowStyle Hidden
  Write-Host ' 도우미를 켰습니다.'

  $ok = $false
  try { $r = Invoke-RestMethod -Uri 'http://127.0.0.1:8765/api/alert-state' -TimeoutSec 3; $ok = $true } catch {}
  Write-Host ''
  if ($ok) {
    Write-Host ' 완료! 서버가 알림 기능을 지원합니다.' -ForegroundColor Green
    Write-Host ' 시험: 오더 창이 아닌 다른 프로그램을 앞에 두고, 태블릿에서 직원 호출을 눌러 보세요. 2~3초 안에 오더 창의 작업표시줄 아이콘이 주황색으로 깜빡입니다.'
    Write-Host ' 오더 창을 누르면 깜빡임이 멈춥니다.'
  } else {
    Write-Host ' 도우미는 켰지만 서버가 아직 알림 기능(v1.8.1 이상)을 지원하지 않습니다.' -ForegroundColor Yellow
    Write-Host ' 먼저 오더 화면 설정 → 프로그램 업데이트 → 지금 업데이트 를 한 뒤 이 파일을 다시 실행해 주세요.'
  }
  Write-Host ' 끄려면: 윈도우 키+R → shell:startup → Table Order Alert 삭제, 작업 관리자에서 powershell 종료.'
  Write-Host (' 기록 파일: ' + (Join-Path $prof 'alert-helper-log.txt'))
} catch {
  Write-Host ''
  Write-Host (' 설치하지 못했습니다: ' + $_.Exception.Message) -ForegroundColor Red
  Write-Host ' 이 창을 사진으로 찍어 보내 주세요.'
}
