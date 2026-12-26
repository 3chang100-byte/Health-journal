# 카카오톡 업무 대화방 자동 내보내기 (Windows)
# 상태.json 의 "업무_대화방" 목록에 있는 방만 열어 Ctrl+S 로 대화를 내보낸다.
# 메시지 입력창에는 아무것도 입력하지 않는다. 창이 예상과 다르면 그 방은 건너뛴다.
#
# 실행 방식
#   (기본)     채팅 목록의 "마지막 메시지 시각"을 읽어, 최근 3일 안에 메시지가 있었던 방만 연다 (읽음 여부와 무관).
#              확실하지 않으면 열지 않고 "확인불가"로 남긴다
#   -All       모든 방을 연다
#   -Test      첫 번째 방 하나만, 자세한 출력
#   -Failed    test-rooms.txt 에 적힌 방만, 자세한 출력
#   -SaveProbe test-rooms.txt 에 적힌 방에서 Ctrl+S 뒤 어떤 창이 뜨는지만 기록하고, 저장은 취소한다
#   위 시험들도 최근 3일 안에 메시지가 확인된 방만 연다. 3일 기준을 건너뛰는 것은 -All 뿐이다.
#   -Check     방을 하나도 열지 않고 판정 결과만 보여 준다
param(
    [string]$Folder = (Split-Path -Parent $PSScriptRoot),
    [string]$Only = "",
    [switch]$Test,
    [switch]$All,
    [switch]$Failed,
    [switch]$Check,
    [switch]$SaveProbe,
    [switch]$KeyProbe,
    [int]$Days = 3,
    [switch]$SelfTest
)
$ErrorActionPreference = "Stop"

# ===================== 화면과 무관한 판단 함수 =====================
$TimeRe = '^((오전|오후)\d{1,2}[:;.]\d{2}|어제|\d{4}[-./]\d{1,2}[-./]\d{1,2}\.?|\d{1,2}월\d{1,2}일|\d{1,2}:\d{2})$'

# 비교용: 글자와 숫자만 남기고 소문자로
function Norm([string]$s) { if (-not $s) { return "" }; return (($s.ToLowerInvariant()) -replace '[^\p{L}\p{Nd}]', '') }

# 로그에 비밀값(API 키·토큰처럼 보이는 긴 영숫자)이 남지 않게 가린다
function Redact([string]$s) {
    if (-not $s) { return $s }
    $s = $s -replace '(?i)\b(sk|pk|rk|ghp|gho|ghs|xoxb|xoxp|xoxa)[-_][A-Za-z0-9_\-]{8,}', '[가림]'
    $s = $s -replace '\b(AKIA|AIza)[A-Za-z0-9_\-]{12,}', '[가림]'
    $s = $s -replace '(?i)\bBearer\s+\S+', '[가림]'
    $s = $s -replace '(?<![A-Za-z0-9])(?=[A-Za-z0-9_\-+/=]*\d)(?=[A-Za-z0-9_\-+/=]*[A-Za-z])[A-Za-z0-9_\-+/=]{24,}', '[가림]'
    return $s
}

function Lev([string]$a, [string]$b) {
    if ($a -eq $b) { return 0 }
    $n = $a.Length; $m = $b.Length
    if ($n -eq 0) { return $m }; if ($m -eq 0) { return $n }
    $prev = New-Object 'int[]' ($m + 1); $cur = New-Object 'int[]' ($m + 1)
    for ($j = 0; $j -le $m; $j++) { $prev[$j] = $j }
    for ($i = 1; $i -le $n; $i++) {
        $cur[0] = $i
        for ($j = 1; $j -le $m; $j++) {
            $c = 1; if ($a[$i - 1] -ceq $b[$j - 1]) { $c = 0 }
            $cur[$j] = [math]::Min([math]::Min($prev[$j] + 1, $cur[$j - 1] + 1), $prev[$j - 1] + $c)
        }
        $t = $prev; $prev = $cur; $cur = $t
    }
    return $prev[$m]
}

# 화면에서 읽은 이름이 등록된 방 이름과 같은지: exact(같음) / alias(이름 뒤 괄호 별칭) / trunc(잘린 이름) / fuzzy(글자 한두 개 차이) / ""
function Match-Kind([string]$name, [string]$room) {
    $n = Norm $name; $r = Norm $room
    if ($n -eq "" -or $r -eq "") { return "" }
    if ($n -eq $r) { return "exact" }
    $a = ($name -replace '\s', '').ToLowerInvariant(); $b = ($room -replace '\s', '').ToLowerInvariant()
    if ($a.StartsWith($b + "(", [System.StringComparison]::Ordinal)) { return "alias" }
    if ($n.StartsWith($r, [System.StringComparison]::Ordinal)) {
        $rest = $n.Substring($r.Length)          # 이름 뒤 인원수·아이콘 자국만 허용, 한글이 더 붙으면 다른 방
        if ($rest.Length -le 6 -and $rest -notmatch '[\uAC00-\uD7A3]') { return "exact" }
        return ""
    }
    if ($r.StartsWith($n, [System.StringComparison]::Ordinal) -and $n.Length -ge 6 -and ($n.Length * 2) -ge $r.Length) { return "trunc" }
    if ($r.Length -ge 4) {
        $n2 = $n -replace '\d+$', ''
        $lim = [math]::Max(1, [math]::Floor($r.Length / 6))
        if ([math]::Abs($n2.Length - $r.Length) -le $lim -and (Lev $n2 $r) -le $lim) { return "fuzzy" }
    }
    return ""
}
function Kind-Rank($k) { switch ($k) { "exact" { 4 } "alias" { 3 } "trunc" { 2 } "fuzzy" { 1 } default { 0 } } }
function Best-Kind($row, [string]$room) {
    $k1 = Match-Kind $row.Name $room
    $k2 = ""; if ($row.Alt) { $k2 = Match-Kind $row.Alt $room }
    if ((Kind-Rank $k2) -gt (Kind-Rank $k1)) { return $k2 }
    return $k1
}
# 열린 창의 제목이 그 방이 맞는지: 같은 이름이거나, 이름 뒤에 (별칭) 만 붙은 경우
function Title-Ok([string]$title, [string]$room) {
    if ((Norm $title) -eq (Norm $room) -and (Norm $room) -ne "") { return $true }
    $a = ($title -replace '\s', '').ToLowerInvariant(); $b = ($room -replace '\s', '').ToLowerInvariant()
    return ($b -ne "" -and $a.StartsWith($b + "(", [System.StringComparison]::Ordinal) -and $a.EndsWith(")"))
}

# 채팅 목록 오른쪽의 시각 표시를 "그 메시지가 가장 늦게 왔을 수 있는 시각"으로 바꾼다. 못 읽으면 $null
function Parse-RowTime([string]$text, [datetime]$now) {
    $s = ($text -replace '\s', '')
    if ($s -match '^(오전|오후)(\d{1,2})[:;.](\d{2})$') {
        $h = [int]$Matches[2]; $mi = [int]$Matches[3]
        if ($h -gt 12 -or $mi -gt 59) { return $null }
        if ($Matches[1] -eq "오후" -and $h -lt 12) { $h += 12 }
        if ($Matches[1] -eq "오전" -and $h -eq 12) { $h = 0 }
        return $now.Date.AddHours($h).AddMinutes($mi)
    }
    if ($s -eq "어제") { return $now.Date.AddSeconds(-1) }
    if ($s -match '^(\d{4})[-./](\d{1,2})[-./](\d{1,2})\.?$') {
        try { return (Get-Date -Year ([int]$Matches[1]) -Month ([int]$Matches[2]) -Day ([int]$Matches[3]) -Hour 23 -Minute 59 -Second 59) } catch { return $null }
    }
    if ($s -match '^(\d{1,2})월(\d{1,2})일$') {
        try {
            $d = Get-Date -Year $now.Year -Month ([int]$Matches[1]) -Day ([int]$Matches[2]) -Hour 23 -Minute 59 -Second 59
            if ($d.Date -gt $now.Date) { $d = $d.AddYears(-1) }
            return $d
        } catch { return $null }
    }
    if ($s -match '^\d{1,2}:\d{2}$') { return $now }      # 오전/오후를 못 읽음 → 오늘 온 것으로 본다
    return $null
}

# 같은 표시를 "그 메시지가 가장 일찍 왔을 수 있는 시각"으로 바꾼다 (어제·날짜는 그날 0시)
function Parse-RowEarliest([string]$text, [datetime]$now) {
    $dt = Parse-RowTime $text $now
    if ($null -eq $dt) { return $null }
    $s = ($text -replace '\s', '')
    if ($s -match '^(오전|오후)') { return $dt }
    if ($s -match '^\d{1,2}:\d{2}$') { return $now.Date }
    return $dt.Date
}
# 최근 N일 안인지: "in"(확실히 안) / "out"(확실히 밖) / "edge"(날짜만 보여 확정할 수 없음) / "unknown"(못 읽음)
function Recent-Kind([string]$text, [datetime]$now, [datetime]$cutoff) {
    $late = Parse-RowTime $text $now
    if ($null -eq $late) { return "unknown" }
    $early = Parse-RowEarliest $text $now
    if ($early -ge $cutoff) { return "in" }
    if ($late -lt $cutoff) { return "out" }
    return "edge"
}

# 글자 조각(단어)들을 화면의 한 줄씩으로 묶고, 줄 끝의 시각 표시를 떼어 낸다
function Read-Rows($words, [double]$leftCut) {
    $ws = @($words | Where-Object { ($_.X + $_.W / 2) -ge $leftCut } | Sort-Object { $_.Y + $_.H / 2 })
    $lines = New-Object System.Collections.ArrayList
    $cur = $null
    foreach ($w in $ws) {
        $cy = $w.Y + $w.H / 2
        if ($cur -and ([math]::Abs($cy - $cur.Cy) -le [math]::Max(5, 0.55 * $cur.H))) { [void]$cur.Words.Add($w) }
        else {
            $cur = [pscustomobject]@{ Cy = $cy; H = $w.H; Words = (New-Object System.Collections.ArrayList) }
            [void]$cur.Words.Add($w); [void]$lines.Add($cur)
        }
    }
    $rows = @()
    foreach ($ln in $lines) {
        $lw = @($ln.Words | Sort-Object X)
        $time = ""; $cut = $lw.Count
        for ($k = [math]::Min(4, $lw.Count); $k -ge 1; $k--) {
            $tail = ((@($lw[($lw.Count - $k)..($lw.Count - 1)]) | ForEach-Object { $_.T }) -join "") -replace '\s', ''
            if ($tail -match $TimeRe) { $time = $tail; $cut = $lw.Count - $k; break }
        }
        $nw = @(); if ($cut -gt 0) { $nw = @($lw[0..($cut - 1)]) }
        $name = (($nw | ForEach-Object { $_.T }) -join " ")
        $alt = ""; if ($nw.Count -ge 2) { $alt = ((@($nw[1..($nw.Count - 1)]) | ForEach-Object { $_.T }) -join " ") }
        $x = 0; $x2 = 0
        if ($nw.Count -gt 0) { $x = $nw[0].X; $x2 = $nw[$nw.Count - 1].X + $nw[$nw.Count - 1].W }
        $rows += [pscustomobject]@{ Name = $name; Alt = $alt; Time = $time; X = $x; X2 = $x2; Y = $ln.Cy }
    }
    return ,$rows
}

# 검색 결과 줄들 가운데 그 방의 줄을 고른다. 첫 번째 결과를 무조건 고르지 않는다.
# 돌려주는 값: Row(고른 줄, 없으면 $null), Kind("exact"/"alias"/"trunc"/"fuzzy"/"ambig"/"none"), Why, Box(검색칸으로 본 줄), Cands
function Pick-Row($rows, [string]$room, [double]$boxLimit) {
    $c = @()
    foreach ($row in $rows) { $k = Best-Kind $row $room; if ($k) { $c += [pscustomobject]@{ Row = $row; Kind = $k } } }
    $box = $null
    $top = @($c | Where-Object { $_.Kind -eq "exact" } | Sort-Object { $_.Row.Y } | Select-Object -First 1)
    if ($top.Count -eq 1 -and $top[0].Row.Y -lt $boxLimit -and -not $top[0].Row.Time) {
        $box = $top[0]; $c = @($c | Where-Object { $_ -ne $box })     # 검색칸에 적힌 방 이름은 결과가 아니다
    }
    $out = [pscustomobject]@{ Row = $null; Kind = "none"; Why = "검색 결과에 같은 이름의 방이 없음"; Box = $box; Cands = $c }
    foreach ($kind in @("exact", "alias")) {
        $g = @($c | Where-Object { $_.Kind -eq $kind })
        if ($g.Count -eq 1) { $out.Row = $g[0].Row; $out.Kind = $kind; $out.Why = "이름이 같은 줄 1개"; return $out }
        if ($g.Count -ge 2) {
            $out.Kind = "ambig"
            $out.Why = ("같은 이름의 방이 {0}개 보여 고르지 않음 ({1})" -f $g.Count, ((@($g | ForEach-Object { "'" + $_.Row.Name + "' " + $_.Row.Time })) -join " / "))
            return $out
        }
    }
    $g = @($c | Where-Object { $_.Kind -eq "trunc" -or $_.Kind -eq "fuzzy" })
    if ($g.Count -eq 1) { $out.Row = $g[0].Row; $out.Kind = $g[0].Kind; $out.Why = "이름이 거의 같은 줄 1개"; return $out }
    if ($g.Count -ge 2) { $out.Why = "비슷한 이름이 여러 개라 고르지 않음" }
    return $out
}

# 내보낸 파일의 "첫 날짜 + 첫 메시지를 쓴 사람·시각". 같은 방이면 다음에도 같아야 한다.
function Head-Print($lines) {
    $date = ""
    foreach ($ln in @($lines)) {
        $t = ([string]$ln).Trim()
        if ($date -eq "") { if ($t -match '^-{5,}\s*(.+?)\s*-{5,}$') { $date = $Matches[1] }; continue }
        if ($t -match '^\[(.+?)\] \[(.+?)\]') { return ($date + "|" + $Matches[1] + "|" + $Matches[2]) }
    }
    return ""
}

if ($SelfTest) {
    $script:bad = 0
    function T($name, $got, $want) { if ("$got" -ne "$want") { $script:bad++; Write-Host "FAIL $name : got '$got' want '$want'" } else { Write-Host "ok   $name" } }
    $now = Get-Date -Year 2026 -Month 12 -Day 26 -Hour 22 -Minute 0 -Second 0
    T "norm" (Norm "[삼창수산×브랜잇] 업무방") "삼창수산브랜잇업무방"
    T "exact" (Match-Kind "장어 유통" "장어 유통") "exact"
    T "exact+count" (Match-Kind "장어 유통 4" "장어 유통") "exact"
    T "longer name is another room" (Match-Kind "장어 유통 관리팀" "장어 유통") ""
    T "marketing longer" (Match-Kind "삼창 마케팅 팀 회의" "삼창 마케팅 팀") ""
    T "case/space" (Match-Kind "삼창영어조합법인 S비엘비" "삼창영어조합법인 s비엘비") "exact"
    T "alias" (Match-Kind "주식회사 오름 이병주 본부장님(이병주)" "주식회사 오름 이병주 본부장님") "alias"
    T "trunc" (Match-Kind "주식회사 오름 이병주 본…" "주식회사 오름 이병주 본부장님") "trunc"
    T "fuzzy" (Match-Kind "삼창 마게팅 팀" "삼창 마케팅 팀") "fuzzy"
    T "short no fuzzy" (Match-Kind "도진" "도전!") ""
    T "title ok" (Title-Ok "주식회사 오름 이병주 본부장님(이병주)" "주식회사 오름 이병주 본부장님") "True"
    T "title other" (Title-Ok "장어 유통 관리팀" "장어 유통") "False"
    T "title count not ok" (Title-Ok "삼창2" "삼창") "False"
    T "time pm" (Parse-RowTime "오후 9:36" $now).ToString("MM-dd HH:mm") "12-26 21:36"
    T "time am12" (Parse-RowTime "오전12:05" $now).ToString("MM-dd HH:mm") "12-26 00:05"
    T "time yesterday" (Parse-RowTime "어제" $now).ToString("MM-dd HH:mm") "12-25 23:59"
    T "time date" (Parse-RowTime "2026-12-20" $now).ToString("MM-dd HH:mm") "12-20 23:59"
    T "time md" (Parse-RowTime "12월 31일" $now).ToString("yyyy-MM-dd") "2025-12-31"
    T "time junk" ($null -eq (Parse-RowTime "안녕하세요" $now)) "True"
    $cut = $now.AddDays(-3)      # 12-23 22:00
    T "recent today" (Recent-Kind "오후 9:36" $now $cut) "in"
    T "recent yesterday" (Recent-Kind "어제" $now $cut) "in"
    T "recent 2 days ago" (Recent-Kind "2026-12-24" $now $cut) "in"
    T "recent boundary day" (Recent-Kind "2026-12-23" $now $cut) "edge"
    T "recent boundary md" (Recent-Kind "12월 23일" $now $cut) "edge"
    T "recent old" (Recent-Kind "2026-12-22" $now $cut) "out"
    T "recent unreadable" (Recent-Kind "" $now $cut) "unknown"
    T "redact key" (Redact "x sk-abcDEF1234567890xyz y") "x [가림] y"
    T "redact long" (Redact "값 AbCd1234EfGh5678IjKl9012MnOp 끝") "값 [가림] 끝"
    T "redact keeps file" (Redact "성공 | 도전! | 자동_도전!_20261226-2136.txt") "성공 | 도전! | 자동_도전!_20261226-2136.txt"
    T "lev" (Lev "kitten" "sitting") "3"
    function W($t, $x, $y, $w) { [pscustomobject]@{ T = $t; X = $x; Y = $y; W = $w; H = 14 } }
    # 채팅 목록 한 화면: 왼쪽 메뉴 숫자(12)는 버려야 하고, 미리보기 줄은 방 이름이 아니다
    $list = @(
        (W "12" 20 110 20),
        (W "도전!" 80 100 40), (W "5" 124 101 8), (W "오후" 300 101 26), (W "9:36" 330 101 30),
        (W "네" 80 122 12), (W "알겠습니다" 96 122 60),
        (W "장어" 80 170 28), (W "유통" 112 170 28), (W "관리팀" 144 170 40), (W "어제" 320 171 26),
        (W "장어" 80 240 28), (W "유통" 112 240 28), (W "4" 146 241 8), (W "2026-12-20" 290 241 64),
        (W "주식회사" 80 310 50), (W "오름" 134 310 28), (W "이병주" 166 310 40), (W "본…" 210 310 24), (W "오전" 300 311 26), (W "8:02" 330 311 30)
    )
    $rows = Read-Rows $list 68
    T "rows count" $rows.Count 5
    T "row0 name" $rows[0].Name "도전! 5"
    T "row0 time" $rows[0].Time "오후9:36"
    T "row1 preview no time" $rows[1].Time ""
    T "row3 match" (Best-Kind $rows[3] "장어 유통") "exact"
    T "row2 not match" (Best-Kind $rows[2] "장어 유통") ""
    T "row4 trunc" (Best-Kind $rows[4] "주식회사 오름 이병주 본부장님") "trunc"
    # 검색 화면: 검색칸(y=95)에 방 이름이 적혀 있고, 첫 결과는 다른 방, 두 번째가 맞는 방
    $search = @(
        (W "장어" 90 95 28), (W "유통" 122 95 28),
        (W "장어" 80 170 28), (W "유통" 112 170 28), (W "관리팀" 144 170 40), (W "어제" 320 171 26),
        (W "장어" 80 240 28), (W "유통" 112 240 28), (W "4" 146 241 8), (W "오후" 300 241 26), (W "3:10" 330 241 30)
    )
    $p = Pick-Row (Read-Rows $search 68) "장어 유통" 135
    T "pick second result" $p.Row.Y 247
    T "pick kind" $p.Kind "exact"
    T "box found" $p.Box.Row.Y 102
    $dup = @(
        (W "아쿠아포닉스" 90 95 80),
        (W "아쿠아포닉스" 80 170 80), (W "7" 164 171 8), (W "오후" 300 171 26), (W "1:10" 330 171 30),
        (W "아쿠아포닉스" 80 240 80), (W "3" 164 241 8), (W "어제" 320 241 26)
    )
    $p = Pick-Row (Read-Rows $dup 68) "아쿠아포닉스" 135
    T "duplicate is ambiguous" $p.Kind "ambig"
    T "duplicate not picked" ($null -eq $p.Row) "True"
    $none = @((W "삼창영어조합법인" 90 95 110), (W "s비엘비" 204 95 50))
    $p = Pick-Row (Read-Rows $none 68) "삼창영어조합법인 s비엘비" 135
    T "only box -> none" $p.Kind "none"
    $al = @(
        (W "주식회사" 90 95 50), (W "오름" 144 95 28), (W "이병주" 176 95 40), (W "본부장님" 220 95 52),
        (W "주식회사" 80 170 50), (W "오름" 134 170 28), (W "이병주" 166 170 40), (W "본부장님(이병주)" 210 170 96), (W "오전" 320 171 26), (W "8:02" 350 171 30)
    )
    $p = Pick-Row (Read-Rows $al 68) "주식회사 오름 이병주 본부장님" 135
    T "alias picked" $p.Kind "alias"
    T "head print" (Head-Print @("도전! 님과 카카오톡 대화", "저장한 날짜 : 2026-12-26 21:36:10", "", "--------------- 2026년 1월 5일 월요일 ---------------", "[홍길동] [오후 3:02] 안녕하세요")) "2026년 1월 5일 월요일|홍길동|오후 3:02"
    T "head print empty" (Head-Print @("빈 방 님과 카카오톡 대화", "저장한 날짜 : 2026-12-26 21:36:10")) ""
    if ($script:bad -gt 0) { Write-Host "$($script:bad) FAILED"; exit 1 }
    Write-Host "ALL OK"; exit 0
}

# ===================== 여기부터 Windows 화면 조작 =====================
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
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, int dx, int dy, int d, UIntPtr e);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  public static System.Collections.Generic.List<IntPtr> Tops() {
    var r = new System.Collections.Generic.List<IntPtr>();
    EnumWindows(delegate(IntPtr h, IntPtr l) { if (IsWindowVisible(h)) r.Add(h); return true; }, IntPtr.Zero);
    return r;
  }
}
"@

$ExportDir  = Join-Path $Folder "내보내기"
$StatePath  = Join-Path $Folder "상태.json"
$LogPath    = Join-Path $PSScriptRoot "log.txt"
$MemoPath   = Join-Path $PSScriptRoot "state.json"        # 방마다 마지막으로 받은 시각과 대화 시작 부분
$ExcludePath = Join-Path $PSScriptRoot "exclude.txt"      # 여기 적힌 방은 열지 않는다
$TestRoomsPath = Join-Path $PSScriptRoot "test-rooms.txt"
$HoldDir    = Join-Path $PSScriptRoot "확인필요"            # 다른 방일 수 있는 파일을 따로 두는 곳
$DiagDir    = Join-Path $PSScriptRoot "diag"
$MainTitles = @("카카오톡", "KakaoTalk")
$Sentinel   = "~kakao-export~"
$Loud       = ($Test -or $Failed -or $Check -or $SaveProbe -or $KeyProbe)
$script:MainHandle = [IntPtr]::Zero
$script:SearchHandle = [IntPtr]::Zero
$script:ChatHandle = [IntPtr]::Zero
$script:Scale = 1.0
$script:Ocr = $null
$script:OcrNote = ""
$script:BoxMode = "select"     # 검색칸 비우는 방식: select(전체 선택 후 바꿔 넣기) / count(넣은 글자 수만큼만 지우기)
$script:BoxLen = 0
$script:Wrong = @()
$script:Why = ""
$script:Blind = $false
$script:LastKind = ""
$script:MainNote = ""
$script:Diag = ""
$script:DialogBehind = $false
$script:ForceBlind = $false
$script:OcrHits = 0
$script:OcrMiss = 0
$script:Similar = @()
$script:ShotNo = 0
$script:CheckOut = New-Object System.Collections.ArrayList

function Log($status, $room, $msg) {
    $line = Redact ("{0} | {1} | {2} | {3}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $status, $room, $msg)
    Add-Content -Path $LogPath -Value $line -Encoding UTF8
    if ($Loud) { Write-Host $line }
}
function Say($text) { $t = Redact ([string]$text); Write-Host $t; [void]$script:CheckOut.Add($t) }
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
function IsChatFg { ($script:ChatHandle -ne [IntPtr]::Zero) -and ((Fg) -eq $script:ChatHandle) }
function IsDialog { (FgIsKakao) -and ((FgClass) -eq "#32770") }
function IsPopup  { (FgIsKakao) -and ((Fg) -ne $script:MainHandle) -and ((Fg) -ne $script:ChatHandle) -and (((FgTitle) -eq "") -or ($MainTitles -contains (FgTitle)) -or ((FgClass) -eq "#32770")) }
# 검색 화면: 메인 창이거나, 메인 창에서 Ctrl+F 를 누른 직후 뜬 카카오톡 창
function IsSearch { (FgIsKakao) -and ((FgClass) -ne "#32770") -and (((Fg) -eq $script:MainHandle) -or ((Fg) -eq $script:SearchHandle)) }
function WaitFor([scriptblock]$cond, [double]$sec) {
    $end = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $end) { if (& $cond) { return $true }; Start-Sleep -Milliseconds 100 }
    return $false
}
function FgInfo { "제목='{0}' 종류='{1}' 카카오톡={2} 메인={3}" -f (FgTitle), (FgClass), (FgIsKakao), ((Fg) -eq $script:MainHandle) }
function Dbg($step) { if ($Loud) { Write-Host ("   [{0}] {1}" -f $step, (FgInfo)) } }
function Keys($k) { [System.Windows.Forms.SendKeys]::SendWait($k); Start-Sleep -Milliseconds 110 }
function Px([double]$v) { [int][math]::Round($v * $script:Scale) }
function HTitle($h) { $b = New-Object System.Text.StringBuilder 512; [void][KWin]::GetWindowText($h, $b, 512); $b.ToString() }
function HClass($h) { $b = New-Object System.Text.StringBuilder 256; [void][KWin]::GetClassName($h, $b, 256); $b.ToString() }
# 화면에 보이는 카카오톡 창 전부 (앞에 있지 않은 창 포함)
function KakaoWins {
    $ids = @(Get-Process -Name KakaoTalk -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
    $out = @()
    foreach ($h in [KWin]::Tops()) {
        $procId = 0; [void][KWin]::GetWindowThreadProcessId($h, [ref]$procId)
        if ($ids -contains [int]$procId) { $out += $h }
    }
    return ,$out
}
function KakaoWinsText {
    $list = KakaoWins
    return ((@($list | ForEach-Object { $r = WinRect $_; "'{0}'/{1}/{2}x{3}" -f (HTitle $_), (HClass $_), ($r.Right - $r.Left), ($r.Bottom - $r.Top) })) -join ", ")
}
function Find-Dialog { $list = KakaoWins; return (@($list | Where-Object { (HClass $_) -eq "#32770" }) | Select-Object -First 1) }
# 저장 창을 기다린다. 창이 열렸는데 앞으로 나오지 않은 경우에는 앞으로 가져온다.
function Wait-Dialog([double]$sec) {
    if (WaitFor { IsDialog } $sec) { return $true }
    $d = Find-Dialog
    if ($null -ne $d) {
        [void][KWin]::SetForegroundWindow($d)
        if (WaitFor { IsDialog } 2) { $script:DialogBehind = $true; return $true }
    }
    return $false
}
function WinRect($h) { $r = New-Object KRect; [void][KWin]::GetWindowRect($h, [ref]$r); return $r }

# 클립보드: 쓰지 못하면 붙여넣기를 하지 않는다 (사용자가 복사해 둔 내용이 카카오톡에 붙지 않도록)
function ClipSet([string]$t) {
    for ($i = 0; $i -lt 3; $i++) { try { Set-Clipboard -Value $t; return } catch { Start-Sleep -Milliseconds 150 } }
    throw "클립보드를 쓸 수 없음"
}
function ClipGet { try { $t = Get-Clipboard -Raw; if ($null -eq $t) { return "" }; return ([string]$t).TrimEnd("`r", "`n") } catch { return "" } }

function Grab($h) {
    $r = WinRect $h
    $w = $r.Right - $r.Left; $ht = $r.Bottom - $r.Top
    if ($w -le 0 -or $ht -le 0) { return $null }
    $bmp = New-Object System.Drawing.Bitmap $w, $ht
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size); $g.Dispose()
    return $bmp
}
# 시험·점검 때만: 앞에 있는 창을 그림으로 남긴다 (이 PC 의 diag 폴더에만 저장)
function Shot($name) {
    if (-not $Loud) { return }
    try {
        New-Item -ItemType Directory -Force -Path $DiagDir | Out-Null
        $bmp = Grab (Fg); if ($null -eq $bmp) { return }
        $script:ShotNo++
        $bmp.Save((Join-Path $DiagDir ("{0:00}-{1}.png" -f $script:ShotNo, $name))); $bmp.Dispose()
    } catch {}
}

# 화면 배율(125%, 150% …)을 재고, 글자가 선명하게 찍히도록 실제 화소 기준으로 바꾼다
function Init-Dpi($h) {
    try {
        $r0 = WinRect $h
        [void][KWin]::SetThreadDpiAwarenessContext([IntPtr](-4))
        $r1 = WinRect $h
        $w0 = $r0.Right - $r0.Left; $w1 = $r1.Right - $r1.Left
        if ($w0 -gt 0 -and $w1 -gt 0) {
            $s = [math]::Round($w1 / $w0, 2)
            if ($s -ge 0.9 -and $s -le 4) { $script:Scale = $s }
        }
    } catch { $script:Scale = 1.0 }
}

# Windows 에 들어 있는 글자 인식(OCR). 한국어가 없으면 쓰지 않는다.
function Init-Ocr {
    $step = "준비"
    try {
        $step = "Windows 런타임 불러오기"
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
        $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
        $null = [Windows.Foundation.IAsyncOperation`1, Windows.Foundation, ContentType = WindowsRuntime]
        $null = [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Foundation, ContentType = WindowsRuntime]
        $null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime]
        $null = [Windows.Storage.Streams.RandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
        # 비동기 결과를 기다리는 도우미(AsTask)를 이름을 고정하지 않고 찾는다
        $step = "AsTask 찾기"
        $script:AsTask = $null
        $asm = [AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq "System.Runtime.WindowsRuntime" } | Select-Object -First 1
        $types = @()
        if ($asm) { $types = @($asm.GetType("System.WindowsRuntimeSystemExtensions")) + @($asm.GetExportedTypes()) }
        foreach ($t in $types) {
            if ($null -eq $t) { continue }
            $m = $t.GetMethods() | Where-Object {
                $_.Name -eq 'AsTask' -and $_.IsStatic -and $_.IsGenericMethod -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
            } | Select-Object -First 1
            if ($m) { $script:AsTask = $m; break }
        }
        if ($null -eq $script:AsTask) { throw "AsTask 도우미를 찾지 못함" }
        $step = "한국어 인식기 만들기"
        $langs = @([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages)
        $ko = $langs | Where-Object { ([string]$_.LanguageTag).ToLowerInvariant().StartsWith("ko") } | Select-Object -First 1
        if ($null -eq $ko) {
            $script:OcrNote = "Windows 에 한국어 글자 인식이 설치되어 있지 않음 (설치된 언어: " + ((@($langs | ForEach-Object { $_.LanguageTag })) -join ", ") + ")"
            return
        }
        $script:Ocr = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($ko)
        if ($null -eq $script:Ocr) { $script:OcrNote = "한국어 글자 인식기를 만들지 못함" }
    } catch { $script:Ocr = $null; $script:OcrNote = "글자 인식을 쓸 수 없음 [" + $step + "]: " + $_.Exception.Message }
}
function Await($op, [Type]$type) {
    $task = $script:AsTask.MakeGenericMethod($type).Invoke($null, @($op))
    if (-not $task.Wait(15000)) { throw "글자 인식 시간 초과" }
    return $task.Result
}
# 창 하나를 찍어 글자 조각 목록으로 돌려준다 (좌표는 창 왼쪽 위 기준). 못 읽으면 $null
function Ocr-Window($h) {
    if ($null -eq $script:Ocr) { return $null }
    $tmp = Join-Path $env:TEMP "kakao_export_ocr.png"
    try {
        $bmp = Grab $h; if ($null -eq $bmp) { return $null }
        $zoom = 2.0; if ($script:Scale -ge 1.5) { $zoom = 1.5 }
        $bw = [int]($bmp.Width * $zoom); $bh = [int]($bmp.Height * $zoom)
        $big = New-Object System.Drawing.Bitmap $bw, $bh
        $g = [System.Drawing.Graphics]::FromImage($big)
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.DrawImage($bmp, 0, 0, $bw, $bh); $g.Dispose(); $bmp.Dispose()
        $big.Save($tmp, [System.Drawing.Imaging.ImageFormat]::Png); $big.Dispose()
        $file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($tmp)) ([Windows.Storage.StorageFile])
        $stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
        $dec = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $sb = Await ($dec.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $res = Await ($script:Ocr.RecognizeAsync($sb)) ([Windows.Media.Ocr.OcrResult])
        $words = @()
        foreach ($ln in $res.Lines) {
            foreach ($w in $ln.Words) {
                $b = $w.BoundingRect
                $words += [pscustomobject]@{ T = [string]$w.Text; X = $b.X / $zoom; Y = $b.Y / $zoom; W = $b.Width / $zoom; H = $b.Height / $zoom }
            }
        }
        try { $stream.Dispose() } catch {}
        return ,$words
    } catch {
        $script:OcrNote = "글자 인식 실패: " + $_.Exception.Message
        return $null
    } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
}

# 화면에 보이는 카카오톡 창 가운데 메인 창(제목이 "카카오톡"인 가장 큰 창)을 찾는다. 앞에 있지 않아도 찾는다.
function Find-Main {
    $best = $null; $area = 0
    foreach ($h in (KakaoWins)) {
        if ((HClass $h) -eq "#32770") { continue }
        if ($MainTitles -notcontains (HTitle $h)) { continue }
        $r = WinRect $h; $w = $r.Right - $r.Left; $ht = $r.Bottom - $r.Top
        if ($w -lt 200 -or $ht -lt 300) { continue }
        if (($w * $ht) -gt $area) { $area = $w * $ht; $best = $h }
    }
    return $best
}
function Focus-Win($h) {
    if ((Fg) -eq $h) { return $true }
    if ([KWin]::IsIconic($h)) { [void][KWin]::ShowWindow($h, 9) }
    [void][KWin]::SetForegroundWindow($h)
    if (WaitFor { (Fg) -eq $h } 0.6) { return $true }
    # Windows 가 창 전환을 막을 때: Alt 키를 누른 상태로 다시 요청하면 허용된다
    [KWin]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
    [void][KWin]::SetForegroundWindow($h)
    [KWin]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
    return (WaitFor { (Fg) -eq $h } 0.8)
}
function Show-Main {
    $h = $script:MainHandle
    if (($h -ne [IntPtr]::Zero) -and [KWin]::IsWindowVisible($h)) { if (Focus-Win $h) { return $true } }
    # 이미 화면에 떠 있는 메인 창을 먼저 찾는다 (다시 실행하면 앞으로 나오지 않는 경우가 있음)
    $m = Find-Main
    if ($null -ne $m) { if (Focus-Win $m) { $script:MainHandle = $m; return $true } }
    # 트레이로 숨은 경우: 카카오톡을 다시 실행해 메인 창을 띄운다
    $p = Get-Process -Name KakaoTalk -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $p) { $script:MainNote = "카카오톡 프로세스 없음"; return $false }
    Start-Process -FilePath $p.Path
    $script:MainHandle = [IntPtr]::Zero
    if (WaitFor { IsMain } 6) { $script:MainHandle = Fg; return $true }
    $m = Find-Main
    if ($null -ne $m) { if (Focus-Win $m) { $script:MainHandle = $m; return $true } }
    $list = KakaoWins
    $script:MainNote = ("앞 창 종류='{0}' 카카오톡={1}, 보이는 카카오톡 창 {2}개, 메인 창 후보 {3}" -f (FgClass), (FgIsKakao), @($list).Count, $(if ($null -ne $m) { "있으나 앞으로 못 가져옴" } else { "없음" }))
    return $false
}
function Click-At([int]$x, [int]$y, [switch]$Double) {
    [void][KWin]::SetCursorPos($x, $y); Start-Sleep -Milliseconds 60
    [KWin]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); [KWin]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
    if ($Double) { Start-Sleep -Milliseconds 70; [KWin]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); [KWin]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero) }
}
# 메인 창 왼쪽 세로 메뉴의 아이콘을 누른다 (60 = 친구, 118 = 채팅)
function Click-Tab($y) {
    $r = WinRect $script:MainHandle
    Click-At ($r.Left + (Px 33)) ($r.Top + (Px $y))
    Start-Sleep -Milliseconds 300
}
function Wheel([int]$notches) {
    $d = 120; if ($notches -lt 0) { $d = -120 }
    for ($i = 0; $i -lt [math]::Abs($notches); $i++) { [KWin]::mouse_event(0x0800, 0, 0, $d, [UIntPtr]::Zero); Start-Sleep -Milliseconds 25 }
}
# 잘못 열린 창을 기록하고 닫는다
function Close-Wrong {
    if ((FgIsKakao) -and ((Fg) -ne $script:MainHandle) -and ((FgClass) -ne "#32770")) {
        $t = FgTitle
        if ($t -ne "") { $script:Wrong += $t }
        Keys "{ESC}"
        Start-Sleep -Milliseconds 400
    }
}

# 검색칸에 방 이름을 넣는다. 예전처럼 백스페이스를 80번 누르지 않는다(빈 칸에서 경고음이 났던 원인).
# 칸 전체를 선택해 바꿔 넣고, 칸에 든 글자를 다시 읽어 방 이름과 같은지 확인한다.
function Put-Query([string]$text) {
    $script:SearchHandle = [IntPtr]::Zero
    Keys "^f"
    Start-Sleep -Milliseconds 250
    if (-not (FgIsKakao) -or ((FgClass) -eq "#32770")) { return $false }
    $script:SearchHandle = Fg
    if ($script:BoxMode -eq "select") {
        ClipSet $text
        Keys "{END}"; Keys "+{HOME}"; Keys "^v"
        Start-Sleep -Milliseconds 120
        ClipSet $Sentinel
        Keys "{END}"; Keys "+{HOME}"; Keys "^c"
        Start-Sleep -Milliseconds 80
        $got = ClipGet
        Keys "{END}"
        if ($got -eq $text) { $script:BoxLen = $text.Length; return $true }
        $script:BoxMode = "count"
        if ($got -ne $Sentinel -and $got.Length -gt 0 -and $got.Length -le 200) {
            Keys ("{BS " + $got.Length + "}")                 # 읽힌 글자 수만큼만 지운다
        } else {
            Keys "{BS 60}"                                    # 칸을 읽을 수 없는 PC: 이 한 번만 넉넉히 지운다
        }
        ClipSet $text; Keys "^v"; $script:BoxLen = $text.Length
        if ($Loud) { Say "      (검색칸 전체 선택이 되지 않아 글자 수를 세어 지우는 방식으로 바꿈)" }
        return $true
    }
    Keys "{END}"
    if ($script:BoxLen -gt 0) { Keys ("{BS " + $script:BoxLen + "}") }
    ClipSet $text; Keys "^v"; $script:BoxLen = $text.Length
    return $true
}
# 검색칸을 비워 채팅 목록이 전부 보이게 한다
function Clear-Box {
    if (-not (Show-Main)) { return }
    Keys "^f"
    Start-Sleep -Milliseconds 200
    if (-not (FgIsKakao) -or ((FgClass) -eq "#32770")) { return }
    if ($script:BoxMode -eq "select") {
        ClipSet $Sentinel
        Keys "{END}"; Keys "+{HOME}"; Keys "^c"
        Start-Sleep -Milliseconds 80
        $got = ClipGet
        if ($got -ne $Sentinel -and $got.Length -gt 0) { Keys "{DEL}" } else { Keys "{END}" }
    } elseif ($script:BoxLen -gt 0) { Keys "{END}"; Keys ("{BS " + $script:BoxLen + "}") }
    $script:BoxLen = 0
    Start-Sleep -Milliseconds 250
}
function LeftCut { if ((Fg) -eq $script:MainHandle) { return (68 * $script:Scale) }; return 0 }

# 채팅 목록을 위에서부터 읽어, 등록된 방마다 "마지막 메시지 시각"을 찾는다. 방은 열지 않는다.
# 돌려주는 값: Ok(판정을 믿을 수 있는지), Done(충분히 아래까지 읽었는지), Seen(방 -> 시각/글자), Pages, Lines, Times
function Scan-List($roomList, [datetime]$now, [datetime]$cutoff) {
    $out = [pscustomobject]@{ Ok = $false; Done = $false; Seen = @{}; Pages = 0; Lines = 0; Times = 0; Note = "" }
    if ($null -eq $script:Ocr) { $out.Note = $script:OcrNote; return $out }
    if (-not (Show-Main)) { $out.Note = "카카오톡 메인 창을 열지 못함"; return $out }
    Click-Tab 118
    Clear-Box
    if (-not (IsSearch)) { $out.Note = "채팅 목록 화면이 아님"; return $out }
    $r = WinRect $script:MainHandle
    $w = $r.Right - $r.Left; $ht = $r.Bottom - $r.Top
    [void][KWin]::SetCursorPos($r.Left + [int]($w * 0.6), $r.Top + [int]($ht * 0.55))
    Wheel 40; Start-Sleep -Milliseconds 500
    $step = 1; $prevSig = ""; $prevRows = $null
    for ($page = 0; $page -lt 60; $page++) {
        if (-not ((Fg) -eq $script:MainHandle)) { $out.Note = "읽는 도중 다른 창이 앞에 옴"; break }
        $words = Ocr-Window $script:MainHandle
        if ($null -eq $words) { $out.Note = $script:OcrNote; break }
        Shot ("list-{0}" -f $page)
        $rows = Read-Rows $words (68 * $script:Scale)
        $sig = ((@($rows | ForEach-Object { $_.Name })) -join "|")
        if ($page -gt 0 -and $sig -eq $prevSig) { $out.Done = $true; break }       # 더 내려가지 않음 = 목록 끝
        $out.Pages++; $out.Lines += $rows.Count
        $pageTimes = @()
        foreach ($row in $rows) {
            $dt = $null; if ($row.Time) { $dt = Parse-RowTime $row.Time $now }
            if ($null -ne $dt) { $pageTimes += $dt; $out.Times++ }
            foreach ($room in $roomList) {
                $kind = Best-Kind $row $room
                if (-not $kind) { continue }
                $old = $out.Seen[$room]
                if ($null -eq $old -or ($null -ne $dt -and ($null -eq $old.Time -or $dt -gt $old.Time))) {
                    $out.Seen[$room] = [pscustomobject]@{ Time = $dt; Text = $row.Time; Name = $row.Name; Kind = $kind }
                }
            }
        }
        # 화면 아래쪽 세 줄이 모두 기준 시각보다 오래됐으면 그 아래는 볼 필요가 없다 (목록은 최신순)
        if ($page -ge 1 -and $pageTimes.Count -ge 3) {
            $tail = @($pageTimes | Select-Object -Last 3)
            if (@($tail | Where-Object { $_ -ge $cutoff }).Count -eq 0) { $out.Done = $true; break }
        }
        if ($page -eq 1 -and $null -ne $prevRows) {
            # 한 칸 굴렸을 때 몇 화소 움직였는지 재어, 다음부터는 화면의 절반쯤씩 넘긴다
            $dy = 0
            foreach ($a in $prevRows) {
                if ((Norm $a.Name).Length -lt 3) { continue }
                $b = @($rows | Where-Object { $_.Name -eq $a.Name })
                if ($b.Count -eq 1 -and @($prevRows | Where-Object { $_.Name -eq $a.Name }).Count -eq 1) { $dy = $a.Y - $b[0].Y; if ($dy -gt 2) { break } }
            }
            if ($dy -gt 2) { $step = [int][math]::Max(1, [math]::Min(12, [math]::Floor(0.5 * $ht / $dy))) }
        }
        $prevSig = $sig; $prevRows = $rows
        Wheel (-1 * $step); Start-Sleep -Milliseconds 350
    }
    Wheel 60; Start-Sleep -Milliseconds 300
    $out.Ok = ($out.Times -ge 3)
    if (-not $out.Ok -and -not $out.Note) { $out.Note = "채팅 목록의 시각을 읽지 못함" }
    return $out
}

# 지금 보이는 탭에서 방 이름을 검색하고, 이름이 같은 줄을 골라 연다.
# 돌려주는 값: "OPEN"(맞는 방이 열림) / "WRONG"(다른 방이 열려 닫음) / "NONE"(못 찾음) / "AMBIG"(같은 이름 여러 개) / "DRY"(점검: 열지 않음)
function Find-And-Open([string]$room, [string]$tag, [switch]$Dry) {
    $queries = @($room)
    $first = @($room -split '\s+' | Where-Object { $_ })[0]
    if ($first -and $first -ne $room -and (Norm $first).Length -ge 3) { $queries += $first }     # 못 찾으면 앞 단어로 한 번 더
    $qn = 0
    foreach ($q in $queries) {
        $qn++
        if (-not (Put-Query $q)) { return "NONE" }
        Start-Sleep -Milliseconds 700
        if (-not (IsSearch)) {
            if ((FgIsKakao) -and ((FgClass) -ne "#32770") -and ((FgTitle) -eq "")) { $script:SearchHandle = Fg }
            else { Dbg "$tag 검색 중 다른 창"; Close-Wrong; return "NONE" }
        }
        Dbg "$tag 검색"; Shot ("search-{0}-{1}" -f $tag, $qn)
        $win = Fg
        $words = Ocr-Window $win
        $pick = $null; $blind = $false
        if ($null -eq $words -or @($words).Count -lt 5 -or $script:ForceBlind) {
            $blind = $true; $script:Blind = $true        # 글자 인식을 못 쓰는 PC: 예전 방식(첫 결과 + 제목 확인)
        } else {
            $res = Pick-Row (Read-Rows $words (LeftCut)) $room (135 * $script:Scale)
            $script:Why = $res.Why
            $rn = Norm $room; $bd = 999; $bt = $false; $rowsAll = Read-Rows $words (LeftCut)
            foreach ($rw in $rowsAll) {
                if ($res.Box -and $rw -eq $res.Box.Row) { continue }
                $cn = (Norm $rw.Name) -replace '\d+$', ''
                if ($cn.Length -lt 2) { continue }
                $d = Lev $cn $rn
                if ($d -lt $bd) { $bd = $d; $bt = [bool]$rw.Time }
            }
            $script:Diag = ("질문 {0}번째, 읽은 줄 {1}개, 검색칸 글자 {2}, 가장 가까운 줄과 글자 차이 {3}/{4} (그 줄 시각 {5}), 판정 {6}" -f $qn, @($rowsAll).Count, $(if ($res.Box) { "읽힘" } else { "안 읽힘" }), $bd, $rn.Length, $(if ($bt) { "있음" } else { "없음" }), $res.Kind)
            if ($Loud) {
                if ($res.Box) { Say ("      검색칸으로 본 줄: y={0:0}" -f $res.Box.Row.Y) }
                foreach ($c in $res.Cands) { Say ("      후보: '{0}' 시각='{1}' y={2:0} ({3})" -f $c.Row.Name, $c.Row.Time, $c.Row.Y, $c.Kind) }
                Say ("      판단: {0}" -f $res.Why)
            }
            $script:LastKind = $res.Kind
            if ($res.Kind -eq "ambig") { return "AMBIG" }
            if ($null -eq $res.Row) {
                if ($qn -eq 1) {
                    $fn = Norm $first
                    $script:Similar = @($res.Cands | ForEach-Object { $_.Row.Name })
                    $allRows = Read-Rows $words (LeftCut)
                    if ($fn.Length -ge 3) { $script:Similar += @($allRows | Where-Object { $_.Y -ge (135 * $script:Scale) -and $_.Time -and (Norm $_.Name).Contains($fn) } | ForEach-Object { $_.Name }) }
                }
                continue
            }
            $pick = $res.Row
        }
        if ($Dry) {
            $script:LastKind = "picked"; if ($blind) { $script:LastKind = "blind" }
            if ($blind) { Say "      화면 글자를 읽지 못함: 기본 실행에서는 이 방을 열지 않습니다" }
            return "DRY"
        }
        if ($blind -and -not $script:Forced) { $script:Why = "검색 결과 화면을 읽지 못해 열지 않음"; return "UNSURE" }
        if ($pick) {
            $r = WinRect $win
            Click-At ($r.Left + [int](($pick.X + $pick.X2) / 2)) ($r.Top + [int]$pick.Y) -Double
        } else { Keys "{ENTER}" }
        $opened = { (FgIsKakao) -and ((Fg) -ne $script:MainHandle) -and ((Fg) -ne $script:SearchHandle) -and ((FgClass) -ne "#32770") -and ((FgTitle) -ne "") }
        if (-not (WaitFor $opened 3)) {
            if ($pick -and (IsSearch)) { Keys "{ENTER}"; [void](WaitFor $opened 3) }       # 더블클릭으로 안 열리면 고른 줄에서 Enter
        }
        if (-not (& $opened)) { Dbg "$tag 창이 열리지 않음"; return "NONE" }
        $t = FgTitle
        if (Title-Ok $t $room) {
            $script:ChatHandle = Fg
            if ($pick) { $script:OcrHits++ }
            if ((Norm $t) -ne (Norm $room)) { Log "참고" $room ("창 제목 '{0}' 을(를) 같은 방으로 봄" -f $t) }
            return "OPEN"
        }
        Dbg "$tag 다른 방"
        Close-Wrong
        return "WRONG"
    }
    return "NONE"
}

# 열린 대화방을 Ctrl+S 로 저장한다. 성공하면 $null, 아니면 사유. 같은 방을 다시 열어 반복하지 않는다.
function Save-Room([string]$room, [datetime]$started) {
    Start-Sleep -Milliseconds 500
    if (-not (IsChatFg)) {
        $seen0 = FgInfo
        if (IsPopup) { Keys "{ESC}"; Start-Sleep -Milliseconds 300 }
        [void][KWin]::SetForegroundWindow($script:ChatHandle)
        Start-Sleep -Milliseconds 500
        if (-not (IsChatFg)) { return "방이 열린 직후 다른 창이 앞에 옴 (" + $seen0 + ")" }
        Log "참고" $room ("방 위에 다른 창이 떠 있었음: " + $seen0)
    }
    $chatClass = FgClass
    if ($SaveProbe) {
        # 진단만: Ctrl+S 뒤에 어떤 창이 뜨는지 적고, 저장 창이 뜨면 취소한다. 파일은 만들지 않는다.
        $cr = WinRect $script:ChatHandle
        Say ("      방 창: 종류={0}, 크기={1}x{2}" -f $chatClass, ($cr.Right - $cr.Left), ($cr.Bottom - $cr.Top))
        Say ("      Ctrl+S 전 카카오톡 창: " + (KakaoWinsText))
        Keys "^s"
        $t0 = Get-Date
        foreach ($ms in @(400, 600, 1000, 2000, 2000)) {
            Start-Sleep -Milliseconds $ms
            Say ("      {0:0.0}초 뒤 앞 창: {1}" -f ((Get-Date) - $t0).TotalSeconds, (FgInfo))
            if (IsDialog) { break }
        }
        Say ("      Ctrl+S 뒤 카카오톡 창: " + (KakaoWinsText))
        Shot "saveprobe"
        $d = Find-Dialog
        if (IsDialog) { Say "      결과: 저장 창이 열리고 앞에 나옴 (정상)"; Keys "{ESC}" }
        elseif ($null -ne $d) {
            Say "      결과: 저장 창이 열렸지만 앞으로 나오지 않음"
            [void][KWin]::SetForegroundWindow($d); Start-Sleep -Milliseconds 500
            if (IsDialog) { Keys "{ESC}" }
        }
        elseif (IsPopup) { Say "      결과: 저장 창 대신 다른 안내 창이 뜸"; Keys "{ESC}" }
        else { Say "      결과: 저장 창이 생기지 않음" }
        Start-Sleep -Milliseconds 500
        [void][KWin]::SetForegroundWindow($script:ChatHandle)
        [void](WaitFor { IsChatFg } 2)
        if (IsChatFg) { Keys "{ESC}" }
        return "PROBE"
    }
    $safe = ($room -replace '[\\/:*?"<>|]', '_')
    $name = "자동_{0}_{1}.txt" -f $safe, (Get-Date -Format "yyyyMMdd-HHmm")
    $path = Join-Path $ExportDir $name
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    Keys "^s"
    if (-not (Wait-Dialog 5)) {
        $seen1 = FgInfo
        Dbg "저장 창 안 뜸(1차)"; Shot "nosave"
        if (IsPopup) { Keys "{ESC}"; Start-Sleep -Milliseconds 300 }      # 방 위에 뜬 안내 창이 키를 가로챈 경우
        [void][KWin]::SetForegroundWindow($script:ChatHandle)
        Start-Sleep -Milliseconds 900
        if (IsChatFg) { Keys "^s" }
        if (-not (Wait-Dialog 6)) {
            $seen2 = FgInfo
            if (IsChatFg) { Keys "{ESC}" }
            return ("방은 열렸으나 내보내기(저장) 창이 열리지 않음 [방 창 종류={0}; 1차 {1}; 2차 {2}]" -f $chatClass, $seen1, $seen2)
        }
        Log "참고" $room "저장 창이 두 번째 시도에서 열림"
    }
    if ($script:DialogBehind) { Log "참고" $room "저장 창이 뒤에 열려 앞으로 가져옴"; $script:DialogBehind = $false }
    ClipSet $path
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
    [void](WaitFor { IsChatFg } 2)
    if (IsChatFg) { Keys "{ESC}" }              # 대화방 창 닫기
    if (-not $ok) { return "파일이 저장되지 않음" }
    # 대상 검증: 지난번에 받은 대화와 시작 부분이 같아야 같은 방이다
    $head = ""
    try { $head = Head-Print (Get-Content -LiteralPath $path -TotalCount 80 -Encoding UTF8) } catch {}
    $memo = $script:Memo[$room]
    if ($memo -and $memo.head -and $head -and ($memo.head -ne $head)) {
        New-Item -ItemType Directory -Force -Path $HoldDir | Out-Null
        Move-Item -LiteralPath $path -Destination (Join-Path $HoldDir $name) -Force
        return "받은 대화의 시작 부분이 지난번과 달라 다른 방일 수 있음. 파일을 auto-export\확인필요 로 옮기고 정리에는 넣지 않음"
    }
    $script:Memo[$room] = @{ last = $started.ToString("s"); head = $head }
    Get-ChildItem -LiteralPath $ExportDir -Filter ("자동_{0}_*.txt" -f $safe) |
        Where-Object { $_.Name -ne $name } | Remove-Item -Force   # 이 도구가 만든 이전 파일만 정리
    Log "성공" $room $name
    return $null
}

# 방 하나: 채팅 탭에서 찾고, 없을 때만 다른 탭을 본다. 창을 여는 횟수는 방마다 최대 2번.
function Export-Room([string]$room, [switch]$Dry) {
    $script:Wrong = @(); $script:Why = ""; $script:Similar = @()
    $methods = @("채팅 아이콘", "친구 아이콘", "Ctrl+Tab")
    if ($Dry) { $methods = @("채팅 아이콘") }
    $n = 0; $opens = 0; $last = "방을 찾지 못함"; $left = $false
    $started = Get-Date
    try {
        foreach ($m in $methods) {
            $n++
            if ($opens -ge 2) { break }
            if ($m -eq "Ctrl+Tab" -and -not $script:Blind) { break }      # 글자 인식이 되면 화면에 없는 방을 더 찾지 않는다
            if (-not (Show-Main)) { return "NOMAIN" }
            if ($m -eq "채팅 아이콘") { Click-Tab 118 }
            elseif ($m -eq "친구 아이콘") { Click-Tab 60; $left = $true }
            else { Keys "^{TAB}"; $left = $true }
            if (-not (IsMain)) { Close-Wrong; continue }
            $r = Find-And-Open $room "$n" -Dry:$Dry
            if ($r -eq "DRY") { return $null }
            if ($r -eq "UNSURE") { $last = $script:Why; break }
            if ($r -eq "AMBIG") { $last = $script:Why + ". 카카오톡에서 한쪽 방 이름을 바꿔 구분해 주세요"; break }
            if ($r -eq "WRONG") { $opens++; $last = "이름이 다른 방이 열려 닫음"; continue }
            if ($r -eq "NONE") { continue }
            $opens++
            $s = Save-Room $room $started
            if ($null -eq $s) {
                if ($Loud) { Write-Host "   -> 성공 (방법: $m)" }
                if ($n -gt 1) { Log "참고" $room "찾은 방법: $m" }
                return $null
            }
            return $s
        }
    } finally {
        if ($left -and (Show-Main)) { Click-Tab 118 }       # 다른 탭을 봤으면 채팅 탭으로 되돌린다
    }
    $extra = ""
    if ($script:Wrong.Count -gt 0) { $extra += ", 대신 열렸던 창: " + (($script:Wrong | Select-Object -Unique) -join " / ") }
    if ($script:Similar.Count -gt 0) { $extra += ", 화면에 보인 비슷한 이름: " + (($script:Similar | Select-Object -Unique -First 4) -join " / ") }
    return "$last$extra"
}

function Load-Memo {
    $m = @{}
    if (Test-Path -LiteralPath $MemoPath) {
        try {
            $j = Get-Content -LiteralPath $MemoPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.rooms.PSObject.Properties) { $m[$p.Name] = @{ last = [string]$p.Value.last; head = [string]$p.Value.head } }
        } catch {}
    }
    return $m
}
function Save-Memo {
    try { (@{ rooms = $script:Memo } | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath $MemoPath -Encoding UTF8 } catch {}
}
function Read-List($path) {
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    return @(Get-Content -LiteralPath $path -Encoding UTF8 | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ -and -not $_.StartsWith("#") })
}

# ---- 시작 ----
# 예전 로그에 비밀값처럼 보이는 글자가 남아 있으면 가리고, 로그가 너무 길면 최근 것만 남긴다
if (Test-Path -LiteralPath $LogPath) {
    try {
        $old = @(Get-Content -LiteralPath $LogPath -Encoding UTF8)
        $new = @($old | ForEach-Object { Redact ([string]$_) })
        if ($new.Count -gt 3000) { $new = @($new | Select-Object -Last 3000) }
        if (($new -join "`n") -cne ($old -join "`n")) { Set-Content -LiteralPath $LogPath -Value $new -Encoding UTF8 }
    } catch {}
}
if (-not (Test-Path -LiteralPath $StatePath)) { Log "중단" "-" "상태.json 없음: $StatePath"; exit 1 }
$state = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
$registered = @($state."업무_대화방" | Where-Object { $_ } | Select-Object -Unique)
$excluded = Read-List $ExcludePath
$rooms = @($registered | Where-Object { $excluded -notcontains $_ })
$skippedEx = $registered.Count - $rooms.Count
$forced = $false
$script:Forced = $false
if ($Only) { $rooms = @($rooms | Where-Object { $_ -eq $Only }); $forced = $true }
elseif ($Failed -or $Check -or $SaveProbe) {
    $want = Read-List $TestRoomsPath
    $missing = @($want | Where-Object { $rooms -notcontains $_ })
    $testRooms = @($rooms | Where-Object { $want -contains $_ })           # 등록되지 않은 방은 시험에서도 열지 않는다
    if ($Failed -or $SaveProbe) { $rooms = $testRooms; $forced = $true }
}
elseif ($Test) { $rooms = @($rooms | Select-Object -First 1); $forced = $true }
elseif ($All) { $forced = $true }
if ($rooms.Count -eq 0 -and -not $Check -and -not $KeyProbe) { Log "중단" "-" "열 방이 없음 (업무_대화방 목록 또는 test-rooms.txt 확인)"; exit 1 }
if ((Fg) -eq [IntPtr]::Zero) { Log "중단" "-" "화면이 잠겨 있거나 꺼져 있음"; exit 1 }
if (-not (Get-Process -Name KakaoTalk -ErrorAction SilentlyContinue)) { Log "중단" "-" "카카오톡이 실행 중이 아님"; exit 1 }
New-Item -ItemType Directory -Force -Path $ExportDir | Out-Null

$script:Memo = Load-Memo
# 처음 쓰는 PC: 이미 받아 둔 파일이 있으면 그 시각과 대화 시작 부분을 기준으로 삼는다
foreach ($room in $registered) {
    if ($script:Memo[$room]) { continue }
    $safe = ($room -replace '[\\/:*?"<>|]', '_')
    $f = @(Get-ChildItem -LiteralPath $ExportDir -Filter ("자동_{0}_*.txt" -f $safe) -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1)
    if ($f.Count -eq 1) {
        $head = ""; try { $head = Head-Print (Get-Content -LiteralPath $f[0].FullName -TotalCount 80 -Encoding UTF8) } catch {}
        $script:Memo[$room] = @{ last = $f[0].LastWriteTime.AddMinutes(-1).ToString("s"); head = $head }
    }
}

$clip = $null; try { $clip = Get-Clipboard -Raw } catch {}
$runStart = Get-Date
$okCount = 0; $failCount = 0; $skipCount = 0; $streak = 0; $unsure = @{}; $probeCount = 0
$modeName = "최근 $Days 일 안에 메시지가 있는 방만"
if ($KeyProbe) { $modeName = "키 시험(방을 열지 않음)" } elseif ($Check) { $modeName = "점검(방을 열지 않음)" } elseif ($Only) { $modeName = "한 방" } elseif ($SaveProbe) { $modeName = "저장 창 진단(저장하지 않음)" } elseif ($Failed) { $modeName = "시험 목록" } elseif ($Test) { $modeName = "첫 방 시험" } elseif ($All) { $modeName = "전체" }
Log "시작" "-" ("등록 {0}개, 제외 {1}개, 방식: {2}" -f $registered.Count, $skippedEx, $modeName)
try {
    if (-not (Show-Main)) { Log "중단" "-" ("카카오톡 메인 창을 열지 못함 (실행/로그인/잠금모드 확인) [" + $script:MainNote + "]"); exit 1 }
    Init-Dpi $script:MainHandle
    Init-Ocr
    if ($Loud) { Say ("화면 배율 {0}, 글자 인식: {1}" -f $script:Scale, $(if ($script:Ocr) { "사용 가능" } else { "사용 불가 - " + $script:OcrNote })) }

    if ($KeyProbe) {
        # 방을 열지 않는다. 검색칸에서 쓰는 키를 2초 간격으로 하나씩 눌러, 어느 키에서 경고음이 나는지 듣는다.
        # 복사 결과로 각 키가 실제로 무엇을 했는지도 함께 잰다.
        Click-Tab 118
        $probe = "가나다"
        $steps = @(
            @("1", "Ctrl+F (검색칸으로)", "^f", ""), @("2", "Ctrl+C (빈 칸에서 복사)", "^c", "copy"),
            @("3", "Ctrl+V (시험 글자 붙여넣기)", "^v", "paste"), @("4", "Ctrl+C (선택 없이 복사)", "^c", "copy"),
            @("5", "Ctrl+F (검색칸에 있는 채로 다시)", "^f", ""), @("6", "Ctrl+C (Ctrl+F 뒤 복사)", "^c", "copy"),
            @("7", "End", "{END}", ""), @("8", "Shift+Home (전체 선택)", "+{HOME}", ""), @("9", "Ctrl+C (선택 뒤 복사)", "^c", "copy"),
            @("10", "Delete (선택한 글자 지우기)", "{DEL}", ""), @("11", "End (빈 칸)", "{END}", ""),
            @("12", "Shift+Home (빈 칸)", "+{HOME}", ""), @("13", "Backspace (빈 칸)", "{BS}", "")
        )
        $got = @{}
        foreach ($st in $steps) {
            if (-not ((FgIsKakao) -and ((FgClass) -ne "#32770"))) { Say ("   {0}번 전에 카카오톡이 앞에 있지 않아 멈춤: 앞 창 종류={1}" -f $st[0], (FgClass)); break }
            Say ("   {0}번: {1}" -f $st[0], $st[1])
            if ($st[3] -eq "copy") { ClipSet $Sentinel }
            if ($st[3] -eq "paste") { ClipSet $probe }
            Keys $st[2]
            if ($st[3] -eq "copy") {
                Start-Sleep -Milliseconds 150; $c = ClipGet
                $got[$st[0]] = $(if ($c -eq $probe) { "시험 글자 전체" } elseif ($c -eq $Sentinel -or $c -eq "") { "복사된 것 없음" } else { "다른 글자 {0}자" -f $c.Length })
                Say ("        복사 결과: " + $got[$st[0]])
            }
            Start-Sleep -Milliseconds 2000
        }
        if ($got["9"] -ne "시험 글자 전체") { Keys "{END}"; Keys "{BS 3}" }       # 지워지지 않았으면 시험 글자 3자만 지운다
        Say ""
        Say "[요약: 방 이름 없음]"
        Say ("   처음 칸에 다른 글자가 남아 있었는가: " + $got["2"])
        Say ("   Ctrl+F 를 다시 누르면 칸의 글자가 전체 선택되는가: " + $(if ($got["6"] -eq "시험 글자 전체") { "예" } else { "아니오 (" + $got["6"] + ")" }))
        Say ("   End, Shift+Home 으로 전체 선택이 되는가: " + $(if ($got["9"] -eq "시험 글자 전체") { "예" } else { "아니오 (" + $got["9"] + ")" }))
        Say "   경고음이 난 번호: (들으신 번호를 적어 주세요)"
        Set-Content -LiteralPath (Join-Path $PSScriptRoot "key-test-summary.txt") -Value $script:CheckOut -Encoding UTF8
        Log "완료" "-" "키 시험만 함 (방을 열지 않음)"
        Write-Host ""; Write-Host "끝났습니다. key-test-summary.txt 에 저장되었습니다."
        exit 0
    }

    # ---- 새 메시지가 있는 방 고르기 ----
    $targets = $rooms
    $script:Forced = [bool]$All
    $unsure = @{}                       # 방 -> 확인하지 못한 이유 (이 방들은 열지 않는다)
    if (-not $All) {
        $now = Get-Date
        $cutoff = $now.AddDays(-1 * $Days)       # 이 시각 이후에 메시지가 있었던 방만 연다
        $cand = $rooms
        $newRooms = @(); $scan = $null
        if ($cand.Count -gt 0) {
            $scan = Scan-List $cand $now $cutoff
            foreach ($room in $cand) {
                if (-not $scan.Ok) { $unsure[$room] = "채팅 목록을 읽지 못함 (" + $scan.Note + ")"; continue }
                $s = $scan.Seen[$room]
                if ($null -eq $s) { if (-not $scan.Done) { $unsure[$room] = "목록을 끝까지 읽지 못했고 이 방이 보이지 않음" }; continue }
                if ($s.Kind -eq "fuzzy") {
                    $fd = Lev ((Norm $s.Name) -replace '\d+$', '') (Norm $room)
                    $unsure[$room] = ("목록의 '{0}' 이(가) 이 방인지 확실하지 않음 [글자 차이 {1}/{2}]" -f $s.Name, $fd, (Norm $room).Length); continue
                }
                $rk = Recent-Kind $s.Text $now $cutoff
                if ($rk -eq "unknown") { $unsure[$room] = "이 방의 마지막 메시지 시각을 읽지 못함"; continue }
                if ($rk -eq "edge") { $unsure[$room] = ("목록에 날짜 '{0}' 만 보여 {1}일(72시간) 안인지 확정할 수 없음" -f $s.Text, $Days); continue }
                if ($rk -eq "in") { $newRooms += $room }
            }
        }
        if ($Check) {
            Say ""
            Say "[1] 채팅 목록 읽기 (방을 열지 않음)"
            if ($null -eq $scan) { Say "   대상 방이 없음" }
            else {
                Say ("   읽은 화면 {0}쪽, 줄 {1}개, 시각이 읽힌 줄 {2}개, 끝까지 읽음: {3} {4}" -f $scan.Pages, $scan.Lines, $scan.Times, $scan.Done, $scan.Note)
                Say ("   최근 {1}일 안에 메시지가 있어 열 방 {0}개" -f $newRooms.Count, $Days)
                foreach ($room in $newRooms) {
                    $s = $scan.Seen[$room]; $tx = "목록에서 못 봄"; if ($s) { $tx = "목록 시각 '" + $s.Text + "'" }
                    Say ("     - {0}  ({1})" -f $room, $tx)
                }
                $quiet = @($cand | Where-Object { ($newRooms -notcontains $_) -and -not $unsure.ContainsKey($_) })
                Say ("   최근 {1}일 안에 메시지가 없어 열지 않을 방 {0}개" -f $quiet.Count, $Days)
                foreach ($room in $quiet) {
                    $s = $scan.Seen[$room]; $tx = "최근 목록에 없음"; if ($s) { $tx = "목록 시각 '" + $s.Text + "'" }
                    Say ("     - {0}  ({1})" -f $room, $tx)
                }
            }
            Say ("   확인 불가라 열지 않을 방 {0}개" -f $unsure.Count)
            foreach ($room in $unsure.Keys) { Say ("     - {0}  ({1})" -f $room, $unsure[$room]) }
            Say ""
            Say "[2] 검색 시험 (방을 열지 않음): test-rooms.txt 의 방"
            $tally = @{}; $diags = @()
            if ($missing.Count -gt 0) { Say ("   등록 목록에 없어 건너뜀: " + ($missing -join ", ")) }
            foreach ($room in $testRooms) {
                Say ("   - {0}" -f $room)
                $script:LastKind = "none"; $script:Diag = "화면을 읽지 못함"
                $e = Export-Room $room -Dry
                $diags += $script:Diag
                if ($e) { Say ("      결과: {0}" -f $e) }
                if (-not $tally.ContainsKey($script:LastKind)) { $tally[$script:LastKind] = 0 }
                $tally[$script:LastKind]++
            }
            # 이름이 들어가지 않는 요약: 이 부분만 전달해도 된다
            $sum = @()
            $sum += ("글자 인식: {0}" -f $(if ($script:Ocr) { "사용 가능" } else { "사용 불가 - " + $script:OcrNote }))
            $sum += ("화면 배율: {0}" -f $script:Scale)
            if ($scan) { $sum += ("목록: {0}쪽, 줄 {1}개, 시각 읽힌 줄 {2}개, 끝까지 읽음 {3}, 믿을 수 있음 {4}" -f $scan.Pages, $scan.Lines, $scan.Times, $scan.Done, $scan.Ok) }
            $sum += ("등록 방 {0}개 가운데: 열 방 {1}, 열지 않을 방 {2}, 확인 불가 {3}" -f $rooms.Count, $newRooms.Count, ($rooms.Count - $newRooms.Count - $unsure.Count), $unsure.Count)
            $why = @{}
            foreach ($k in $unsure.Keys) { $w = ($unsure[$k] -replace "'[^']*'", "''" -replace '\(.*\)', ''); if (-not $why.ContainsKey($w)) { $why[$w] = 0 }; $why[$w]++ }
            foreach ($k in $why.Keys) { $sum += ("  확인 불가 사유: {0} = {1}개" -f $k.Trim(), $why[$k]) }
            $sum += ("검색 시험 {0}개: 한 줄 고름 {1}, 같은 이름 여러 개 {2}, 못 찾음 {3}, 화면 못 읽음 {4}" -f $testRooms.Count, ([int]$tally["picked"]), ([int]$tally["ambig"]), ([int]$tally["none"]), ([int]$tally["blind"]))
            $di = 0; foreach ($d in $diags) { $di++; $sum += ("  검색 시험 {0}번: {1}" -f $di, $d) }
            $sum += ("검색칸 방식: {0}" -f $(if ($script:BoxMode -eq "select") { "전체 선택 후 바꿔 넣기 (확인됨)" } else { "전체 선택이 안 되어 글자 수만큼 지우기" }))
            Say ""; Say "[요약: 방 이름 없음]"
            foreach ($ln in $sum) { Say ("   " + $ln) }
            Set-Content -LiteralPath (Join-Path $PSScriptRoot "check-summary.txt") -Value $sum -Encoding UTF8
            Clear-Box
            Set-Content -LiteralPath (Join-Path $PSScriptRoot "check-result.txt") -Value $script:CheckOut -Encoding UTF8
            Log "완료" "-" "점검만 함 (방을 열지 않음)"
            Write-Host ""; Write-Host "끝났습니다. check-result.txt (전체) 와 check-summary.txt (방 이름 없는 요약) 가 저장되었습니다."
            exit 0
        }
        $targets = @($rooms | Where-Object { $newRooms -contains $_ })
        $skipCount = $rooms.Count - $targets.Count - $unsure.Count
        foreach ($room in $unsure.Keys) { Log "확인불가" $room ($unsure[$room] + " - 열지 않음") }
        if ($Loud) { foreach ($room in @($rooms | Where-Object { ($targets -notcontains $_) -and -not $unsure.ContainsKey($_) })) { Log "열지않음" $room ("최근 {0}일 안에 메시지가 없음" -f $Days) } }
        Log "판정" "-" ("최근 {3}일 안에 메시지가 있어 열 방 {0}개, 없어서 열지 않는 방 {1}개, 확인 불가 {2}개" -f $targets.Count, $skipCount, $unsure.Count, $Days)
    }

    $done = 0
    foreach ($room in $targets) {
        $err = $null
        if ($SaveProbe) { Say ("   - {0}" -f $room) }
        try { $err = Export-Room $room } catch { $err = "오류: " + $_.Exception.Message }
        if ($err -eq "PROBE") { $probeCount++; $done++; continue }
        if ($err -eq "NOMAIN") { $err = "카카오톡 메인 창을 열지 못함 (실행/로그인/잠금모드 확인)"; $streak++ } else { $streak = 0 }
        if ($err) { Log "실패" $room $err; $failCount++ } else { $okCount++ }
        $done++
        if ($done % 5 -eq 0) { Save-Memo }
        if ($streak -ge 2) { Log "중단" "-" "카카오톡 창을 연속 2회 열지 못해 나머지 방을 건너뜀"; break }
        Start-Sleep -Milliseconds 200
        if ((-not $Loud) -and ($done % 5 -eq 0)) { Write-Host ("{0}/{1} ..." -f $done, $targets.Count) }
    }
    if ($targets.Count -gt 0) { try { Clear-Box } catch {} }
    if ($SaveProbe) {
        foreach ($room in $unsure.Keys) { Say ("   - {0}: 확인 불가라 열지 않음 ({1})" -f $room, $unsure[$room]) }
        Say ("저장 창 진단 {0}개 방, 열지 않은 방 {1}개" -f $probeCount, ($rooms.Count - $probeCount))
        Set-Content -LiteralPath (Join-Path $PSScriptRoot "save-test-result.txt") -Value $script:CheckOut -Encoding UTF8
    }
} finally {
    Save-Memo
    try { if ($clip) { Set-Clipboard -Value $clip } else { Set-Clipboard -Value " " } } catch {}
    $clip = $null
}
$sec = [int]((Get-Date) - $runStart).TotalSeconds
Log "완료" "-" ("성공 {0}, 실패 {1}, 최근 메시지 없어 열지 않음 {2}, 확인 불가로 열지 않음 {5}, 걸린 시간 {3}분 {4}초" -f $okCount, $failCount, $skipCount, [int][math]::Floor($sec / 60), ($sec % 60), $unsure.Count)
if ($Loud) { Write-Host ""; Write-Host "끝났습니다. 위 결과를 확인하세요." }
