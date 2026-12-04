# Only processes whose executable is inside this smoke test's private directory
# belong to the fixture. PID/status files are deliberately not used: startup can
# fail before they are written, and guardian refresh can replace their owner.
function Get-KageSmokeProcesses {
    param([Parameter(Mandatory)][string]$WorkRoot)
    $root = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($WorkRoot))
    $buildRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../build'))
    if ([IO.Path]::GetDirectoryName($root) -ine $buildRoot -or
        [IO.Path]::GetFileName($root) -notmatch '^cli-smoke-[0-9a-f]{32}$') {
        throw "Not an isolated CLI smoke directory: $root"
    }
    $prefix = $root + [IO.Path]::DirectorySeparatorChar
    Get-CimInstance Win32_Process -Filter "Name = 'Kage.exe' OR Name = 'Kage.Guardian.exe'" -ErrorAction Stop |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) }
}

function Stop-KageSmokeProcess {
    param([Parameter(Mandatory)]$Snapshot)
    $process = Get-Process -Id $Snapshot.ProcessId -ErrorAction SilentlyContinue
    if (!$process) { return }
    try {
        # Opening the process and checking both image and creation time prevents
        # a recycled PID from targeting an unrelated process.
        # CIM stores microseconds while Process.StartTime retains 100 ns ticks.
        if ($process.Path -ine $Snapshot.ExecutablePath -or
            [Math]::Abs(($process.StartTime.ToUniversalTime() - $Snapshot.CreationDate.ToUniversalTime()).TotalMilliseconds) -ge 1) { return }
        $process.Kill()
        if (!$process.WaitForExit(3000)) { Write-Warning "Smoke process $($Snapshot.ProcessId) is still exiting." }
    } catch [ArgumentException] {
        # The process may exit between enumeration and opening its handle.
    } catch [InvalidOperationException] {
        if (!$process.HasExited) { throw }
    } finally { $process.Dispose() }
}

function Stop-KageSmokeFixture {
    param([Parameter(Mandatory)][string]$WorkRoot, [scriptblock]$ExitAgent)
    # Validate before writing anything or invoking the optional CLI callback.
    $owned = @(Get-KageSmokeProcesses -WorkRoot $WorkRoot)
    $guardianRoot = Join-Path $WorkRoot 'profile with spaces/guardian'
    if (Test-Path -LiteralPath $guardianRoot) {
        [IO.File]::WriteAllText((Join-Path $guardianRoot 'stop'), 'smoke test cleanup')
    }
    $deadline = [DateTime]::UtcNow.AddSeconds(20)
    $emptyChecks = 0
    $exitRequested = $false
    do {
        # Stop all guardian/refresh/standby images first so none can restart an
        # Agent after cleanup, including instances absent from status.json.
        foreach ($entry in @($owned | Where-Object Name -eq 'Kage.Guardian.exe')) {
            Stop-KageSmokeProcess -Snapshot $entry
        }
        if (!$exitRequested -and $ExitAgent -and @($owned | Where-Object Name -eq 'Kage.exe').Count) {
            $exitRequested = $true
            try { $null = & $ExitAgent } catch { Write-Verbose "CLI exit failed; terminating the isolated fixture: $_" }
        }
        $owned = @(Get-KageSmokeProcesses -WorkRoot $WorkRoot)
        foreach ($entry in $owned) { Stop-KageSmokeProcess -Snapshot $entry }
        $owned = @(Get-KageSmokeProcesses -WorkRoot $WorkRoot)
        if ($owned.Count) { $emptyChecks = 0 } else { $emptyChecks++ }
        if ($emptyChecks -ge 2) { return }
        Start-Sleep -Milliseconds 250
        $owned = @(Get-KageSmokeProcesses -WorkRoot $WorkRoot)
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "CLI smoke cleanup left isolated processes running: $($owned.ProcessId -join ', ')"
}
