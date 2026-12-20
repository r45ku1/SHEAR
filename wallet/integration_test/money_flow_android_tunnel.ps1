# The ssh tunnel for the money-flow phone leg (run_money_flow_android.ps1),
# Windows PowerShell 5.1. Dot-source it:  . "$PSScriptRoot\money_flow_android_tunnel.ps1"
#
# Open-MoneyFlowTunnel -Alias <ssh config host> -RemotePort <port> [-RemoteProbePort <port>]
#   starts `ssh -N -L 127.0.0.1:<local>:127.0.0.1:<remote> <alias>` (one -L per
#   port), local ports picked free on 127.0.0.1, and returns
#   { Pid, LocalPort, LocalProbePort } once every local port accepts. The
#   host is named only by its alias from the user's ssh config, never by
#   address.
#   -ErrLog <file> keeps ssh's stderr there.
# Get-MoneyFlowTunnelLost -Tunnel <that object>
#   $null while ssh runs; once it has exited, its rc and last stderr line.
# Restore-MoneyFlowTunnel -Tunnel <that object>
#   after an exit, ssh again on the same local ports; $true once they accept.
# Close-MoneyFlowTunnel -Tunnel <that object>
#   stops ssh by the recorded process id (only that one).
# Get-MoneyFlowTunnelArgs  the ssh arguments, for a dry run to print.

function Test-MoneyFlowAlias([string]$Alias) {
  if ($Alias -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { return $false }
  if ($Alias -match '^\d+(\.\d+){3}$') { return $false }
  return $true
}

function Get-MoneyFlowFreePort {
  # A 127.0.0.1 port-0 listener, closed at once: the port it was given is free.
  $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
  try {
    $l.Start()
    return ([System.Net.IPEndPoint]$l.LocalEndpoint).Port
  } finally {
    $l.Stop()
  }
}

function Test-MoneyFlowLoopbackPort([int]$Port) {
  $c = New-Object System.Net.Sockets.TcpClient
  try {
    $c.Connect('127.0.0.1', $Port)
    return $true
  } catch {
    return $false
  } finally {
    $c.Close()
  }
}

function Get-MoneyFlowTunnelArgs([string]$Alias, [int]$LocalPort, [int]$RemotePort, [int]$LocalProbePort = 0, [int]$RemoteProbePort = 0) {
  $a = @('-N', '-o', 'BatchMode=yes', '-o', 'ExitOnForwardFailure=yes', '-o', 'ServerAliveInterval=15',
    '-L', "127.0.0.1:${LocalPort}:127.0.0.1:$RemotePort")
  if ($LocalProbePort -gt 0 -and $RemoteProbePort -gt 0) { $a += @('-L', "127.0.0.1:${LocalProbePort}:127.0.0.1:$RemoteProbePort") }
  return $a + @($Alias)
}

function Open-MoneyFlowTunnel {
  param(
    [Parameter(Mandatory = $true)][string]$Alias,
    [Parameter(Mandatory = $true)][int]$RemotePort,
    [int]$RemoteProbePort = 0,
    [int]$UpSeconds = 30,
    [string]$ErrLog = ''
  )
  if (-not (Test-MoneyFlowAlias $Alias)) { throw 'the alias must be an ssh config host name, not an address or option' }
  $local = Get-MoneyFlowFreePort
  $probe = if ($RemoteProbePort -gt 0) { Get-MoneyFlowFreePort } else { 0 }
  $sshArgs = Get-MoneyFlowTunnelArgs $Alias $local $RemotePort $probe $RemoteProbePort
  if ($ErrLog) {
    # ssh's own words (why it exited), read by Get-MoneyFlowTunnelLost.
    $p = Start-Process -FilePath (Get-Command ssh).Source -ArgumentList $sshArgs -PassThru -WindowStyle Hidden `
      -RedirectStandardError $ErrLog -RedirectStandardOutput "$ErrLog.out"
  } else {
    $p = Start-Process -FilePath (Get-Command ssh).Source -ArgumentList $sshArgs -PassThru -WindowStyle Hidden
  }
  $null = $p.Handle  # keeps ExitCode readable after exit (PowerShell 5.1)
  $tunnel = [pscustomobject]@{ Pid = $p.Id; Process = $p; LocalPort = $local; LocalProbePort = $probe; ErrLog = $ErrLog;
    Args = $sshArgs; BaseErrLog = $ErrLog; Starts = 1 }
  $up = $false
  for ($i = 0; $i -lt ($UpSeconds * 2) -and -not $up; $i++) {
    if ($p.HasExited) { break }
    Start-Sleep -Milliseconds 500
    $up = (Test-MoneyFlowLoopbackPort $local) -and (($probe -eq 0) -or (Test-MoneyFlowLoopbackPort $probe))
  }
  if (-not $up) {
    Close-MoneyFlowTunnel $tunnel
    throw 'the ssh tunnel did not come up (alias, key or remote port?)'
  }
  return $tunnel
}

# $null while ssh runs; once it has exited, why (its rc and last stderr line).
function Get-MoneyFlowTunnelLost($Tunnel) {
  if ($null -eq $Tunnel -or -not $Tunnel.Process.HasExited) { return $null }
  $why = ''
  if ($Tunnel.ErrLog) {
    $why = "$(Get-Content $Tunnel.ErrLog -ErrorAction SilentlyContinue | Where-Object { $_.Trim() } | Select-Object -Last 1)".Trim()
  }
  if (-not $why) { $why = 'no message' }
  return "ssh rc $($Tunnel.Process.ExitCode): $(Hide-HostAddress $why)"
}

# Hide-HostAddress (and Get-NoSummaryTail): one copy for every runner (round 46).
. (Join-Path $PSScriptRoot 'run_host_filter.ps1')

# After an exit: ssh again with the same arguments, so the same local ports
# (adb reverse and the app keep theirs). The tunnel's Pid and Process become
# the new ssh's; each start has its own stderr file. $true once every local
# port accepts, $false after [UpSeconds] or an ssh exit.
function Restore-MoneyFlowTunnel($Tunnel, [int]$UpSeconds = 30) {
  $n = $Tunnel.Starts
  $Tunnel.Starts = $n + 1
  if ($Tunnel.BaseErrLog) {
    $Tunnel.ErrLog = "$($Tunnel.BaseErrLog).$n"
    $p = Start-Process -FilePath (Get-Command ssh).Source -ArgumentList $Tunnel.Args -PassThru -WindowStyle Hidden `
      -RedirectStandardError $Tunnel.ErrLog -RedirectStandardOutput "$($Tunnel.ErrLog).out"
  } else {
    $p = Start-Process -FilePath (Get-Command ssh).Source -ArgumentList $Tunnel.Args -PassThru -WindowStyle Hidden
  }
  $null = $p.Handle
  $Tunnel.Pid = $p.Id
  $Tunnel.Process = $p
  for ($i = 0; $i -lt ($UpSeconds * 2); $i++) {
    if ($p.HasExited) { return $false }
    Start-Sleep -Milliseconds 500
    if ((Test-MoneyFlowLoopbackPort $Tunnel.LocalPort) -and
        (($Tunnel.LocalProbePort -eq 0) -or (Test-MoneyFlowLoopbackPort $Tunnel.LocalProbePort))) { return $true }
  }
  return $false
}

function Close-MoneyFlowTunnel($Tunnel) {
  if ($null -eq $Tunnel -or -not $Tunnel.Pid) { return }
  try { Stop-Process -Id $Tunnel.Pid -Force -ErrorAction Stop } catch {}
}
