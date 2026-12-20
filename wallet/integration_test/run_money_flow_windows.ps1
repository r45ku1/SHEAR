# Money-flow GUI leg on the laptop's Windows desktop wallet (Option 1):
# money_flow_gui_test.dart in PROFILE (`flutter drive --profile -d windows`
# with the standard integration_test driver; the frame gate judges profile
# and release only), against the net
# node/tests/real_path/fixtures/money_flow_serve.mjs serves on the pool.
# -DebugBuild runs `flutter test` in debug instead: the frame gate then
# prints "FRAME GATE: debug build, not measured" and fails.
# Windows PowerShell 5.1. Run from anywhere; it works in the wallet folder
# next to this script.
#
#   1. checks the arguments, the tools (flutter, ssh, scp) and free memory
#      (>= -MinFreeMB, 1.5 GB by default);
#   2. makes the run's own temp folder (the seed copy and the session file
#      live there; it is deleted in finally);
#   3. picks free 127.0.0.1 ports (a port-0 listener, closed at once);
#   4. opens `ssh -N -L 127.0.0.1:<local>:127.0.0.1:<remote> <alias>` for the
#      fixture's proxy port (and its probe port), the alias from the user's
#      ssh config (never an address), and records the ssh process id;
#   5. checks the tunnel answers GET /stats, then copies the seed file with
#      `scp <alias>:<path>` into the temp folder;
#   6. runs the test; free memory is polled every 5 s and the run is stopped
#      (whole process tree) if it falls below -MinFreeMB, after
#      -DriveLimitMin, or if the tunnel exits and cannot be restored on the
#      same ports in 30 s (rc 4, with ssh's last line); a restored drop is
#      said as a TUNNEL DROP line and counted in the report; the app's peak
#      working set (PeakWorkingSet64 of shear_wallet.exe from this wallet's
#      build folder) is polled with it;
#   7. prints the check lines, the frame table, run time, peak memory used
#      on the laptop and MONEY_FLOW_MEM for the app;
#   finally: stops ssh by its recorded id and deletes the temp folder.
#
# -DryRun does steps 1-3, prints each step, and exits 0 without contacting
# any host.
#
# Options, each "-Name value" (or -Name:value), and the two switches; the
# names and defaults are in the table below, read by Read-RunnerOptions.
$ErrorActionPreference = 'Stop'
# r46e (CA P3-1, PA46e-2, PSA46e-H1, FUX46e P3-2): an error nothing handled
# ended the run with PowerShell's own error view: the message (a cmdlet names
# the path it could not find) and "At <full script path>:<line>", past the
# filter. The filter is loaded first, before any other statement; if it does
# not load, the run stops with fixed words. From there on:
#   - the main try below has a catch: one REFUSED line, the message through
#     Hide-HostAddress and no position text, rc 2 as Stop-Run; the finally
#     still stops the tunnel, deletes the temp folder and prints the RC line;
#   - the trap ends the run the same way on an error outside that try (or
#     inside its finally).
# -Mode is checked in step 1 (a ValidateSet made PowerShell report a bad value
# itself, before the filter was loaded).
# Hide-HostAddress and Get-NoSummaryTail: every ssh, scp and drive-log line
# this runner prints goes through them (one copy for every runner, round 46).
try { . (Join-Path $PSScriptRoot 'run_host_filter.ps1') } catch { Write-Output 'MONEY_FLOW_WINDOWS REFUSED: run_host_filter.ps1 did not load'; exit 2 }
trap { Write-Output (Hide-HostAddress "MONEY_FLOW_WINDOWS REFUSED: $($_.Exception.Message)"); exit 2 }
# r46e: a parameter typed [int] or [switch] made PowerShell refuse a bad value
# itself, in its own error view, before the trap above existed.
# r46f (PA46f-3, CA46f-2): so did ANY declared parameter given no value
# ("-Bob" as the last word), with this script's full path. The script
# declares no parameters: every option is read from $args by
# Read-RunnerOptions (run_host_filter.ps1), here, after the trap. Names and
# values are as before (whole names only, no short forms; nothing is
# positional); the switches also as -Name:$true / -Name:$false. A missing or
# bad value, a name given twice or an argument that is not known is kept in
# $argFault and refused as step 1's first check, through Stop-Run.
$opt = Read-RunnerOptions $args ([ordered]@{
  Alias = 'shear-pool'
  RemoteRpcPort = 0
  RemoteProbePort = 0
  RemoteSeedPath = ''
  Bob = ''
  Mode = 'own-node'
  SendShe = '0.1'
  AliceSpendable = ''
  CheckpointB64 = ''
  Flutter = 'flutter'
  MinFreeMB = 1536
  DriveLimitMin = 60
  KeepLog = ''
  DebugBuild = $false
  DryRun = $false
})
foreach ($n in @($opt.Keys)) { Set-Variable -Name $n -Value $opt[$n] }

# Windows PowerShell 5.1 turns a native command's stderr lines into
# ErrorRecords; with 'Stop' the first one would end the script before its
# finally. Every native call lowers it for that call only.
# r46e: with 'Continue', a native command's stderr that is not redirected
# goes straight to the console, past the filter (taskkill names a process
# id). Every call below sends it somewhere: 2>&1 into text that is printed
# through the filter, 2>$null, or *> a file or $null.
function Invoke-Native([scriptblock]$Call) {
  $saved = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { & $Call } finally { $ErrorActionPreference = $saved }
}

# r46d (PA46d-3, PSA46d-H2, FUX46d P3-2): every line this runner prints that
# carries a value (-Flutter as a full path, -Alias before it is checked, a
# tool's answer) goes through Hide-HostAddress whole: in Write-Step and
# Stop-Run, and at each Write-Output below. A line of fixed words needs no
# filter. A dry run therefore shows its loopback addresses as <host>.
function Write-Step([string]$text) { Write-Output "MONEY_FLOW_WINDOWS $(Hide-HostAddress $text)" }
function Stop-Run([string]$why) { Write-Output "MONEY_FLOW_WINDOWS REFUSED: $(Hide-HostAddress $why)"; $script:rc = 2; exit 2 }
function Get-FreeMB { [int]((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1024) }

function Get-FreeLoopbackPort {
  $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
  try {
    $l.Start()
    return ([System.Net.IPEndPoint]$l.LocalEndpoint).Port
  } finally {
    $l.Stop()
  }
}

function Test-LoopbackPort([int]$port) {
  $c = New-Object System.Net.Sockets.TcpClient
  try {
    $c.Connect('127.0.0.1', $port)
    return $true
  } catch {
    return $false
  } finally {
    $c.Close()
  }
}

function Format-Arg([string]$a) { if ($a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a } }

$wallet = Split-Path -Parent $PSScriptRoot
$test = 'integration_test/money_flow_gui_test.dart'
$sshPid = $null
$runDir = $null
$savedTemp = $env:TEMP
$savedTmp = $env:TMP
$rc = 1
$t0 = Get-Date
try {
  # ---- 1. Arguments, tools, memory.
  Write-Step "step 1: arguments (alias $Alias, mode $Mode)"
  if ($argFault) { Stop-Run $argFault }
  if ($Alias -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { Stop-Run 'the alias must be an ssh config host name, not an address or option' }
  if ($Alias -match '^\d+(\.\d+){3}$' -or $Alias.Contains(':')) { Stop-Run 'the alias must be an ssh config host name, not an address' }
  if ($Mode -ne 'own-node' -and $Mode -ne 'bare') { Stop-Run '-Mode is own-node or bare' }
  if ($DryRun) {
    if ($RemoteRpcPort -le 0) { $RemoteRpcPort = 1; Write-Step 'step 1: -RemoteRpcPort not given (dry-run placeholder)' }
    if (-not $RemoteSeedPath) { $RemoteSeedPath = 'run-dir/alice.seed'; Write-Step 'step 1: -RemoteSeedPath not given (dry-run placeholder)' }
    if (-not $Bob) { $Bob = 'ssa1dryrun'; Write-Step 'step 1: -Bob not given (dry-run placeholder)' }
  }
  if ($RemoteRpcPort -le 0 -or $RemoteRpcPort -gt 65535) { Stop-Run '-RemoteRpcPort (the fixture''s "rpc" proxy port) is required' }
  if ($RemoteProbePort -lt 0 -or $RemoteProbePort -gt 65535) { Stop-Run '-RemoteProbePort is a port' }
  if (-not $RemoteSeedPath) { Stop-Run '-RemoteSeedPath (the fixture''s seed file on the pool) is required' }
  if (-not $Bob.StartsWith('ssa1')) { Stop-Run '-Bob must be the fixture''s ssa1 bobDest' }
  if ($CheckpointB64 -and $CheckpointB64 -notmatch '^[A-Za-z0-9+/=]+$') { Stop-Run '-CheckpointB64 is base64' }
  if ($Mode -eq 'bare' -and -not $CheckpointB64) {
    if ($DryRun) { Write-Step 'step 1: -CheckpointB64 not given (bare mode needs it; a real run stops here)' } else { Stop-Run '-Mode bare needs -CheckpointB64 (the fixture''s checkpointB64)' }
  }
  if (-not (Test-Path (Join-Path $wallet 'integration_test\money_flow_gui_test.dart'))) { Stop-Run 'money_flow_gui_test.dart not found next to this script' }
  Write-Step 'step 1: tools'
  foreach ($tool in @($Flutter, 'ssh', 'scp')) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { Stop-Run "$tool is not on PATH" }
    Write-Step "step 1: $tool found"
  }
  $startFree = Get-FreeMB
  Write-Step "step 1: free memory $startFree MB (floor $MinFreeMB MB)"
  if ($startFree -lt $MinFreeMB) { Stop-Run "free memory $startFree MB is below $MinFreeMB MB" }

  # ---- 2. The run's own temp folder.
  $runDir = Join-Path ([System.IO.Path]::GetTempPath()) ("money-flow-" + [guid]::NewGuid().ToString('N').Substring(0, 12))
  New-Item -ItemType Directory -Path $runDir | Out-Null
  Write-Step 'step 2: run temp folder created (deleted at the end)'

  # ---- 3. Local ports.
  $localRpc = Get-FreeLoopbackPort
  $localProbe = if ($RemoteProbePort -gt 0) { Get-FreeLoopbackPort } else { 0 }
  Write-Step "step 3: local tunnel port $localRpc$(if ($localProbe) { ", probe $localProbe" })"

  $fwd = @('-L', "127.0.0.1:${localRpc}:127.0.0.1:$RemoteRpcPort")
  if ($localProbe) { $fwd += @('-L', "127.0.0.1:${localProbe}:127.0.0.1:$RemoteProbePort") }
  $sshArgs = @('-N', '-o', 'BatchMode=yes', '-o', 'ExitOnForwardFailure=yes', '-o', 'ServerAliveInterval=15') + $fwd + @($Alias)
  if ($DryRun) {
    Write-Step "step 4 (not run): ssh $($sshArgs -join ' ')"
    Write-Step "step 5 (not run): scp ${Alias}:<seed path> <run temp folder>"
    Write-Step "step 5 (not run): GET http://127.0.0.1:$(if ($localProbe) { $localProbe } else { $localRpc })/stats through the tunnel"
    if ($DebugBuild) {
      Write-Step "step 6 (not run): $Flutter test $test -d windows (debug; the frame gate fails by rule) (mode $Mode)"
    } else {
      Write-Step "step 6 (not run): $Flutter drive --profile -d windows --driver=test_driver/integration_test.dart --target=$test (mode $Mode)"
    }
    Write-Step 'DRY RUN OK: stopped before the tunnel; no host contacted'
    $rc = 0
    exit 0
  }

  # pubspec.lock as it is: --enforce-lockfile fails rather than rewrite it
  # (an SDK other than the one the lock was made with), and the test step
  # below runs with --no-pub.
  Invoke-Native { Push-Location $wallet; try { & $Flutter pub get --enforce-lockfile *> $null } finally { Pop-Location } }
  $pubRc = $LASTEXITCODE
  if ($pubRc -ne 0) {
    $ver = "$(Invoke-Native { & $Flutter --version 2>$null } | Select-Object -First 1)".Trim()
    Stop-Run "flutter pub get --enforce-lockfile failed (rc $pubRc): pubspec.lock does not fit this SDK ($ver); use the Flutter the lock was made with (CI pins 3.44.6) via -Flutter"
  }
  Write-Step 'step 3: pub get --enforce-lockfile OK (pubspec.lock unchanged)'

  # ---- 4. Tunnel.
  # ssh's own words (why it exited) go to the run folder, one file per start.
  # Returns once every local port accepts, or $false after 30 s / an ssh exit.
  function Start-Tunnel([int]$n) {
    $script:sshErr = Join-Path $runDir "ssh-$n.err"
    $script:ssh = Start-Process -FilePath (Get-Command ssh).Source -ArgumentList $sshArgs -PassThru -WindowStyle Hidden `
      -RedirectStandardError $script:sshErr -RedirectStandardOutput (Join-Path $runDir "ssh-$n.out")
    $null = $script:ssh.Handle  # keeps ExitCode readable after exit (PowerShell 5.1)
    $script:sshPid = $script:ssh.Id
    for ($i = 0; $i -lt 60; $i++) {
      if ($script:ssh.HasExited) { return $false }
      Start-Sleep -Milliseconds 500
      if ((Test-LoopbackPort $localRpc) -and ((-not $localProbe) -or (Test-LoopbackPort $localProbe))) { return $true }
    }
    return $false
  }
  function Get-SshReason {
    $w = "$(Get-Content $script:sshErr -ErrorAction SilentlyContinue | Where-Object { $_.Trim() } | Select-Object -Last 1)".Trim()
    if (-not $w) { $w = 'no message' }
    return "ssh rc $($script:ssh.ExitCode): $(Hide-HostAddress $w)"
  }
  Write-Step 'step 4: tunnel started'
  if (-not (Start-Tunnel 0)) {
    if ($ssh.HasExited) { Stop-Run "ssh exited before the tunnel was up (alias, key or port?) ($(Get-SshReason))" }
    Stop-Run 'the tunnel did not come up in 30 s'
  }
  Write-Step 'step 4: tunnel up'

  # ---- 5. The node answers through the tunnel (the probe port when given,
  # so the check stays out of the fixture's request record), then the seed.
  $checkPort = if ($localProbe) { $localProbe } else { $localRpc }
  try {
    $stats = Invoke-WebRequest -UseBasicParsing -TimeoutSec 15 -Uri "http://127.0.0.1:$checkPort/stats"
    if ($stats.StatusCode -ne 200) { Stop-Run "the node answered HTTP $($stats.StatusCode) on /stats" }
  } catch {
    Stop-Run 'the node does not answer GET /stats through the tunnel'
  }
  Write-Step 'step 5: the node answers /stats through the tunnel'
  $seedCopy = Join-Path $runDir 'alice.seed'
  # r46b FUX46b-1: each line as plain text (Out-String kept PS 5.1's error view).
  $scpSaid = @(Invoke-Native { & scp -q -o BatchMode=yes "${Alias}:$RemoteSeedPath" $seedCopy 2>&1 } | ForEach-Object { "$_" }) -join ' '
  if ($LASTEXITCODE -ne 0 -or -not (Test-Path $seedCopy)) {
    Stop-Run "scp of the seed file failed ($(Hide-HostAddress $scpSaid.Trim()))"
  }
  Write-Step 'step 5: seed file copied into the run temp folder'

  # ---- 6. The test.
  $rpcUrl = "http://127.0.0.1:$localRpc"
  $probeUrl = if ($localProbe) { "http://127.0.0.1:$localProbe" } else { $rpcUrl }
  $log = Join-Path $runDir 'flutter.log'
  $errLog = Join-Path $runDir 'flutter.err.log'
  $head = if ($DebugBuild) {
    @('test', '--no-pub', $test, '-d', 'windows', '-r', 'expanded')
  } else {
    @('drive', '--no-pub', '--profile', '-d', 'windows', '--driver=test_driver/integration_test.dart', "--target=$test")
  }
  $defines = @(
    "--dart-define=MONEY_FLOW_RPC=$rpcUrl",
    "--dart-define=MONEY_FLOW_PROBE=$probeUrl",
    "--dart-define=MONEY_FLOW_SEED_FILE=$seedCopy",
    "--dart-define=MONEY_FLOW_BOB=$Bob",
    "--dart-define=MONEY_FLOW_MODE=$Mode",
    "--dart-define=MONEY_FLOW_SEND_SHE=$SendShe")
  if ($AliceSpendable) {
    if ($AliceSpendable -notmatch '^\d+$') { Stop-Run '-AliceSpendable is integer units' }
    $defines += "--dart-define=MONEY_FLOW_ALICE_SPENDABLE=$AliceSpendable"
  }
  if ($CheckpointB64) { $defines += "--dart-define=MONEY_FLOW_CHECKPOINT_B64=$CheckpointB64" }
  # A profile or release wallet loads the bundled shear_admit.dll only when
  # its SHA-256 is compiled in (SHEAR_ADMIT_SHA256), as the Windows CI and
  # release jobs pass it; without it every range check is refused and the
  # wallet never reaches the tip (6 Dec: 209 behind for 30 min). Build the
  # library first, as the wallet's CMake does (same path), and pin it.
  $admitDir = Join-Path (Split-Path -Parent $wallet) 'crypto\native\admit'
  Invoke-Native { & cargo build --release --manifest-path (Join-Path $admitDir 'Cargo.toml') *> (Join-Path $runDir 'cargo.log') }
  if ($LASTEXITCODE -ne 0) { Stop-Run "cargo build of shear_admit failed (rc $LASTEXITCODE)" }
  $admitDll = if ($env:CARGO_BUILD_TARGET) { Join-Path $admitDir "target\$env:CARGO_BUILD_TARGET\release\shear_admit.dll" } else { Join-Path $admitDir 'target\release\shear_admit.dll' }
  if (-not (Test-Path $admitDll)) { Stop-Run 'cargo built no shear_admit.dll where the wallet build takes it' }
  $admitPin = (Get-FileHash -Algorithm SHA256 -Path $admitDll).Hash.ToLowerInvariant()
  $defines += "--dart-define=SHEAR_ADMIT_SHA256=$admitPin"
  Write-Step "step 6: shear_admit.dll built and pinned (SHEAR_ADMIT_SHA256 $($admitPin.Substring(0, 12))...)"
  $flutterArgs = ($head + $defines) | ForEach-Object { Format-Arg $_ }
  $appRoot = Join-Path $wallet 'build\windows'
  $peakApp = 0
  # The session file goes under the run temp folder (Directory.systemTemp).
  $env:TEMP = $runDir
  $env:TMP = $runDir
  $proc = Start-Process -FilePath (Get-Command $Flutter).Source -ArgumentList $flutterArgs -WorkingDirectory $wallet `
    -PassThru -NoNewWindow -RedirectStandardOutput $log -RedirectStandardError $errLog
  $null = $proc.Handle  # keeps ExitCode readable after exit (PowerShell 5.1)
  Write-Step 'step 6: test started'
  $minFree = $startFree
  $aborted = $false
  $tunnelLost = $false
  $drops = 0
  # A time limit as on the phone runner: there flutter drive waited on
  # request_data after the test had failed and never exited (5 Dec).
  $deadline = (Get-Date).AddMinutes($DriveLimitMin)
  while (-not $proc.HasExited) {
    Start-Sleep -Seconds 5
    if ((Get-Date) -gt $deadline) {
      Write-Step "ABORT: still running after $DriveLimitMin min; stopping the test process tree"
      Invoke-Native { & taskkill /PID $proc.Id /T /F *> $null }
      $aborted = $true
      break
    }
    $free = Get-FreeMB
    if ($free -lt $minFree) { $minFree = $free }
    if ($free -lt $MinFreeMB) {
      Write-Step "ABORT: free memory $free MB fell below $MinFreeMB MB; stopping the test process tree"
      Invoke-Native { & taskkill /PID $proc.Id /T /F *> $null }
      $aborted = $true
      break
    }
    # The app under test: shear_wallet.exe from this wallet's build folder
    # only (an installed wallet elsewhere is never read).
    foreach ($app in @(Get-Process -Name shear_wallet -ErrorAction SilentlyContinue)) {
      $where = $null
      try { $where = $app.Path } catch {}
      if ($where -and $where.StartsWith($appRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        try { if ($app.PeakWorkingSet64 -gt $peakApp) { $peakApp = $app.PeakWorkingSet64 } } catch {}
      }
    }
    # The tunnel is the wallet's only way to the node. The laptop's link to
    # the test host resets now and then (6 Dec: three resets in one night),
    # so a dropped tunnel is started again on the same local ports: the
    # wallet sees a short node outage, as it would on a real network, and
    # its checks judge how it copes. Every drop is said, with ssh's reason
    # and the time the node was out of reach. A tunnel that cannot be
    # restored in 30 s stops the run (5 Dec: a run went on 27 min without
    # one and its tip check read node 0).
    if ($ssh.HasExited) {
      $at = [int]((Get-Date) - $t0).TotalSeconds
      $why = Get-SshReason
      $down = Get-Date
      $drops += 1
      if (Start-Tunnel $drops) {
        $outS = [math]::Round(((Get-Date) - $down).TotalSeconds + 2.5, 1)
        Write-Step "TUNNEL DROP $drops at $at s ($why); restored on the same ports, node out of reach about $outS s"
      } else {
        Write-Step "ABORT: the tunnel exited at $at s ($why) and could not be restored in 30 s ($(Get-SshReason)); stopping the test process tree"
        Invoke-Native { & taskkill /PID $proc.Id /T /F *> $null }
        $tunnelLost = $true
        break
      }
    }
  }
  $proc.WaitForExit()
  $rc = if ($tunnelLost) { 4 } elseif ($aborted) { 3 } else { $proc.ExitCode }
  Write-Step "tunnel drops during the run: $drops$(if ($tunnelLost) { ' (the last one not restored)' } elseif ($drops) { ' (each restored; see TUNNEL DROP lines)' })"

  # ---- 7. Report.
  # The DLL the app loaded is the one pinned (the build copies it beside the exe).
  $bundled = @(Get-ChildItem -Path $appRoot -Recurse -Filter 'shear_admit.dll' -ErrorAction SilentlyContinue | Where-Object { $_.DirectoryName -like '*runner*' })
  foreach ($b in $bundled) {
    $same = ((Get-FileHash -Algorithm SHA256 -Path $b.FullName).Hash.ToLowerInvariant() -eq $admitPin)
    Write-Step "bundled shear_admit.dll ($(Split-Path -Leaf $b.DirectoryName)) matches the pin: $(if ($same) { 'yes' } else { 'NO' })"
  }
  $lines = @()
  if (Test-Path $log) { $lines += Get-Content $log }
  if (Test-Path $errLog) { $lines += Get-Content $errLog }
  $lines | Select-String -Pattern 'MONEY_FLOW|EXPECTED-RED|PENDING |FRAME GATE|All tests passed|Some tests failed|^(flutter: )?(flow |login |sync |follow |light-follow |send |receive |vault-)' |
    ForEach-Object { Hide-HostAddress $_.Line }
  Get-NoSummaryTail $lines
  Write-Step "run time $([int]((Get-Date) - $t0).TotalSeconds) s"
  Write-Step "peak memory used $($startFree - $minFree) MB (free at start $startFree MB, lowest free $minFree MB)"
  Write-Output (Hide-HostAddress "MONEY_FLOW_MEM {`"platform`":`"windows`",`"peakMB`":$([int]($peakApp / 1MB)),`"source`":`"PeakWorkingSet64 of shear_wallet.exe (this wallet's build), polled every 5 s`"}")
  # -KeepLog <file>: the whole test log outside the run folder, which is
  # deleted below (the seed copy lives there; the log never holds it).
  if ($KeepLog) {
    Copy-Item $log $KeepLog -ErrorAction SilentlyContinue
    if (Test-Path $errLog) { Copy-Item $errLog "$KeepLog.err" -ErrorAction SilentlyContinue }
    Write-Step 'test log kept (-KeepLog)'
  }
} catch {
  $rc = 2
  Write-Output (Hide-HostAddress "MONEY_FLOW_WINDOWS REFUSED: $($_.Exception.Message)")
} finally {
  $env:TEMP = $savedTemp
  $env:TMP = $savedTmp
  if ($sshPid) {
    try { Stop-Process -Id $sshPid -Force -ErrorAction Stop } catch {}
    Write-Step 'tunnel stopped'
  }
  if ($runDir -and (Test-Path $runDir)) {
    Remove-Item -Recurse -Force $runDir -ErrorAction SilentlyContinue
    Write-Step "run temp folder removed: $(if (Test-Path $runDir) { 'no' } else { 'yes' })"
  }
  Write-Step "RC $rc"
}
exit $rc
