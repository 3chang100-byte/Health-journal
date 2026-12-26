@echo off
echo KakaoTalk export (rooms updated in the last 3 days): do not touch keyboard or mouse until it finishes.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0kakao_export.ps1"
echo Done. See log.txt
pause
