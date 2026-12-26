@echo off
echo KakaoTalk CHECK: opens NO chat room. Do not touch keyboard or mouse for about 1 minute.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0kakao_export.ps1" -Check
pause
