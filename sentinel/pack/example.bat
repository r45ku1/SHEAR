@echo off
rem Shear Sentinel: start a node of mainnet (shear-mainnet-q1) with the settings below.
rem
rem   1. Put the folder the node keeps its chain in after DATADIR= below.
rem   2. Save this file and double-click it.
rem
rem Other nodes reach this one on port 30303 (mainnet), on every address of this machine; with
rem --proxy, on this machine only (--listen names another address or port). WALLET_LISTEN is
rem where wallets on this machine read the chain (mainnet port 44044); 0.0.0.0:44044 serves
rem wallets on other machines too. shear-sentinel.cmd --help lists every option. Stop the node
rem with Ctrl+C.
setlocal

set "DATADIR=paste-your-data-folder-here"
set "WALLET_LISTEN=127.0.0.1:44044"

if "%DATADIR:~0,10%"=="paste-your" goto :editdatadir
call "%~dp0shear-sentinel.cmd" --datadir "%DATADIR%" --wallet-listen %WALLET_LISTEN%
goto :done

:editdatadir
echo Open %~nx0 in Notepad and put the folder the node keeps its chain in after DATADIR=
pause
exit /b 2

:done
set "rc=%ERRORLEVEL%"
echo.
echo The node stopped (code %rc%).
pause
exit /b %rc%
