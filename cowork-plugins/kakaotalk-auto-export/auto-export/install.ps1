# Windows 작업 스케줄러에 카카오톡 자동 내보내기를 등록한다 (관리자 권한 불필요)
param([string]$Time = "05:30")
$script = Join-Path $PSScriptRoot "kakao_export.ps1"
$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument ("-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"{0}`"" -f $script)
$trigger = New-ScheduledTaskTrigger -Daily -At $Time
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 45)
Register-ScheduledTask -TaskName "KakaoTalkAutoExport" -Action $action -Trigger $trigger -Settings $settings -Force | Out-Null
Write-Host "등록했습니다: 매일 $Time 에 카카오톡 업무 대화방을 내보냅니다."
Write-Host "시간을 바꾸려면 install.cmd 를 메모장으로 열어 05:30 을 고친 뒤 다시 실행하세요."
