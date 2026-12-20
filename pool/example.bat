@echo off
rem The Shear pool on mainnet (shear-mainnet-q1), started from this source tree with Node.js.
rem
rem   1. Start the pool's Shear Sentinel node of mainnet with --own-peer naming the address
rem      the pool comes from (127.0.0.1 when both run on this machine).
rem   2. Put that node's peer address after SENTINEL= below, as host:port (mainnet port
rem      30303; 127.0.0.1:30303 when the node runs on this machine).
rem   3. Put a private folder for the proof verifier's work files after VERIFY_DIR= below.
rem   4. Save this file and double-click it.
rem
rem VERIFIER names the proof verifier program (shear-qr-binius-spend.exe) when it is not in
rem this source tree. STRATUM is the port miners reach the pool on. src\main.js lists the
rem other settings (a fee, the stats service, the seeds); pool\README.md tells how each is used.
setlocal

set "SENTINEL=paste-your-sentinel-host-here:30303"
set "VERIFY_DIR=paste-your-verify-folder-here"
set "VERIFIER="
set "STRATUM=3333"

if not exist "%~dp0src\main.js" goto :missing
if "%SENTINEL:~0,10%"=="paste-your" goto :editsentinel
if "%VERIFY_DIR:~0,10%"=="paste-your" goto :editverify
cd /d "%~dp0.."
set "SHEAR_NETWORK=shear-mainnet-q1"
set "SHEAR_SENTINEL=%SENTINEL%"
set "SHEAR_VERIFY_DIR=%VERIFY_DIR%"
set "SHEAR_STRATUM=%STRATUM%"
if not "%VERIFIER%"=="" set "SHEAR_QR_VERIFIER=%VERIFIER%"
node pool\src\main.js
set "rc=%ERRORLEVEL%"
echo.
echo The pool stopped (code %rc%).
pause
exit /b %rc%

:missing
echo %~nx0: src\main.js is not beside it; run the copy in the pool folder of the source tree. 1>&2
pause
exit /b 1

:editsentinel
echo Open %~nx0 in Notepad and put the peer address of the pool's Sentinel node after SENTINEL= (host:port)
pause
exit /b 2

:editverify
echo Open %~nx0 in Notepad and put a private folder for the verifier's work files after VERIFY_DIR=
pause
exit /b 2
