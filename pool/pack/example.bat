@echo off
rem An example start of the Shear mainnet pool from this pack. Copy it, change what you need,
rem and run it: it sets the usual settings and starts shear-pool.cmd, the pack's launcher, which
rem also names the proof verifier this pack carries. README.txt names every setting.
rem
rem Start the Sentinel node on this machine first, from the same release, with --own-peer
rem 127.0.0.1. The pool dials it on its mainnet peer port, 30303.
setlocal

rem The pool's own folders: in your own local application data folder.
set "STATE=%LOCALAPPDATA%\shear-pool"
if not exist "%STATE%\verify" mkdir "%STATE%\verify"
if not exist "%STATE%\stats" mkdir "%STATE%\stats"

set "SHEAR_SENTINEL=127.0.0.1:30303"
set "SHEAR_STRATUM=3333"
set "SHEAR_STATS=127.0.0.1:8088"
set "SHEAR_VERIFY_DIR=%STATE%\verify"
set "SHEAR_STATS_DIR=%STATE%\stats"

rem Behind the TLS front (deploy\nginx-stratum-tls.conf), which tells the pool each miner's address:
rem set "SHEAR_STRATUM_PROXY=v1"
rem The host name the public reaches this pool at:
rem set "SHEAR_POOL_HOST=<your pool host name>"
rem A pool with a fee: 50, 100, 150 or 200 (hundredths of a percent), your claim-key tag (96 hex,
rem from your wallet), and a folder kept as a wallet is kept:
rem set "SHEAR_FEE_BPS=100"
rem set "SHEAR_FEE_TAG=<your claim-key tag>"
rem set "SHEAR_FEE_DIR=%STATE%\fee"

call "%~dp0shear-pool.cmd" %*
exit /b %ERRORLEVEL%
