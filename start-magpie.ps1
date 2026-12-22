# One-click launcher for magpie (gateway + web UI).
# Usage: .\start-magpie.ps1 [run|start|stop|restart|status] [-NoOpen]
# `run` (default): keep magpie running in THIS window; Ctrl+C or closing the
#   window stops it. The gateway listens on http://127.0.0.1:3425 and the web
#   UI on http://127.0.0.1:3430 (signed-in link uses MAGPIE_WEB_KEY).
param(
  [ValidateSet('run', 'start', 'stop', 'restart', 'status')]
  [string]$Action = 'run',
  [switch]$NoOpen
)

$ErrorActionPreference = 'Stop'

# A job object with KILL_ON_JOB_CLOSE: when this launcher's PowerShell process
# ends (Ctrl+C, the window closed, or the launcher killed), Windows closes the
# job handle and ends every process in the job -- magpie and the plugin hosts
# it starts -- even if no console close event reaches them.
if (-not ('MagpieJob' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;

public static class MagpieJob {
  [StructLayout(LayoutKind.Sequential)]
  struct JOBOBJECT_BASIC_LIMIT_INFORMATION {
    public long PerProcessUserTimeLimit;
    public long PerJobUserTimeLimit;
    public uint LimitFlags;
    public UIntPtr MinimumWorkingSetSize;
    public UIntPtr MaximumWorkingSetSize;
    public uint ActiveProcessLimit;
    public UIntPtr Affinity;
    public uint PriorityClass;
    public uint SchedulingClass;
  }

  [StructLayout(LayoutKind.Sequential)]
  struct IO_COUNTERS {
    public ulong ReadOperationCount;
    public ulong WriteOperationCount;
    public ulong OtherOperationCount;
    public ulong ReadTransferCount;
    public ulong WriteTransferCount;
    public ulong OtherTransferCount;
  }

  [StructLayout(LayoutKind.Sequential)]
  struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION {
    public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
    public IO_COUNTERS IoInfo;
    public UIntPtr ProcessMemoryLimit;
    public UIntPtr JobMemoryLimit;
    public UIntPtr PeakProcessMemoryUsed;
    public UIntPtr PeakJobMemoryUsed;
  }

  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern IntPtr CreateJobObject(IntPtr lpJobAttributes, string lpName);

  [DllImport("kernel32.dll", SetLastError = true)]
  static extern bool SetInformationJobObject(IntPtr hJob, int infoClass, IntPtr lpJobObjectInfo, uint cbJobObjectInfoLength);

  [DllImport("kernel32.dll", SetLastError = true)]
  static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);

  [DllImport("kernel32.dll", SetLastError = true)]
  static extern bool CloseHandle(IntPtr hObject);

  const int JobObjectExtendedLimitInformation = 9;
  const uint JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x00002000;

  public static IntPtr Create() {
    IntPtr job = CreateJobObject(IntPtr.Zero, null);
    if (job == IntPtr.Zero) return IntPtr.Zero;
    var info = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
    info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    int len = Marshal.SizeOf(typeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION));
    IntPtr ptr = Marshal.AllocHGlobal(len);
    try {
      Marshal.StructureToPtr(info, ptr, false);
      if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, ptr, (uint)len)) {
        CloseHandle(job);
        return IntPtr.Zero;
      }
    } finally {
      Marshal.FreeHGlobal(ptr);
    }
    return job;
  }

  public static bool Attach(IntPtr job, Process proc) {
    return AssignProcessToJobObject(job, proc.Handle);
  }

  public static void Close(IntPtr job) {
    if (job != IntPtr.Zero) CloseHandle(job);
  }
}
'@
}

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Exe = Join-Path $Root 'magpie-dev.exe'
$RunDir = Join-Path $Root '.run'
$PidFile = Join-Path $RunDir 'magpie.pid'
$GatewayPort = 3425
$WebPort = 3430
$Gateway = "http://127.0.0.1:$GatewayPort"
$WebKey = if ($env:MAGPIE_WEB_KEY) { $env:MAGPIE_WEB_KEY } else { 'magpie-local-dev-key-2026' }
$WebLink = "http://127.0.0.1:$WebPort/?k=$WebKey"

function Test-Listening([int]$Port) {
  [bool](Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)
}

function Get-SavedPid {
  if (Test-Path $PidFile) {
    $raw = Get-Content $PidFile -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($raw -match '^\d+$') { return [int]$raw }
  }
  return $null
}

function Get-MagpieProcess {
  $saved = Get-SavedPid
  if ($saved) {
    $proc = Get-Process -Id $saved -ErrorAction SilentlyContinue
    if ($proc -and $proc.ProcessName -match '^magpie(-dev)?$') { return $proc }
  }
  $conn = Get-NetTCPConnection -LocalPort $GatewayPort -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($conn) {
    $proc = Get-Process -Id $conn.OwningProcess -ErrorAction SilentlyContinue
    if ($proc -and $proc.ProcessName -match '^magpie(-dev)?$') { return $proc }
  }
  return $null
}

function Show-Status {
  $proc = Get-MagpieProcess
  $gw = Test-Listening $GatewayPort
  $web = Test-Listening $WebPort
  if ($proc) {
    Write-Host "magpie is running (pid $($proc.Id))"
  } elseif ($gw -or $web) {
    Write-Host "magpie ports are in use by another process"
  } else {
    Write-Host "magpie is not running"
  }
  Write-Host ("  gateway : http://127.0.0.1:{0}  [{1}]" -f $GatewayPort, $(if ($gw) { 'up' } else { 'down' }))
  Write-Host ("  web UI  : {0}  [{1}]" -f $WebLink, $(if ($web) { 'up' } else { 'down' }))
}

function Stop-Magpie {
  $proc = Get-MagpieProcess
  if ($proc) {
    Stop-Process -Id $proc.Id -Force
    Start-Sleep -Milliseconds 800
    Write-Host "stopped magpie (pid $($proc.Id))"
  } else {
    Write-Host "magpie is not running"
  }
  Remove-Item $PidFile -ErrorAction SilentlyContinue
}

function Run-Magpie {
  $existing = Get-NetTCPConnection -LocalPort $GatewayPort -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($existing) {
    Write-Host "magpie is already running (pid $($existing.OwningProcess)) on $Gateway"
    if (-not $NoOpen) { Start-Process $WebLink }
    return
  }

  if (-not (Test-Path $Exe)) {
    Write-Host "magpie-dev.exe not found, building (go build -tags dev)..."
    Push-Location $Root
    try {
      & go build -tags dev -o $Exe .
      if ($LASTEXITCODE -ne 0) { throw "go build failed with exit code $LASTEXITCODE" }
    } finally {
      Pop-Location
    }
  }

  New-Item -ItemType Directory -Force -Path $RunDir | Out-Null
  $env:MAGPIE_WEB_KEY = $WebKey

  Write-Host "starting magpie..."
  $job = [MagpieJob]::Create()
  if ($job -eq [IntPtr]::Zero) {
    Write-Host "warning: could not create job object; closing this window may leave magpie running"
  }
  $proc = Start-Process -FilePath $Exe -ArgumentList 'serve', '--web' `
    -WorkingDirectory $Root -NoNewWindow -PassThru
  if ($job -ne [IntPtr]::Zero) {
    try {
      if (-not [MagpieJob]::Attach($job, $proc)) {
        Write-Host "warning: could not tie magpie to this window; closing this window may leave it running"
        [MagpieJob]::Close($job)
        $job = [IntPtr]::Zero
      }
    } catch {
      Write-Host "warning: could not tie magpie to this window: $($_.Exception.Message)"
      [MagpieJob]::Close($job)
      $job = [IntPtr]::Zero
    }
  }
  $proc.Id | Set-Content $PidFile -Encoding ascii

  $ready = $false
  for ($i = 0; $i -lt 60; $i++) {
    Start-Sleep -Milliseconds 500
    if ($proc.HasExited) { break }
    try {
      $r = Invoke-WebRequest -Uri "$Gateway/v1/models" -UseBasicParsing -TimeoutSec 3
      if ($r.StatusCode -eq 200) { $ready = $true; break }
    } catch { }
  }

  if (-not $ready) {
    if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
    if ($job -ne [IntPtr]::Zero) { [MagpieJob]::Close($job) }
    Write-Host "magpie did not start (see the messages above)."
    return
  }

  Write-Host ""
  Write-Host "magpie is running in this window (pid $($proc.Id))"
  Write-Host "  gateway : $Gateway"
  Write-Host "  web UI  : $WebLink"
  Write-Host "  Press Ctrl+C in this window, or close it, to stop magpie."
  Write-Host ""

  if (-not $NoOpen) { Start-Process $WebLink }

  try {
    $proc.WaitForExit()
  } finally {
    # On Ctrl+C magpie gets the console's interrupt too and drains on its own;
    # give it a few seconds to finish before closing the job. Closing the job
    # ends magpie and the plugin hosts it started, and also runs when this
    # launcher is stopped in any other way.
    if ($job -ne [IntPtr]::Zero) {
      if (-not $proc.HasExited) {
        $null = $proc.WaitForExit(10000)
      }
      [MagpieJob]::Close($job)
    }
    $saved = Get-SavedPid
    if ($saved -eq $proc.Id) {
      Remove-Item $PidFile -ErrorAction SilentlyContinue
    }
  }
  Write-Host "magpie stopped."
}

switch ($Action) {
  'run'     { Run-Magpie }
  'start'   { Run-Magpie }
  'stop'    { Stop-Magpie }
  'restart' { Stop-Magpie; Run-Magpie }
  'status'  { Show-Status }
}
