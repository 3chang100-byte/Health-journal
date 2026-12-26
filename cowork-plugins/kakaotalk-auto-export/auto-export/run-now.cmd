@echo off
echo KakaoTalk export (rooms with new messages only): do not touch keyboard or mouse until it finishes.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0kakao_export.ps1"
echo Done. See log.txt
pause
