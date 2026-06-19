#Requires -RunAsAdministrator
#Requires -Modules WebAdministration

<#
.SYNOPSIS
    Monitors IIS application pool states and auto-restarts stopped pools.

.DESCRIPTION
    Polls all IIS application pools every 60 seconds. When a stopped pool is
    detected, captures related Windows Event Log errors from the last 10 minutes,
    restarts the pool, and logs all actions with timestamps.

.PARAMETER DryRun
    Reports what the script would do without actually restarting any pool.

.PARAMETER IntervalSeconds
    Polling interval in seconds. Defaults to 60.

.PARAMETER LogPath
    Path to the log file. Defaults to C:\Logs\iis-monitor.log.

.EXAMPLE
    .\iis-pool-monitor.ps1
    .\iis-pool-monitor.ps1 -DryRun
    .\iis-pool-monitor.ps1 -DryRun -IntervalSeconds 30
#>

[CmdletBinding()]
param(
    [switch]$DryRun,

    [ValidateRange(10, 3600)]
    [int]$IntervalSeconds = 60,

    [string]$LogPath = 'C:\Logs\iis-monitor.log'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Globals
# ---------------------------------------------------------------------------
$script:StopMonitoring    = $false
$script:RollbackExecuted  = $false
$script:MonitorMutex      = $null
# Snapshot of pool states captured at startup for rollback
$script:PoolStateSnapshot = @{}

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
function Initialize-LogFile {
    # Called once at startup to create the log directory and verify write access.
    $logDir = Split-Path -Parent $script:LogPath
    if (-not (Test-Path $logDir)) {
        try {
            New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        }
        catch {
            Write-Warning "Cannot create log directory '$logDir': $_"
        }
    }
    # Touch the file to confirm write access early.
    try {
        Add-Content -Path $script:LogPath -Value '' -Encoding UTF8 -ErrorAction Stop
    }
    catch {
        Write-Warning "Log file '$($script:LogPath)' is not writable: $_"
    }
}

function Write-Log {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [ValidateSet('INFO', 'WARN', 'ERROR', 'DRYRUN')]
        [string]$Level = 'INFO'
    )

    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line       = "[$timestamp] [$Level] $Message"

    # Write-Information is capturable/redirectable and passes PSScriptAnalyzer
    Write-Information $line -InformationAction Continue

    try {
        Add-Content -Path $script:LogPath -Value $line -Encoding UTF8
    }
    catch {
        Write-Warning "Cannot write to log file '$($script:LogPath)': $_"
    }
}

# ---------------------------------------------------------------------------
# Snapshot - capture current pool states for rollback
# ---------------------------------------------------------------------------
function Save-PoolStateSnapshot {
    Write-Log 'Capturing application pool state snapshot for rollback.'
    try {
        $pools = @(Get-WebConfiguration 'system.applicationHost/applicationPools/add')
        foreach ($pool in $pools) {
            $state = (Get-WebAppPoolState -Name $pool.Name).Value
            $script:PoolStateSnapshot[$pool.Name] = $state
            Write-Log "  Snapshot: '$($pool.Name)' = $state"
        }
    }
    catch {
        Write-Log "Failed to capture pool snapshot: $_" -Level ERROR
    }
}

# ---------------------------------------------------------------------------
# Rollback - stop the monitoring loop and restore snapshotted pool states
# ---------------------------------------------------------------------------
function Invoke-Rollback {
    # Guard: only execute once, even if called from both EngineEvent and finally block.
    if ($script:RollbackExecuted) {
        Write-Log 'Rollback already executed; skipping duplicate call.'
        return
    }
    $script:RollbackExecuted = $true

    Write-Log '--- ROLLBACK INITIATED ---' -Level WARN

    # Signal the monitoring loop to stop
    $script:StopMonitoring = $true

    if ($script:PoolStateSnapshot.Count -eq 0) {
        Write-Log 'No snapshot available; skipping pool state restoration.' -Level WARN
        return
    }

    foreach ($poolName in $script:PoolStateSnapshot.Keys) {
        $targetState = $script:PoolStateSnapshot[$poolName]
        try {
            $currentState = (Get-WebAppPoolState -Name $poolName).Value

            if ($targetState -eq 'Started' -and $currentState -ne 'Started') {
                Write-Log "Rollback: starting pool '$poolName' (was $currentState, snapshot=$targetState)."
                if (-not $DryRun) {
                    Start-WebAppPool -Name $poolName
                }
                else {
                    Write-Log "DryRun: would start pool '$poolName'." -Level DRYRUN
                }
            }
            elseif ($targetState -eq 'Stopped' -and $currentState -ne 'Stopped') {
                Write-Log "Rollback: stopping pool '$poolName' (was $currentState, snapshot=$targetState)."
                if (-not $DryRun) {
                    Stop-WebAppPool -Name $poolName
                }
                else {
                    Write-Log "DryRun: would stop pool '$poolName'." -Level DRYRUN
                }
            }
            else {
                Write-Log "Rollback: pool '$poolName' already in target state ($targetState); no action needed."
            }
        }
        catch {
            Write-Log "Rollback failed for pool '$poolName': $_" -Level ERROR
        }
    }

    Write-Log '--- ROLLBACK COMPLETE ---' -Level WARN
}

# ---------------------------------------------------------------------------
# Event log capture - last N minutes of Application/System errors
# ---------------------------------------------------------------------------
function Get-RecentIisError {
    param(
        [Parameter(Mandatory)]
        [string]$PoolName,

        [int]$LookbackMinutes = 10
    )

    $since = (Get-Date).AddMinutes(-$LookbackMinutes)
    $errors = @()

    $logSources = @(
        @{ LogName = 'Application'; ProviderName = 'WAS'                },
        @{ LogName = 'Application'; ProviderName = 'W3SVC'              },
        @{ LogName = 'Application'; ProviderName = 'ASP.NET'            },
        @{ LogName = 'System';      ProviderName = 'Service Control Manager' }
    )

    foreach ($src in $logSources) {
        try {
            $events = Get-WinEvent -FilterHashtable @{
                LogName      = $src.LogName
                ProviderName = $src.ProviderName
                Level        = 1, 2   # Critical, Error
                StartTime    = $since
            } -ErrorAction SilentlyContinue

            if ($events) {
                $errors += $events
            }
        }
        catch {
            Write-Verbose "Event provider '$($src.ProviderName)' not available on this server; skipping."
        }
    }

    # Also try a broad Application log search containing the pool name
    try {
        $appEvents = Get-WinEvent -FilterHashtable @{
            LogName   = 'Application'
            Level     = 1, 2
            StartTime = $since
        } -ErrorAction SilentlyContinue |
            Where-Object { $_.Message -like "*$PoolName*" }

        if ($appEvents) {
            $errors += $appEvents
        }
    }
    catch {
        Write-Verbose "Broad Application log search for pool '$PoolName' encountered an error; skipping."
    }

    # Deduplicate by RecordId
    $errors = $errors | Sort-Object TimeCreated -Descending |
              Group-Object RecordId | ForEach-Object { $_.Group[0] }

    return $errors
}

# ---------------------------------------------------------------------------
# Restart a single stopped pool (idempotent)
# ---------------------------------------------------------------------------
function Restart-StoppedPool {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$PoolName
    )

    try {
        # --- Idempotency check ---
        $state = (Get-WebAppPoolState -Name $PoolName).Value

        if ($state -eq 'Started') {
            Write-Log "Pool '$PoolName' is already running (state=$state); restart not needed."
            return
        }

        if ($state -eq 'Starting') {
            Write-Log "Pool '$PoolName' is already starting; skipping restart." -Level WARN
            return
        }

        # --- Capture event log errors before restart ---
        Write-Log "Capturing Windows Event Log errors for pool '$PoolName' (last 10 minutes)..."
        $recentErrors = Get-RecentIisError -PoolName $PoolName -LookbackMinutes 10

        if ($recentErrors.Count -gt 0) {
            Write-Log "Found $($recentErrors.Count) recent error event(s) related to '$PoolName':" -Level WARN
            foreach ($evt in $recentErrors | Select-Object -First 10) {
                $evtLine = "  [EventId=$($evt.Id)] [$($evt.ProviderName)] $($evt.TimeCreated.ToString('HH:mm:ss')) -- " +
                           ($evt.Message -replace "`r?`n", ' ' | ForEach-Object { $_.Substring(0, [Math]::Min($_.Length, 200)) })
                Write-Log $evtLine -Level WARN
            }
        }
        else {
            Write-Log "No recent error events found for pool '$PoolName'."
        }

        # --- Restart action ---
        if ($DryRun) {
            Write-Log "DryRun: would restart application pool '$PoolName' (current state: $state)." -Level DRYRUN
        }
        else {
            Write-Log "Restarting application pool '$PoolName' (current state: $state)..."
            if ($PSCmdlet.ShouldProcess($PoolName, 'Start-WebAppPool')) {
                Start-WebAppPool -Name $PoolName

                # Verify the pool started
                $newState = (Get-WebAppPoolState -Name $PoolName).Value
                if ($newState -eq 'Started' -or $newState -eq 'Starting') {
                    Write-Log "Pool '$PoolName' restarted successfully (new state: $newState)."
                }
                else {
                    Write-Log "Pool '$PoolName' restart attempted but new state is '$newState'." -Level WARN
                }
            }
        }
    }
    catch {
        Write-Log "Error while handling pool '$PoolName': $_" -Level ERROR
    }
}

# ---------------------------------------------------------------------------
# Single monitoring pass - check all pools
# ---------------------------------------------------------------------------
function Invoke-MonitoringPass {
    try {
        $pools = @(Get-WebConfiguration 'system.applicationHost/applicationPools/add')
    }
    catch {
        Write-Log "Failed to enumerate application pools: $_" -Level ERROR
        return
    }

    if (-not $pools) {
        Write-Log 'No application pools found.' -Level WARN
        return
    }

    $stoppedCount = 0

    foreach ($pool in $pools) {
        try {
            $state = (Get-WebAppPoolState -Name $pool.Name).Value

            if ($state -eq 'Stopped') {
                $stoppedCount++
                Write-Log "Pool '$($pool.Name)' is STOPPED." -Level WARN
                Restart-StoppedPool -PoolName $pool.Name
            }
            else {
                Write-Log "Pool '$($pool.Name)' state: $state"
            }
        }
        catch {
            Write-Log "Cannot read state of pool '$($pool.Name)': $_" -Level ERROR
        }
    }

    if ($stoppedCount -eq 0) {
        Write-Log "All $($pools.Count) pool(s) are running normally."
    }
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------

# Enforce single instance via a named system-wide mutex.
$mutexAcquired = $false
try {
    $script:MonitorMutex = New-Object System.Threading.Mutex($true, 'Global\IISPoolMonitor', [ref]$mutexAcquired)
}
catch [System.UnauthorizedAccessException] {
    # Mutex exists but we cannot acquire it (another instance owns it).
    $mutexAcquired = $false
}

if (-not $mutexAcquired) {
    Write-Warning 'Another instance of iis-pool-monitor.ps1 is already running. Exiting.'
    exit 1
}

# Initialise the log file before any Write-Log call.
Initialize-LogFile

# Register clean exit on Ctrl+C / PowerShell.Exiting
Register-EngineEvent -SourceIdentifier PowerShell.Exiting -Action {
    Write-Log '--- PowerShell.Exiting event received; stopping monitor. ---'
    Invoke-Rollback
} | Out-Null

Write-Log '========================================================'
Write-Log " IIS Application Pool Monitor starting"
Write-Log " DryRun        : $DryRun"
Write-Log " Interval      : ${IntervalSeconds}s"
Write-Log " Log file      : $LogPath"
Write-Log '========================================================'

# Verify WebAdministration module is available
try {
    Import-Module WebAdministration -ErrorAction Stop
    Write-Log 'WebAdministration module loaded.'
}
catch {
    Write-Log "Cannot load WebAdministration module: $_" -Level ERROR
    exit 1
}

Save-PoolStateSnapshot

try {
    while (-not $script:StopMonitoring) {
        Write-Log '--- Monitoring pass start ---'
        Invoke-MonitoringPass
        Write-Log "--- Monitoring pass end; next check in ${IntervalSeconds}s ---"

        # Sleep in 1-second increments so Ctrl+C is responsive
        for ($i = 0; $i -lt $IntervalSeconds; $i++) {
            if ($script:StopMonitoring) { break }
            Start-Sleep -Seconds 1
        }
    }
}
catch {
    Write-Log "Unexpected error in monitoring loop: $_" -Level ERROR
}
finally {
    Write-Log 'Monitor loop exited. Invoking rollback / cleanup...'
    Invoke-Rollback
    Write-Log 'IIS Application Pool Monitor stopped.'

    # Release the single-instance mutex so a new instance can start.
    if ($script:MonitorMutex -ne $null) {
        try   { $script:MonitorMutex.ReleaseMutex() } catch { }
        $script:MonitorMutex.Dispose()
        $script:MonitorMutex = $null
    }
}
