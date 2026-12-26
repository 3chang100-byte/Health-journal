@echo off
echo KakaoTalk KEY test: opens NO chat room. Listen for the beep and note the step number. About 30 seconds.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0kakao_export.ps1" -KeyProbe
pause
