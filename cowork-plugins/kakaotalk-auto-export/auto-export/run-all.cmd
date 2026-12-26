@echo off
echo KakaoTalk export (ALL rooms, about 10 minutes): do not touch keyboard or mouse until it finishes.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0kakao_export.ps1" -All
echo Done. See log.txt
pause
