@echo off
rem Shear Sentinel: start a node of mainnet (shear-mainnet-q1) with the settings below.
rem
rem   1. Put the folder the node keeps its chain in after DATADIR= below.
rem   2. Save this file and double-click it.
rem
rem LISTEN is where other nodes reach this one (mainnet port 30303). WALLET_LISTEN is where
rem wallets on this machine read the chain (mainnet port 44044); 0.0.0.0:44044 serves wallets
rem on other machines too. shear-sentinel.cmd --help lists every option. Stop the node with
rem Ctrl+C.
setlocal

set "DATADIR=paste-your-data-folder-here"
set "LISTEN=0.0.0.0:30303"
set "WALLET_LISTEN=127.0.0.1:44044"

if "%DATADIR:~0,10%"=="paste-your" goto :editdatadir
call "%~dp0shear-sentinel.cmd" --datadir "%DATADIR%" --listen %LISTEN% --wallet-listen %WALLET_LISTEN%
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
