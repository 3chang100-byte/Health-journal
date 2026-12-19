# 카카오톡 업무 대화방 자동 내보내기 (Windows)
# 상태.json 의 "업무_대화방" 목록에 있는 방만 열어 Ctrl+S 로 대화를 내보낸다.
# 메시지 입력창에는 아무것도 입력하지 않는다. 창이 예상과 다르면 그 방은 건너뛴다.
param(
    [string]$Folder = (Split-Path -Parent $PSScriptRoot),
    [string]$Only = "",
    [switch]$Test
)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type @"
using System; using System.Text; using System.Runtime.InteropServices;
[StructLayout(LayoutKind.Sequential)] public struct KRect { public int Left, Top, Right, Bottom; }
public static class KWin {
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out KRect r);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
}
"@

$ExportDir = Join-Path $Folder "내보내기"
$StatePath = Join-Path $Folder "상태.json"
$LogPath   = Join-Path $PSScriptRoot "log.txt"
$MainTitles = @("카카오톡", "KakaoTalk")
$script:MainHandle = [IntPtr]::Zero
$script:SearchHandle = [IntPtr]::Zero
$script:Wrong = @()

function Log($status, $room, $msg) {
    $line = "{0} | {1} | {2} | {3}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $status, $room, $msg
    Add-Content -Path $LogPath -Value $line -Encoding UTF8
    if ($Test) { Write-Host $line }
}
function Fg { [KWin]::GetForegroundWindow() }
function FgTitle { $b = New-Object System.Text.StringBuilder 512; [void][KWin]::GetWindowText((Fg), $b, 512); $b.ToString() }
function FgClass { $b = New-Object System.Text.StringBuilder 256; [void][KWin]::GetClassName((Fg), $b, 256); $b.ToString() }
function FgIsKakao {
    $h = Fg; if ($h -eq [IntPtr]::Zero) { return $false }
    $procId = 0; [void][KWin]::GetWindowThreadProcessId($h, [ref]$procId)
    $p = Get-Process -Id $procId -ErrorAction SilentlyContinue
    return ($p -and $p.ProcessName -eq "KakaoTalk")
}
function IsMain   { (FgIsKakao) -and ($MainTitles -contains (FgTitle)) -and ((FgClass) -ne "#32770") -and (($script:MainHandle -eq [IntPtr]::Zero) -or ((Fg) -eq $script:MainHandle)) }
function IsChat($room) { (FgIsKakao) -and ((FgTitle) -eq $room) }
function IsDialog { (FgIsKakao) -and ((FgClass) -eq "#32770") }
function IsPopup  { (FgIsKakao) -and ((Fg) -ne $script:MainHandle) -and (((FgTitle) -eq "") -or ($MainTitles -contains (FgTitle)) -or ((FgClass) -eq "#32770")) }
function WaitFor([scriptblock]$cond, [double]$sec) {
    $end = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $end) { if (& $cond) { return $true }; Start-Sleep -Milliseconds 100 }
    return $false
}
function FgInfo { "제목='{0}' 종류='{1}' 카카오톡={2} 메인={3}" -f (FgTitle), (FgClass), (FgIsKakao), ((Fg) -eq $script:MainHandle) }
function Dbg($step) { if ($Test) { Write-Host ("   [{0}] {1}" -f $step, (FgInfo)) } }
# 검색 화면: 메인 창이거나, 메인 창에서 Ctrl+F 를 누른 직후 뜬 카카오톡 창(통합검색 등)
function IsSearch { (FgIsKakao) -and ((FgClass) -ne "#32770") -and (((Fg) -eq $script:MainHandle) -or ((Fg) -eq $script:SearchHandle)) }
# 테스트 때만: 앞에 있는 창 하나를 그림 파일로 남긴다 (원인 확인용)
function Shot($n) {
    if (-not $Test) { return }
    try {
        $r = New-Object KRect; [void][KWin]::GetWindowRect((Fg), [ref]$r)
        $w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
        if ($w -le 0 -or $h -le 0) { return }
        $bmp = New-Object System.Drawing.Bitmap $w, $h
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size)
        $bmp.Save((Join-Path $PSScriptRoot ("debug-{0}.png" -f $n)))
        $g.Dispose(); $bmp.Dispose()
    } catch {}
}
function Keys($k) { [System.Windows.Forms.SendKeys]::SendWait($k); Start-Sleep -Milliseconds 120 }

function Show-Main {
    # 빠른 길: 이미 알고 있는 메인 창이 보이면 그대로 앞으로 가져온다
    $h = $script:MainHandle
    if (($h -ne [IntPtr]::Zero) -and [KWin]::IsWindowVisible($h)) {
        if ((Fg) -eq $h) { return $true }
        [void][KWin]::SetForegroundWindow($h)
        if (WaitFor { (Fg) -eq $h } 0.6) { return $true }
    }
    # 느린 길: 카카오톡을 다시 실행해 메인 창을 띄운다 (트레이로 숨은 경우 포함)
    $p = Get-Process -Name KakaoTalk -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $p) { return $false }
    Start-Process -FilePath $p.Path
    $script:MainHandle = [IntPtr]::Zero
    if (-not (WaitFor { IsMain } 6)) { return $false }
    $script:MainHandle = Fg
    return $true
}

# 메인 창 왼쪽 세로 메뉴의 아이콘을 누른다 (첫 번째 = 친구, 두 번째 = 채팅)
function Click-Tab($y) {
    $r = New-Object KRect; [void][KWin]::GetWindowRect($script:MainHandle, [ref]$r)
    [void][KWin]::SetCursorPos($r.Left + 33, $r.Top + $y)
    [KWin]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); [KWin]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 300
}

# 검색 칸에 남은 글자를 지운다 (Esc). 메인 창이 닫히면 다음 Show-Main 이 다시 연다.
function Reset-Search { if (Show-Main) { Keys "{ESC}" } }

# 잘못 열린 창을 기록하고 닫는다
function Close-Wrong {
    if ((FgIsKakao) -and ((Fg) -ne $script:MainHandle) -and ((FgClass) -ne "#32770")) {
        $t = FgTitle
        if ($t -ne "") { $script:Wrong += $t }
        Keys "{ESC}"
        Start-Sleep -Milliseconds 400
    }
}

# 지금 보이는 탭에서 방 이름을 검색해 연다. 열리면 $true
function Try-Search($room, $tag) {
    $script:SearchHandle = [IntPtr]::Zero
    Keys "^f"
    Start-Sleep -Milliseconds 300
    if (-not (FgIsKakao) -or ((FgClass) -eq "#32770")) { return $false }
    $script:SearchHandle = Fg
    Set-Clipboard -Value $room
    Keys "^v"                                   # Ctrl+A 는 쓰지 않는다 (메인 창에서 다른 창을 띄움)
    Start-Sleep -Milliseconds 900
    Dbg "$tag 검색"; Shot "$tag-search"
    if (-not (IsSearch)) {
        # 제목 없는 카카오톡 창이 새로 떴다면 검색 결과 창으로 본다 (대화방 창은 항상 제목이 있음)
        if ((FgIsKakao) -and ((FgClass) -ne "#32770") -and ((FgTitle) -eq "")) { $script:SearchHandle = Fg }
        else { return $false }
    }
    Keys "{ENTER}"
    if (WaitFor { IsChat $room } 3) { return $true }
    # 맨 위 결과가 다른 방이면 닫고, 아래 결과를 두 개까지 더 열어 본다
    for ($k = 0; $k -lt 2; $k++) {
        Close-Wrong
        if (-not (IsSearch)) { break }
        Keys "{DOWN}"; Keys "{ENTER}"
        if (WaitFor { IsChat $room } 3) { return $true }
    }
    Dbg "$tag 실패"
    Close-Wrong
    return $false
}

# 열린 대화방을 Ctrl+S 로 저장한다. 성공하면 $null, 저장 창이 안 뜨면 "RETRY", 그 밖에는 사유
function Save-Room($room) {
    Start-Sleep -Milliseconds 200
    if (-not (IsChat $room)) { return "RETRY" }
    $safe = ($room -replace '[\\/:*?"<>|]', '_')
    $name = "자동_{0}_{1}.txt" -f $safe, (Get-Date -Format "yyyyMMdd-HHmm")
    $path = Join-Path $ExportDir $name
    Keys "^s"
    if (-not (WaitFor { IsDialog } 6)) {
        Dbg "저장 창 안 뜸"
        if (IsChat $room) { Keys "{ESC}" }
        return "RETRY"
    }
    Set-Clipboard -Value $path
    Dbg "저장 창"
    Keys "^a"; Keys "^v"
    if (-not (IsDialog)) { return "저장 창이 사라짐 (" + (FgInfo) + ")" }
    Keys "{ENTER}"
    $ok = WaitFor { (Test-Path -LiteralPath $path) -and ((Get-Item -LiteralPath $path).Length -gt 0) } 120
    Start-Sleep -Milliseconds 400
    Dbg "저장 후"
    for ($i = 0; $i -lt 3; $i++) {              # "저장되었습니다" 같은 알림 창만 닫는다
        if (IsPopup) { Keys "{ENTER}"; Start-Sleep -Milliseconds 300 } else { break }
    }
    [void](WaitFor { IsChat $room } 2)
    if (IsChat $room) { Keys "{ESC}" }          # 대화방 창 닫기
    if (-not $ok) { return "파일이 저장되지 않음" }
    Get-ChildItem -LiteralPath $ExportDir -Filter ("자동_{0}_*.txt" -f $safe) |
        Where-Object { $_.Name -ne $name } | Remove-Item -Force   # 이 도구가 만든 이전 파일만 정리
    Log "성공" $room $name
    return $null
}

# 방을 찾는 탭이 방마다 다를 수 있어(단체방은 채팅 탭, 1:1 은 친구 탭) 차례로 시도한다.
# 성공 여부는 "열린 창의 제목이 방 이름과 같고, 저장까지 됐는가"로만 판단한다.
function Export-Room($room) {
    $script:Wrong = @()
    $methods = @("채팅 아이콘", "친구 아이콘", "Ctrl+2", "Ctrl+Tab", "Ctrl+Tab")
    $n = 0; $last = "방을 찾지 못함"
    foreach ($m in $methods) {
        $n++
        if ($n -gt 1) { Reset-Search }          # 첫 시도는 앞 방을 끝낼 때 이미 비워 둠
        if (-not (Show-Main)) { return "NOMAIN" }
        if ($m -eq "채팅 아이콘") { Click-Tab 118 }
        elseif ($m -eq "친구 아이콘") { Click-Tab 60 }
        elseif ($m -eq "Ctrl+2") { Keys "^2" }
        elseif ($m -eq "Ctrl+Tab") { Keys "^{TAB}" }
        if (-not (IsMain)) { Close-Wrong; continue }
        if (-not (Try-Search $room "$n")) { continue }
        $r = Save-Room $room
        if ($null -eq $r) {
            if ($Test) { Write-Host "   -> 성공 (방법: $m)" }
            if ($n -gt 1) { Log "참고" $room "찾은 방법: $m" }
            Reset-Search
            return $null
        }
        if ($r -ne "RETRY") { Reset-Search; return $r }
        $last = "방은 열렸으나 내보내기(저장) 창이 열리지 않음"
    }
    Reset-Search
    $w = ""; if ($script:Wrong.Count -gt 0) { $w = ", 대신 열린 창: " + (($script:Wrong | Select-Object -Unique) -join " / ") }
    return "$last (모든 방법 실패$w)"
}

# ---- 시작 ----
if (-not (Test-Path -LiteralPath $StatePath)) { Log "중단" "-" "상태.json 없음: $StatePath"; exit 1 }
$state = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
$rooms = @($state."업무_대화방")
if ($Only) { $rooms = @($rooms | Where-Object { $_ -eq $Only }) }
if ($Test -and -not $Only) { $rooms = @($rooms | Select-Object -First 1) }
if ($rooms.Count -eq 0) { Log "중단" "-" "업무_대화방 목록이 비어 있음"; exit 1 }
if ((Fg) -eq [IntPtr]::Zero) { Log "중단" "-" "화면이 잠겨 있거나 꺼져 있음"; exit 1 }
if (-not (Get-Process -Name KakaoTalk -ErrorAction SilentlyContinue)) { Log "중단" "-" "카카오톡이 실행 중이 아님"; exit 1 }
New-Item -ItemType Directory -Force -Path $ExportDir | Out-Null

$clip = $null; try { $clip = Get-Clipboard -Raw } catch {}
$okCount = 0; $failCount = 0; $streak = 0
Log "시작" "-" ("대상 {0}개" -f $rooms.Count)
Reset-Search                                    # 이전 실행에서 검색 칸에 남은 글자를 지운다
foreach ($room in $rooms) {
    $err = $null
    try { $err = Export-Room $room } catch { $err = "오류: " + $_.Exception.Message }
    if ($err -eq "NOMAIN") { $err = "카카오톡 메인 창을 열지 못함 (실행/로그인/잠금모드 확인)"; $streak++ } else { $streak = 0 }
    if ($err) { Log "실패" $room $err; $failCount++ } else { $okCount++ }
    if ($streak -ge 2) { Log "중단" "-" "카카오톡 창을 연속 2회 열지 못해 나머지 방을 건너뜀"; break }
    Start-Sleep -Milliseconds 200
    if ((-not $Test) -and (($okCount + $failCount) % 5 -eq 0)) { Write-Host ("{0}/{1} ..." -f ($okCount + $failCount), $rooms.Count) }
}
try { if ($clip) { Set-Clipboard -Value $clip } else { Set-Clipboard -Value " " } } catch {}
Log "완료" "-" ("성공 {0}, 실패 {1}" -f $okCount, $failCount)
if ($Test) { Write-Host ""; Write-Host "끝났습니다. 위 결과를 확인하세요." }
