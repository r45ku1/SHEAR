# Windows node leg of the money-flow matrix (C-629; owner ruling of 5 Dec 2026).
#
# What it runs: node --test --test-concurrency=1 --test-reporter=spec
# node/tests/real_path/money_flow_regtest.js
# with MONEY_FLOW_MODE=solo: one private regtest node (no peers, every socket on
# 127.0.0.1, fresh datadir in this run's own temp folder), the Windows ShearK-Miner
# mining to its solo stratum, and the e2e wallet driver for Alice and Bob.
#
# Usage, from the repo root, in Windows PowerShell 5.1 or later:
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File node\tests\e2e\windows\run_money_flow_windows_node.ps1
#   ... -DryRun                    every guard, no node, no test (prints DRY-RUN OK)
#   ... -DryRun -AllowOtherHostForDryRun   the same on another host (dry run only)
#   ... -GuardSelfTest             proves each guard refuses (PASS/FAIL per guard)
#   ... -MaxHours 4                hard wall-clock cap (default 4 h); no soak
#   ... -MinFreeMB 1536            free-memory floor (default 1.5 GB), whole run
#   ... -LogCopyDir <dir>          copy the run's *.log files out before the run
#                                  folder is deleted (datadirs are never copied)
#
# Limits enforced here, in code:
#   - real runs only on the one host named in SHEAR_E2E_WINDOWS_HOST (no host is named here);
#   - free memory >= MinFreeMB at start and for the whole run: a watchdog checks
#     every 2 s; below the floor it prints "ABORT memory <free MB>" and stops every
#     recorded PID (the node --test tree, then every PID in the pid file);
#   - nothing public: SHEAR_P2P_BIND / SHEAR_RPC_BIND / SHEAR_STRATUM_BIND, if set,
#     must be 127.0.0.1; SHEAR_SEEDS empty; SHEAR_NETWORK unset or regtest; once
#     the node boots, every listening TCP socket of the node process must be on
#     127.0.0.1 and every other run process's on loopback, re-checked every 10 s;
#   - one full-dataset miner per host: refuses while a ShearK-Miner already runs;
#   - processes are stopped by recorded PID only (with a start-time check against
#     PID reuse), never by name; the run temp folder is deleted and checked gone.
#
# Exit codes: the test's own exit code; 2 refused before launch (a bad
# argument too) or an error of this script itself; 3 abort (memory, bind,
# wall-clock cap, bind never checked); 5 run folder not removed or a process
# left running; 1 a self-test or dry-run guard failed.
# Output names no PIDs, host addresses or machine paths.
#
# r46f (PSA46f-H1): the line above was not kept. node --test wrote straight to
# the console (a failing test's stack names its file by full path, the account
# name with it), an error nothing handled ended in PowerShell's own error view
# ("At <full script path>:<line>"), and a declared parameter given a bad value
# or none was refused by PowerShell itself, with this script's full path. Now,
# as in the wallet runners (wallet/integration_test/run_*.ps1):
#   - the shared filter is loaded first, by a path relative to this script;
#     if it does not load, the run stops with fixed words;
#   - the trap ends the run on an error nothing handled with one REFUSED line,
#     the message through Hide-HostAddress and no position text, exit code 2;
#     the real run's try has a catch that says the same line, and its finally
#     still stops every recorded process and removes the run folder;
#   - no parameter is declared: the options are read from $args by
#     Read-RunnerOptions (run_host_filter.ps1) after the trap, names as before
#     (whole names only), and a fault is refused through Stop-Run;
#   - every line goes out through Say, which filters it (an address in a
#     guard's own words, 127.0.0.1 too, reads <host>);
#   - node --test writes its stdout and stderr into two files in the run
#     folder; the lines are printed from there through the filter, as they
#     come (every 2 s), and the rest before the run folder is removed. The
#     reporter is named (spec): with its output in a file node would choose
#     another one than on a console.
$ErrorActionPreference = 'Stop'
try { . (Join-Path $PSScriptRoot '..\..\..\..\wallet\integration_test\run_host_filter.ps1') } catch { Write-Output 'MONEY_FLOW_WINDOWS_NODE REFUSED: run_host_filter.ps1 did not load'; exit 2 }
trap { Write-Output (Hide-HostAddress "MONEY_FLOW_WINDOWS_NODE REFUSED: $($_.Exception.Message)"); exit 2 }
$opt = Read-RunnerOptions $args ([ordered]@{
  DryRun = $false
  AllowOtherHostForDryRun = $false
  GuardSelfTest = $false
  MaxHours = 4.0
  MinFreeMB = 1536
  LogCopyDir = ''
})
foreach ($n in @($opt.Keys)) { Set-Variable -Name $n -Value $opt[$n] }

Set-StrictMode -Version 2

function Stop-Run([string]$why) { Write-Output "MONEY_FLOW_WINDOWS_NODE REFUSED: $(Hide-HostAddress $why)"; exit 2 }
if ($argFault) { Stop-Run $argFault }

# Windows PowerShell 5.1 turns a native command's stderr lines into
# ErrorRecords; with 'Stop' the first one would end the script. A native call
# lowers it for that call only, and sends its stderr somewhere (2>$null here).
function Invoke-Native([scriptblock]$Call) {
  $saved = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { & $Call } finally { $ErrorActionPreference = $saved }
}

# The one Windows host the node leg may run on: named by whoever runs it, never in this file.
# With none named no host is allowed, and only a dry run with its override goes on.
$script:AllowedHost = [string]$env:SHEAR_E2E_WINDOWS_HOST
$script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..')).Path
$script:TestRel = 'node/tests/real_path/money_flow_regtest.js'
$script:TestCmd = "node --test --test-concurrency=1 --test-reporter=spec $script:TestRel"
$script:SetNames = @(
  'MONEY_FLOW_TMP', 'MONEY_FLOW_PIDFILE', 'MONEY_FLOW_MODE', 'SHEAR_HASH_BACKEND',
  'SHEAR_TEST_HASH_BACKEND', 'SHEAR_SEEDS', 'SHEAR_V3_LIB', 'SHEAR_ADMIT_LIB'
)
$script:GuardNames = @(
  'SHEAR_P2P_BIND', 'SHEAR_RPC_BIND', 'SHEAR_STRATUM_BIND', 'SHEAR_SEEDS',
  'SHEAR_NETWORK', 'SHEAR_MAINNET_EMIT'
)

# Every line of this runner goes out through here, and so through the filter
# (run_host_filter.ps1). The console is written directly: most callers are
# functions whose output is their return value.
function Say([string]$Msg) { [Console]::Out.WriteLine((Hide-HostAddress $Msg)) }

# ---------------------------------------------------------------- memory

function Get-FreeMB {
  $os = Get-CimInstance -ClassName Win32_OperatingSystem
  return [int]([long]$os.FreePhysicalMemory / 1024)
}

function Get-TotalMB {
  $os = Get-CimInstance -ClassName Win32_OperatingSystem
  return [int]([long]$os.TotalVisibleMemorySize / 1024)
}

function Test-MemoryGuard {
  param([int]$FreeMB, [int]$FloorMB)
  if ($FreeMB -lt $FloorMB) { return "free memory $FreeMB MB is below the $FloorMB MB floor" }
  return ''
}

# ---------------------------------------------------------------- host and env

function Test-HostGuard {
  param([string]$Name, [bool]$IsDryRun, [bool]$AllowOther)
  if ($AllowOther -and -not $IsDryRun) { return '-AllowOtherHostForDryRun is for -DryRun only' }
  if ($script:AllowedHost -ne '' -and $Name -eq $script:AllowedHost) { return '' }
  if ($IsDryRun -and $AllowOther) { return '' }
  return 'this host is not the one named in SHEAR_E2E_WINDOWS_HOST: the Windows node leg runs only there'
}

function Get-GuardEnv {
  $m = @{}
  foreach ($n in $script:GuardNames) {
    $v = [Environment]::GetEnvironmentVariable($n, 'Process')
    if ($null -ne $v) { $m[$n] = $v }
  }
  return $m
}

function Test-EnvGuard {
  param([hashtable]$EnvMap)
  $refuse = @()
  foreach ($n in @('SHEAR_P2P_BIND', 'SHEAR_RPC_BIND', 'SHEAR_STRATUM_BIND')) {
    if ($EnvMap.ContainsKey($n)) {
      $v = ([string]$EnvMap[$n]).Trim()
      if ($v -ne '' -and $v -ne '127.0.0.1') { $refuse += "$n is set to a non-loopback bind (must be 127.0.0.1)" }
    }
  }
  if ($EnvMap.ContainsKey('SHEAR_SEEDS') -and ([string]$EnvMap['SHEAR_SEEDS']).Trim() -ne '') {
    $refuse += 'SHEAR_SEEDS is set (must be empty: no peers)'
  }
  if ($EnvMap.ContainsKey('SHEAR_NETWORK')) {
    $v = ([string]$EnvMap['SHEAR_NETWORK']).Trim().ToLowerInvariant()
    if ($v -ne '' -and $v -ne 'regtest') { $refuse += "SHEAR_NETWORK is set to '$v' (regtest only)" }
  }
  if ($EnvMap.ContainsKey('SHEAR_MAINNET_EMIT') -and ([string]$EnvMap['SHEAR_MAINNET_EMIT']).Trim() -ne '') {
    $refuse += 'SHEAR_MAINNET_EMIT is set (regtest only)'
  }
  return $refuse
}

function Set-ProcEnv([string]$Name, $Value) {
  [Environment]::SetEnvironmentVariable($Name, $Value, 'Process')
}

# ---------------------------------------------------------------- processes

function Get-ProcTable {
  $t = @{}
  foreach ($p in @(Get-CimInstance -ClassName Win32_Process -ErrorAction SilentlyContinue)) {
    $ticks = [long]0
    if ($p.CreationDate) { $ticks = [long]$p.CreationDate.Ticks }
    $t[[int]$p.ProcessId] = [pscustomobject]@{
      Pid = [int]$p.ProcessId; Parent = [int]$p.ParentProcessId; Ticks = $ticks; Cmd = [string]$p.CommandLine
    }
  }
  return $t
}

# Descendants of $Root. A child must be created after its parent: Windows keeps
# a dead parent's PID in ParentProcessId, and that PID may have been reused.
function Get-Descendants {
  param([hashtable]$Table, [int]$Root)
  $out = New-Object System.Collections.Generic.List[int]
  if ($Root -le 0 -or -not $Table.ContainsKey($Root)) { return $out.ToArray() }
  $kids = @{}
  foreach ($row in $Table.Values) {
    if (-not $kids.ContainsKey($row.Parent)) { $kids[$row.Parent] = New-Object System.Collections.Generic.List[int] }
    $kids[$row.Parent].Add($row.Pid)
  }
  $seen = @{}
  $seen[$Root] = $true
  $queue = New-Object System.Collections.Generic.Queue[int]
  $queue.Enqueue($Root)
  while ($queue.Count -gt 0) {
    $at = $queue.Dequeue()
    if (-not $kids.ContainsKey($at)) { continue }
    foreach ($c in $kids[$at]) {
      if ($seen.ContainsKey($c) -or $c -le 0) { continue }
      if ($Table[$c].Ticks -lt $Table[$at].Ticks) { continue }
      $seen[$c] = $true
      $out.Add($c)
      $queue.Enqueue($c)
    }
  }
  return $out.ToArray()
}

function Read-PidFile {
  param([string]$Path)
  $out = @()
  if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $out }
  foreach ($line in @(Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue)) {
    if ($line -match '^\s*(\d+)\s*$') { $out += [int]$Matches[1] }
  }
  return $out
}

# Every process this run started: the node --test tree, the pid file's PIDs and
# their descendants, and descendants of anything already tracked (orphans).
# Each is kept with its start time, so a reused PID is never taken for ours.
function Update-Tracked {
  param($State)
  $table = Get-ProcTable
  $roots = @()
  if ([int]$State.TestPid -gt 0) { $roots += [int]$State.TestPid }
  $roots += @(Read-PidFile $State.PidFile)
  $roots += @($State.Tracked.Keys | ForEach-Object { [int]$_ })
  foreach ($r in $roots) {
    if (-not $table.ContainsKey($r)) { continue }
    $row = $table[$r]
    if ($row.Ticks -lt [long]$State.RunStartTicks) { continue }
    if ($State.Tracked.ContainsKey($r) -and [long]$State.Tracked[$r] -ne $row.Ticks) { continue }
    if (-not $State.Tracked.ContainsKey($r)) { $State.Tracked[$r] = $row.Ticks }
    foreach ($d in @(Get-Descendants $table $r)) {
      if (-not $State.Tracked.ContainsKey($d)) { $State.Tracked[$d] = $table[$d].Ticks }
    }
  }
  return $table
}

# Stop by PID: the node --test tree (children first), then every PID in the
# pid file (children first), then anything else tracked. Never by name, never
# this script, never a process older than the run, never a reused PID.
function Stop-Recorded {
  param($State)
  $table = Get-ProcTable
  $order = New-Object System.Collections.Generic.List[int]
  $tp = [int]$State.TestPid
  if ($tp -gt 0) {
    foreach ($x in @(Get-Descendants $table $tp | Sort-Object -Descending { $table[$_].Ticks })) { $order.Add([int]$x) }
    $order.Add($tp)
  }
  foreach ($fp in @(Read-PidFile $State.PidFile)) {
    foreach ($x in @(Get-Descendants $table $fp | Sort-Object -Descending { $table[$_].Ticks })) { $order.Add([int]$x) }
    $order.Add([int]$fp)
  }
  foreach ($k in @($State.Tracked.Keys)) { $order.Add([int]$k) }
  $seen = @{}
  $n = 0
  foreach ($id in $order) {
    if ($seen.ContainsKey($id)) { continue }
    $seen[$id] = $true
    if ($id -le 0 -or $id -eq $PID) { continue }
    if (-not $table.ContainsKey($id)) { continue }
    $row = $table[$id]
    if ($row.Ticks -lt [long]$State.RunStartTicks) { continue }
    if ($State.Tracked.ContainsKey($id) -and [long]$State.Tracked[$id] -ne $row.Ticks) { continue }
    try { Stop-Process -Id $id -Force -ErrorAction Stop; $n++ } catch { }
  }
  return $n
}

function Get-AliveTracked {
  param($State)
  $table = Get-ProcTable
  $n = 0
  foreach ($k in @($State.Tracked.Keys)) {
    $id = [int]$k
    if ($table.ContainsKey($id) -and $table[$id].Ticks -eq [long]$State.Tracked[$k]) { $n++ }
  }
  return $n
}

# ---------------------------------------------------------------- watchdog

function New-RunState {
  param([int]$FloorMB, [string]$PidFile)
  $s = [hashtable]::Synchronized(@{})
  $s.Stop = $false
  $s.MinFreeMB = $FloorMB
  $s.LowestFreeMB = [int]::MaxValue
  $s.Ticks = 0
  $s.Aborted = $false
  $s.AbortReason = ''
  $s.TestPid = 0
  $s.PidFile = $PidFile
  $s.RunStartTicks = (Get-Date).AddSeconds(-2).Ticks
  $s.Tracked = [hashtable]::Synchronized(@{})
  $s.Stopped = 0
  return $s
}

$script:WatchdogBody = {
  param($State)
  while (-not $State.Stop) {
    try {
      $free = Get-FreeMB
      if ($free -lt $State.LowestFreeMB) { $State.LowestFreeMB = $free }
      $State.Ticks = $State.Ticks + 1
      if ($free -lt $State.MinFreeMB -and -not $State.Aborted) {
        $State.Aborted = $true
        $State.AbortReason = "memory $free"
        [Console]::Out.WriteLine((Hide-HostAddress "ABORT memory $free (MB free; floor $($State.MinFreeMB) MB)"))
        $State.Stopped = Stop-Recorded $State
      }
    } catch {
      $State.LastError = [string]$_.Exception.Message
    }
    for ($i = 0; $i -lt 20 -and -not $State.Stop; $i++) { Start-Sleep -Milliseconds 100 }
  }
}

function Start-Watchdog {
  param($State)
  $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
  foreach ($fn in @('Hide-HostAddress', 'Get-FreeMB', 'Get-ProcTable', 'Get-Descendants', 'Read-PidFile', 'Stop-Recorded')) {
    $body = (Get-Item "function:\$fn").Definition
    $iss.Commands.Add((New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry -ArgumentList $fn, $body))
  }
  $rs = [runspacefactory]::CreateRunspace($iss)
  $rs.Open()
  $ps = [powershell]::Create()
  $ps.Runspace = $rs
  [void]$ps.AddScript($script:WatchdogBody.ToString()).AddArgument($State)
  $h = $ps.BeginInvoke()
  return @{ PS = $ps; Handle = $h; Runspace = $rs }
}

function Stop-Watchdog {
  param($Dog, $State)
  if ($null -eq $Dog) { return }
  $State.Stop = $true
  try { [void]$Dog.PS.EndInvoke($Dog.Handle) } catch { }
  $errs = $Dog.PS.Streams.Error.Count
  $Dog.PS.Dispose()
  $Dog.Runspace.Close()
  $Dog.Runspace.Dispose()
  return $errs
}

# ---------------------------------------------------------------- bind check

function Test-IsLoopback([string]$Addr) {
  return ($Addr -eq '::1' -or $Addr -match '^127\.')
}

# Records: objects with LocalAddress, LocalPort, OwningProcess. A node process
# must listen on 127.0.0.1 only; any other run process on loopback only. A node
# with no listening socket at all fails: the check would prove nothing.
function Test-NodeBind {
  param($Records, [int[]]$NodePids)
  $v = @()
  $nodeSockets = 0
  foreach ($r in @($Records)) {
    if ($null -eq $r) { continue }
    $a = [string]$r.LocalAddress
    if ($NodePids -contains [int]$r.OwningProcess) {
      $nodeSockets++
      if ($a -ne '127.0.0.1') { $v += "the node listens on ${a}:$($r.LocalPort), not 127.0.0.1" }
    } elseif (-not (Test-IsLoopback $a)) {
      $v += "a run process listens on ${a}:$($r.LocalPort), not loopback"
    }
  }
  if (@($NodePids).Count -gt 0 -and $nodeSockets -eq 0) { $v += 'the node has no listening socket to check' }
  return $v
}

# -OwningProcess takes UInt32 only: an Int32 array is a terminating type error.
# A PID with no listener is a non-terminating "no matching objects" (silenced);
# any terminating error is thrown to the caller, which treats it as a violation.
function Get-ListenRecords {
  param([int[]]$Pids)
  if (@($Pids).Count -eq 0) { return @() }
  [uint32[]]$owners = @($Pids | ForEach-Object { [uint32]$_ })
  return @(Get-NetTCPConnection -State Listen -OwningProcess $owners -ErrorAction SilentlyContinue |
    Select-Object LocalAddress, LocalPort, OwningProcess)
}

# The harness writes the node's boot line ({"ok":true,"event":"boot","role":"node",...})
# to a *.log under the run folder.
function Find-NodeBoot {
  param([string]$Dir)
  foreach ($f in @(Get-ChildItem -LiteralPath $Dir -Recurse -File -Filter '*.log' -ErrorAction SilentlyContinue)) {
    $hit = $null
    try { $hit = Select-String -LiteralPath $f.FullName -SimpleMatch -Pattern '"event":"boot","role":"node"' -List -ErrorAction Stop } catch { }
    if ($hit) { return $true }
  }
  return $false
}

# ---------------------------------------------------------------- prerequisites

function Get-Prereqs {
  $r = $script:RepoRoot
  $admitA = Join-Path $r 'crypto\native\admit\target\release\shear_admit.dll'
  $admitB = Join-Path $r 'crypto\native\admit\target\x86_64-pc-windows-gnu\release\shear_admit.dll'
  $admit = ''
  if (Test-Path -LiteralPath $admitB) { $admit = $admitB } elseif (Test-Path -LiteralPath $admitA) { $admit = $admitA }
  $flutterOk = [bool](Get-Command flutter -ErrorAction SilentlyContinue)
  if ($env:FLUTTER_BIN) { $flutterOk = (Test-Path -LiteralPath (Join-Path $env:FLUTTER_BIN 'flutter.bat')) }
  $items = @(
    @{ Name = 'node on PATH'; Ok = [bool](Get-Command node -ErrorAction SilentlyContinue) },
    @{ Name = 'flutter on PATH (or FLUTTER_BIN)'; Ok = $flutterOk },
    @{ Name = 'node_modules'; Ok = (Test-Path -LiteralPath (Join-Path $r 'node_modules')) },
    @{ Name = 'crypto/native/shearhash.node'; Ok = (Test-Path -LiteralPath (Join-Path $r 'crypto\native\shearhash.node')) },
    @{ Name = 'crypto/native/shearadmit.node'; Ok = (Test-Path -LiteralPath (Join-Path $r 'crypto\native\shearadmit.node')) },
    @{ Name = 'sheark-miner/ShearK-Miner.exe'; Ok = (Test-Path -LiteralPath (Join-Path $r 'sheark-miner\ShearK-Miner.exe')) },
    @{ Name = 'wallet/native/shear_v3.dll'; Ok = (Test-Path -LiteralPath (Join-Path $r 'wallet\native\shear_v3.dll')) },
    @{ Name = 'crypto/native/admit/target/.../release/shear_admit.dll'; Ok = ($admit -ne '') },
    @{ Name = $script:TestRel; Ok = (Test-Path -LiteralPath (Join-Path $r ($script:TestRel -replace '/', '\'))) }
  )
  return @{ Items = $items; AdmitDll = $admit; V3Dll = (Join-Path $r 'wallet\native\shear_v3.dll') }
}

function Test-LargePagePrivilege {
  try {
    $priv = (Invoke-Native { whoami /priv 2>$null }) -join "`n"
    return ($priv -match 'SeLockMemoryPrivilege')
  } catch { return $false }
}

function Remove-RunDir {
  param([string]$Dir)
  for ($i = 0; $i -lt 15; $i++) {
    if (-not (Test-Path -LiteralPath $Dir)) { return $true }
    try { Remove-Item -LiteralPath $Dir -Recurse -Force -ErrorAction Stop } catch { Start-Sleep -Seconds 1 }
  }
  return (-not (Test-Path -LiteralPath $Dir))
}

function New-RunDir {
  $name = 'shear-mf-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
  return (New-Item -ItemType Directory -Path (Join-Path $env:TEMP $name)).FullName
}

function Start-DummyChild {
  return (Start-Process -FilePath 'powershell' -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 30' -WindowStyle Hidden -PassThru)
}

# ---------------------------------------------------------------- guard self-test

function Invoke-GuardSelfTest {
  $fails = 0
  $check = {
    param([string]$Label, [bool]$Ok)
    if ($Ok) { Say "PASS $Label" } else { Say "FAIL $Label"; $script:SelfFails++ }
  }
  $script:SelfFails = 0
  Say '--- guard self-test'

  & $check 'host guard refuses another host name' ((Test-HostGuard 'OTHER-HOST' $false $false) -ne '')
  & $check 'host guard refuses -AllowOtherHostForDryRun on a real run' ((Test-HostGuard 'OTHER-HOST' $false $true) -ne '')
  $named = $script:AllowedHost
  $script:AllowedHost = 'ALLOWED-HOST'
  & $check 'host guard accepts the named host (control)' ((Test-HostGuard 'ALLOWED-HOST' $false $false) -eq '')
  $script:AllowedHost = ''
  & $check 'host guard refuses every host when none is named' ((Test-HostGuard '' $false $false) -ne '')
  $script:AllowedHost = $named

  & $check 'env guard refuses SHEAR_SEEDS set' (@(Test-EnvGuard @{ SHEAR_SEEDS = 'seed.example:9000' }).Count -gt 0)
  & $check 'env guard refuses SHEAR_RPC_BIND=0.0.0.0' (@(Test-EnvGuard @{ SHEAR_RPC_BIND = '0.0.0.0' }).Count -gt 0)
  & $check 'env guard refuses SHEAR_P2P_BIND=::' (@(Test-EnvGuard @{ SHEAR_P2P_BIND = '::' }).Count -gt 0)
  & $check 'env guard refuses SHEAR_STRATUM_BIND=0.0.0.0' (@(Test-EnvGuard @{ SHEAR_STRATUM_BIND = '0.0.0.0' }).Count -gt 0)
  & $check 'env guard refuses SHEAR_NETWORK=testnet' (@(Test-EnvGuard @{ SHEAR_NETWORK = 'testnet' }).Count -gt 0)
  & $check 'env guard refuses SHEAR_NETWORK=mainnet' (@(Test-EnvGuard @{ SHEAR_NETWORK = 'mainnet' }).Count -gt 0)
  & $check 'env guard accepts loopback binds, empty seeds (control)' (@(Test-EnvGuard @{ SHEAR_RPC_BIND = '127.0.0.1'; SHEAR_P2P_BIND = '127.0.0.1'; SHEAR_SEEDS = '' }).Count -eq 0)

  $free = Get-FreeMB
  & $check 'memory start guard refuses a floor above free memory' ((Test-MemoryGuard $free ($free + 1000000)) -ne '')
  & $check 'memory start guard accepts a floor below free memory (control)' ((Test-MemoryGuard $free 1) -eq '')

  # The real watchdog, with a floor above free memory: it must abort and stop
  # the dummy child recorded in the pid file, by PID.
  $dir = New-RunDir
  $dummy = $null
  $dog = $null
  try {
    $state = New-RunState ($free + 1000000) (Join-Path $dir 'pids.txt')
    $dummy = Start-DummyChild
    Set-Content -LiteralPath $state.PidFile -Value ([string]$dummy.Id) -Encoding ascii
    # The dummy also stands in for the node --test process: the tree path runs too.
    $state.TestPid = [int]$dummy.Id
    $dog = Start-Watchdog $state
    $until = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $until -and -not ($state.Aborted -and $dummy.HasExited)) { Start-Sleep -Milliseconds 200 }
    $dummy.Refresh()
    & $check 'memory watchdog aborts below the floor and stops the recorded PID' ($state.Aborted -and $state.AbortReason -like 'memory *' -and $dummy.HasExited)
  } finally {
    $errs = Stop-Watchdog $dog $state
    if ($dummy -and -not $dummy.HasExited) { Stop-Process -Id $dummy.Id -Force -ErrorAction SilentlyContinue }
    [void](Remove-RunDir $dir)
  }
  & $check 'memory watchdog raised no errors' ($errs -eq 0 -and -not $state.ContainsKey('LastError'))

  # Synthetic connection records: no 0.0.0.0 or :: listener is ever opened.
  $nodePid = 4242
  $rec = { param($a, $p, $o) [pscustomobject]@{ LocalAddress = $a; LocalPort = $p; OwningProcess = $o } }
  & $check 'bind check refuses a node listener on 0.0.0.0' (@(Test-NodeBind @((& $rec '0.0.0.0' 9001 $nodePid)) @($nodePid)).Count -gt 0)
  & $check 'bind check refuses a node listener on ::' (@(Test-NodeBind @((& $rec '::' 9001 $nodePid)) @($nodePid)).Count -gt 0)
  & $check 'bind check refuses a node listener on ::1 (127.0.0.1 only)' (@(Test-NodeBind @((& $rec '::1' 9001 $nodePid)) @($nodePid)).Count -gt 0)
  & $check 'bind check refuses one public socket among loopback ones' (@(Test-NodeBind @((& $rec '127.0.0.1' 9001 $nodePid), (& $rec '0.0.0.0' 9002 $nodePid)) @($nodePid)).Count -gt 0)
  & $check 'bind check refuses another run process on 0.0.0.0' (@(Test-NodeBind @((& $rec '127.0.0.1' 9001 $nodePid), (& $rec '0.0.0.0' 9003 4343)) @($nodePid)).Count -gt 0)
  & $check 'bind check refuses a node with no listening socket' (@(Test-NodeBind @() @($nodePid)).Count -gt 0)
  & $check 'bind check accepts node sockets on 127.0.0.1 only (control)' (@(Test-NodeBind @((& $rec '127.0.0.1' 9001 $nodePid), (& $rec '127.0.0.1' 9002 $nodePid)) @($nodePid)).Count -eq 0)

  $dir = New-RunDir
  try {
    Set-Content -LiteralPath (Join-Path $dir 'pool.log') -Value '{"ok":true,"event":"boot","role":"pool","stratum":1}' -Encoding ascii
    $noNode = -not (Find-NodeBoot $dir)
    New-Item -ItemType Directory -Path (Join-Path $dir 'sub') | Out-Null
    Set-Content -LiteralPath (Join-Path $dir 'sub\node.log') -Value 'x', '{"ok":true,"event":"boot","role":"node","p2p":1,"rpc":2,"bind":"127.0.0.1"}' -Encoding ascii
    & $check 'boot detection waits for the node boot line, not another role' ($noNode -and (Find-NodeBoot $dir))
  } finally {
    [void](Remove-RunDir $dir)
  }

  if ($script:SelfFails -eq 0) { Say 'GUARD SELF-TEST OK' } else { Say "GUARD SELF-TEST FAILED: $($script:SelfFails)" }
  return $script:SelfFails
}

# ---------------------------------------------------------------- dry run

function Invoke-DryRun {
  $bad = 0
  Say '--- dry run'
  $h = Test-HostGuard $env:COMPUTERNAME $true ([bool]$AllowOtherHostForDryRun)
  if ($h) { Say "REFUSED host: $h"; return 2 }
  if ($env:COMPUTERNAME -eq $script:AllowedHost) { Say 'host guard: ok (the named host)' } else { Say 'host guard: overridden for the dry run (-AllowOtherHostForDryRun)' }

  $free = Get-FreeMB
  $m = Test-MemoryGuard $free $MinFreeMB
  if ($m) { Say "REFUSED memory: $m"; return 2 }
  Say "memory guard: ok ($free MB free, floor $MinFreeMB MB)"

  $e = @(Test-EnvGuard (Get-GuardEnv))
  if ($e.Count -gt 0) { foreach ($x in $e) { Say "REFUSED env: $x" }; return 2 }
  Say 'env guard: ok (incoming environment)'

  if (@(Get-Process -Name 'ShearK-Miner' -ErrorAction SilentlyContinue).Count -gt 0) { Say 'REFUSED: a ShearK-Miner already runs on this host'; return 2 }
  Say 'miner guard: ok (no ShearK-Miner running)'

  $saved = @{}
  foreach ($n in $script:SetNames) { $saved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }
  $dir = $null
  $dog = $null
  $dummy = $null
  $listener = $null
  $state = $null
  try {
    $dir = New-RunDir
    Say 'run folder: created under TEMP (random name)'
    Set-ProcEnv 'MONEY_FLOW_TMP' $dir
    Set-ProcEnv 'MONEY_FLOW_PIDFILE' (Join-Path $dir 'pids.txt')
    Set-ProcEnv 'MONEY_FLOW_MODE' 'solo'
    Set-ProcEnv 'SHEAR_HASH_BACKEND' 'jit-full'
    Set-ProcEnv 'SHEAR_TEST_HASH_BACKEND' 'jit-full'
    Set-ProcEnv 'SHEAR_SEEDS' $null
    $e = @(Test-EnvGuard (Get-GuardEnv))
    if ($e.Count -gt 0) { Say 'FAIL env guard after setup'; $bad++ } else { Say 'env guard: ok (run environment: MONEY_FLOW_MODE=solo, jit-full, no seeds)' }

    $state = New-RunState $MinFreeMB $env:MONEY_FLOW_PIDFILE
    $dog = Start-Watchdog $state
    $until = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $until -and $state.Ticks -lt 2) { Start-Sleep -Milliseconds 200 }
    if ($state.Ticks -ge 2 -and -not $state.Aborted) { Say "watchdog: running ($($state.Ticks) checks, lowest free $($state.LowestFreeMB) MB)" } else { Say 'FAIL watchdog did not run'; $bad++ }

    $dummy = Start-DummyChild
    Add-Content -LiteralPath $state.PidFile -Value ([string]$dummy.Id) -Encoding ascii
    $back = @(Read-PidFile $state.PidFile)
    if ($back.Count -eq 1 -and $back[0] -eq $dummy.Id) { Say 'pid file: written and read back (1 PID)' } else { Say 'FAIL pid file read-back'; $bad++ }
    # The dummy also stands in for the node --test process: the tree path runs too.
    $state.TestPid = [int]$dummy.Id
    [void](Update-Tracked $state)
    if ($state.Tracked.ContainsKey([int]$dummy.Id)) { Say 'tracking: dummy child tracked with its start time' } else { Say 'FAIL dummy child not tracked'; $bad++ }

    $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback), 0
    $listener.Start()
    $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
    $recs = @()
    $readErr = ''
    try { $recs = @(Get-ListenRecords @($PID) | Where-Object { $_.LocalPort -eq $port }) } catch { $readErr = $_.Exception.Message }
    $v = @(Test-NodeBind $recs @($PID))
    if ($readErr) { Say "FAIL bind check could not read sockets: $readErr"; $bad++ }
    elseif ($recs.Count -ge 1 -and $v.Count -eq 0) { Say 'bind check: ok (dummy 127.0.0.1 port-0 listener seen and accepted)' }
    else { Say "FAIL bind check on the dummy listener ($($recs.Count) records, $($v.Count) violations)"; $bad++ }

    Say "DRY-RUN would start: $($script:TestCmd)"

    $n = Stop-Recorded $state
    $dummy.WaitForExit(10000) | Out-Null
    if ($dummy.HasExited -and $n -ge 1) { Say 'stop by PID: dummy child stopped' } else { Say 'FAIL dummy child not stopped by PID'; $bad++ }
  } finally {
    if ($listener) { $listener.Stop() }
    if ($dog) {
      $errs = Stop-Watchdog $dog $state
      if ($errs -gt 0 -or $state.ContainsKey('LastError')) { Say 'FAIL watchdog raised errors'; $bad++ } else { Say 'watchdog: stopped' }
    }
    if ($dummy -and -not $dummy.HasExited) { Stop-Process -Id $dummy.Id -Force -ErrorAction SilentlyContinue }
    if ($dir) {
      if (Remove-RunDir $dir) { Say 'run folder: removed and checked gone' } else { Say 'FAIL run folder not removed'; $bad++ }
    }
    foreach ($n in $script:SetNames) { Set-ProcEnv $n $saved[$n] }
  }

  $pre = Get-Prereqs
  foreach ($it in $pre.Items) {
    if ($it.Ok) { Say "prereq present: $($it.Name)" } else { Say "prereq MISSING: $($it.Name)" }
  }
  if (Test-LargePagePrivilege) { Say 'large pages: SeLockMemoryPrivilege held' } else { Say 'large pages: SeLockMemoryPrivilege not held (the miner falls back to normal pages)' }

  if ($bad -gt 0) { Say "DRY-RUN FAILED: $bad"; return 1 }
  Say 'DRY-RUN OK'
  return 0
}

# ---------------------------------------------------------------- real run

# r46f (PSA46f-H1): what node --test has written to the file $Path since the
# last call, whole lines only, each through Say (and so the filter). $At keeps
# how far each file has been shown. -Rest $true also prints a last line with
# no line end yet. The file is opened for reading while node still writes it.
# It writes nothing to the pipeline (its callers return a value) and never
# throws: a read that fails is tried again at the next call, and said in
# fixed words when it was the last one.
function Show-TestOutput([string]$Path, $At, [bool]$Rest = $false) {
  try {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $from = [long]0
    if ($At.ContainsKey($Path)) { $from = [long]$At[$Path] }
    $buf = $null
    $got = 0
    $fs = New-Object System.IO.FileStream -ArgumentList $Path, ([System.IO.FileMode]::Open), ([System.IO.FileAccess]::Read), ([System.IO.FileShare]::ReadWrite)
    try {
      $n = [int][Math]::Min([long]($fs.Length - $from), [long]4MB)
      if ($n -gt 0) {
        $buf = New-Object byte[] $n
        [void]$fs.Seek($from, [System.IO.SeekOrigin]::Begin)
        $got = [int]$fs.Read($buf, 0, $n)
      }
    } finally { $fs.Dispose() }
    if ($got -le 0) { return }
    # Up to the last line end (byte 10 is never part of a longer UTF-8 character).
    $take = 0
    for ($j = $got - 1; $j -ge 0; $j--) { if ($buf[$j] -eq 10) { $take = $j + 1; break } }
    if ($Rest -or ($take -eq 0 -and $got -ge 4MB)) { $take = $got }
    if ($take -eq 0) { return }
    $text = [System.Text.Encoding]::UTF8.GetString($buf, 0, $take)
    $At[$Path] = $from + $take
    $lines = @($text -split "\r?\n")
    $count = $lines.Count
    if ($text.EndsWith("`n")) { $count-- }
    for ($j = 0; $j -lt $count; $j++) { Say $lines[$j] }
  } catch {
    if ($Rest) { Say 'test output: the rest of it could not be read from the run folder' }
  }
}

function Invoke-RealRun {
  $h = Test-HostGuard $env:COMPUTERNAME $false ([bool]$AllowOtherHostForDryRun)
  if ($h) { Say "REFUSED host: $h"; return 2 }
  $e = @(Test-EnvGuard (Get-GuardEnv))
  if ($e.Count -gt 0) { foreach ($x in $e) { Say "REFUSED env: $x" }; return 2 }
  if (@(Get-Process -Name 'ShearK-Miner' -ErrorAction SilentlyContinue).Count -gt 0) { Say 'REFUSED: a ShearK-Miner already runs on this host (one full-dataset miner per host)'; return 2 }
  $pre = Get-Prereqs
  $missing = @($pre.Items | Where-Object { -not $_.Ok })
  if ($missing.Count -gt 0) { foreach ($it in $missing) { Say "REFUSED prereq missing: $($it.Name)" }; return 2 }
  $totalMB = Get-TotalMB
  $free = Get-FreeMB
  $m = Test-MemoryGuard $free $MinFreeMB
  if ($m) { Say "REFUSED memory: $m"; return 2 }
  if ($MaxHours -le 0) { Say 'REFUSED: -MaxHours must be above 0'; return 2 }
  if (Test-LargePagePrivilege) { Say 'large pages: SeLockMemoryPrivilege held' } else { Say 'large pages: SeLockMemoryPrivilege not held (the miner falls back to normal pages)' }

  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $saved = @{}
  foreach ($n in $script:SetNames) { $saved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }
  $dir = $null
  $dog = $null
  $state = $null
  $proc = $null
  $code = 0
  $aborted = $false
  $cleanupBad = $false
  $testOut = ''
  $testErr = ''
  $shown = @{}
  try {
    $dir = New-RunDir
    # Not *.log: -LogCopyDir and the boot-line search read every *.log here.
    $testOut = Join-Path $dir 'node-test.out'
    $testErr = Join-Path $dir 'node-test.err'
    Set-ProcEnv 'MONEY_FLOW_TMP' $dir
    Set-ProcEnv 'MONEY_FLOW_PIDFILE' (Join-Path $dir 'pids.txt')
    Set-ProcEnv 'MONEY_FLOW_MODE' 'solo'
    Set-ProcEnv 'SHEAR_HASH_BACKEND' 'jit-full'
    Set-ProcEnv 'SHEAR_TEST_HASH_BACKEND' 'jit-full'
    Set-ProcEnv 'SHEAR_SEEDS' $null
    Set-ProcEnv 'SHEAR_V3_LIB' $pre.V3Dll
    Set-ProcEnv 'SHEAR_ADMIT_LIB' $pre.AdmitDll
    $e = @(Test-EnvGuard (Get-GuardEnv))
    if ($e.Count -gt 0) { foreach ($x in $e) { Say "REFUSED env: $x" }; $code = 2; return $code }

    $state = New-RunState $MinFreeMB $env:MONEY_FLOW_PIDFILE
    $state.LowestFreeMB = $free
    $dog = Start-Watchdog $state
    Say "start: $($script:TestCmd) (MONEY_FLOW_MODE=solo, cap $MaxHours h, floor $MinFreeMB MB)"
    $nodeExe = (Get-Command node).Source
    # r46f (PSA46f-H1): stdout and stderr go into the run folder, never straight
    # to the console; Show-TestOutput prints them through the filter.
    $proc = Start-Process -FilePath $nodeExe -ArgumentList '--test', '--test-concurrency=1', '--test-reporter=spec', $script:TestRel -WorkingDirectory $script:RepoRoot -NoNewWindow -PassThru -RedirectStandardOutput $testOut -RedirectStandardError $testErr
    $null = $proc.Handle
    $state.TestPid = $proc.Id

    $deadline = (Get-Date).AddHours($MaxHours)
    $bootSeen = $false
    $bootAt = $null
    $bindChecked = $false
    $nextBind = Get-Date
    while (-not $proc.HasExited) {
      Show-TestOutput $testOut $shown
      Show-TestOutput $testErr $shown
      if ($state.Aborted) { $aborted = $true; break }
      if ((Get-Date) -gt $deadline) {
        $state.Aborted = $true; $aborted = $true
        Say "ABORT wall-clock cap $MaxHours h reached"
        $state.Stopped = Stop-Recorded $state
        break
      }
      $table = Update-Tracked $state
      if (-not $bootSeen) {
        if (Find-NodeBoot $dir) { $bootSeen = $true; $bootAt = Get-Date; Say 'node boot line seen: bind check starts' }
      }
      if ($bootSeen -and (Get-Date) -ge $nextBind) {
        $pids = @($state.Tracked.Keys | ForEach-Object { [int]$_ })
        $nodePids = @($pids | Where-Object { $table.ContainsKey($_) -and $table[$_].Cmd -match 'regtest_node\.mjs' })
        $v = @()
        if ($nodePids.Count -eq 0) {
          $v = @('no node process among the recorded PIDs')
        } else {
          try {
            $v = @(Test-NodeBind (Get-ListenRecords $pids) $nodePids)
          } catch {
            $v = @("the listening sockets could not be read: $($_.Exception.Message)")
          }
        }
        if ($v.Count -eq 0) {
          if (-not $bindChecked) { Say "bind check: ok (node sockets on 127.0.0.1 only)" }
          $bindChecked = $true
          $nextBind = (Get-Date).AddSeconds(10)
        } elseif ($bindChecked -or ((Get-Date) - $bootAt).TotalSeconds -gt 30) {
          # Once a check passed, any later violation aborts at once; before the
          # first pass the node gets 30 s for its PID to land and its sockets to open.
          $state.Aborted = $true; $aborted = $true
          foreach ($x in $v) { Say "ABORT bind: $x" }
          $state.Stopped = Stop-Recorded $state
          break
        }
      }
      Start-Sleep -Seconds 2
    }
    if (-not $aborted -and $state.Aborted) { $aborted = $true }
    if (-not $aborted) {
      $proc.WaitForExit()
      $code = [int]$proc.ExitCode
      Show-TestOutput $testOut $shown $true
      Show-TestOutput $testErr $shown $true
      Say "test exit code: $code"
      if (-not $bindChecked) {
        Say 'ABORT bind-unchecked: the node never booted, so its sockets were never proven local'
        $aborted = $true
      }
    }
  } catch {
    $code = 2
    Say "MONEY_FLOW_WINDOWS_NODE REFUSED: $($_.Exception.Message)"
  } finally {
    if ($state) {
      [void](Update-Tracked $state)
      [void](Stop-Recorded $state)
      $until = (Get-Date).AddSeconds(20)
      while ((Get-Date) -lt $until -and (Get-AliveTracked $state) -gt 0) { Start-Sleep -Milliseconds 500 }
      $left = Get-AliveTracked $state
      if ($left -gt 0) { Say "CLEANUP: $left run process(es) still running"; $cleanupBad = $true } else { Say 'cleanup: every recorded process stopped' }
    }
    # What the test wrote and has not been shown yet (an abort, an error, or
    # lines of a process stopped just now), before the run folder goes.
    if ($testOut) {
      Show-TestOutput $testOut $shown $true
      Show-TestOutput $testErr $shown $true
    }
    if ($dog) {
      $errs = Stop-Watchdog $dog $state
      if ($errs -gt 0 -or $state.ContainsKey('LastError')) { Say 'watchdog: raised errors (see above)' }
    }
    if ($dir) {
      if ($LogCopyDir) {
        try {
          New-Item -ItemType Directory -Force -Path $LogCopyDir | Out-Null
          $base = $dir.TrimEnd('\') + '\'
          foreach ($f in @(Get-ChildItem -LiteralPath $dir -Recurse -File -Filter '*.log' -ErrorAction SilentlyContinue)) {
            $rel = $f.FullName.Substring($base.Length) -replace '[\\/]', '_'
            Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $LogCopyDir $rel) -Force
          }
          Say 'logs: copied to -LogCopyDir'
        } catch { Say 'logs: copy failed' }
      }
      if (Remove-RunDir $dir) { Say 'run folder: removed (datadirs included) and checked gone' } else { Say 'CLEANUP: run folder NOT removed'; $cleanupBad = $true }
    }
    foreach ($n in $script:SetNames) { Set-ProcEnv $n $saved[$n] }
    $sw.Stop()
    $lowest = $free
    if ($state -and $state.LowestFreeMB -lt $lowest) { $lowest = [int]$state.LowestFreeMB }
    # In seconds: the filter reads hh:mm:ss as an address and hides it.
    Say "run time: $([int]$sw.Elapsed.TotalSeconds) s"
    Say "peak memory used: $($totalMB - $lowest) MB of $totalMB MB; lowest free: $lowest MB (floor $MinFreeMB MB)"
  }
  if ($aborted) { return 3 }
  if ($cleanupBad -and $code -eq 0) { return 5 }
  return $code
}

# ---------------------------------------------------------------- main

$rc = 0
if ($GuardSelfTest) {
  $f = Invoke-GuardSelfTest
  if ($f -gt 0) { $rc = 1 }
}
if ($DryRun) {
  $d = Invoke-DryRun
  if ($d -ne 0) { $rc = $d }
}
if (-not $GuardSelfTest -and -not $DryRun) {
  $rc = Invoke-RealRun
}
exit $rc
