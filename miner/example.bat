@echo off
REM Example launch for Shear-Miner 1.1 (Windows, runtime SHA-NI/AVX2 dispatch).
REM Free to use: no miner fee (1.0 was the last build that took a cut).
REM Sends this miner's own hashes/hashrate on each share.
REM 1 hash = 1 tx. No pool is named here: put the pool's host:port after POOL=.
REM 1) Replace YOUR_SHE1 in LOGIN with your she1 silent ID or ssa1 dest.
REM 2) Change .worker to a unique name per box.
REM 3) Set THREADS to this machine's logical CPUs (no 256 farm cap).

set "POOL=paste-the-pool-host-here:port"
set "LOGIN=YOUR_SHE1.worker"
set "THREADS=8"

cd /d "%~dp0"

if not exist "Shear-Miner.exe" (
  echo Shear-Miner.exe missing. Unpack Shear-Miner-1.1-windows.zip first.
  pause
  exit /b 1
)
if "%POOL:~0,14%"=="paste-the-pool" goto :editpool
if "%LOGIN:~0,9%"=="YOUR_SHE1" goto :editlogin

REM Edit the lines above, then double-click this file (or run it from cmd):
Shear-Miner.exe --pool %POOL% --user %LOGIN% --threads %THREADS%

pause
exit /b

:editpool
echo Open example.bat in Notepad and put the pool's host:port after POOL=
pause
exit /b 2

:editlogin
echo Open example.bat in Notepad and replace YOUR_SHE1 after LOGIN=
pause
exit /b 2
