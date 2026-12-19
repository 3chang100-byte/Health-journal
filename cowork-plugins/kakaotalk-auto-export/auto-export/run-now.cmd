@echo off
echo KakaoTalk export running: do not touch keyboard or mouse.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0kakao_export.ps1"
echo Done. See log.txt
pause
