@echo off
echo KakaoTalk SAVE-WINDOW test: saves nothing. Do not touch keyboard or mouse for about 1 minute.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0kakao_export.ps1" -SaveProbe
pause
