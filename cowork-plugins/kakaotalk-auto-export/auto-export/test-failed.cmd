@echo off
echo KakaoTalk export test (rooms in test-rooms.txt): do not touch keyboard or mouse for about 1 minute.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0kakao_export.ps1" -Failed
pause
