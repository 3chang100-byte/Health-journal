@echo off
echo KakaoTalk export test (first room only): do not touch keyboard or mouse for about 20 seconds.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0kakao_export.ps1" -Test
pause
