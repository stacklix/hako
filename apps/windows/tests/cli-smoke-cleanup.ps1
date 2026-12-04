#requires -Version 7.0
param([Parameter(Mandatory)][string]$Executable)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'smoke-cleanup.ps1')
$source = (Resolve-Path -LiteralPath $Executable).Path
$buildRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../build'))
$roots = [Collections.Generic.List[string]]::new()

function New-CleanupFixture {
    $root = Join-Path $buildRoot ('cli-smoke-' + [Guid]::NewGuid().ToString('N'))
    $roots.Add($root)
    $installation = Join-Path $root 'installation'
    New-Item -ItemType Directory -Path $installation -Force | Out-Null
    $exe = Join-Path $installation 'Kage.exe'
    Copy-Item -LiteralPath $source -Destination $exe
    $profile = Join-Path $root 'profile with spaces'
    foreach ($arguments in @(@('key','generate'), @('config','set','--url','http://127.0.0.1:1','--account','cleanup-fixture'))) {
        $configure = [Diagnostics.ProcessStartInfo]::new($exe)
        $configure.UseShellExecute = $false
        $configure.CreateNoWindow = $true
        $configure.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
        $configure.RedirectStandardOutput = $true
        $configure.RedirectStandardError = $true
        foreach ($argument in ($arguments + @('--data-dir',$profile,'--json'))) { $configure.ArgumentList.Add($argument) }
        $configuration = [Diagnostics.Process]::Start($configure)
        try {
            $output = $configuration.StandardOutput.ReadToEndAsync()
            $errors = $configuration.StandardError.ReadToEndAsync()
            if (!$configuration.WaitForExit(15000)) { $configuration.Kill(); throw 'Fixture configuration timed out.' }
            if ($configuration.ExitCode -ne 0) { throw "Fixture configuration failed: $($errors.GetAwaiter().GetResult())" }
            $null = $output.GetAwaiter().GetResult()
        } finally { $configuration.Dispose() }
    }
    $start = [Diagnostics.ProcessStartInfo]::new($exe)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    foreach ($argument in @('--background','--data-dir',$profile)) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        do {
            if ($process.HasExited) { throw "Cleanup fixture exited early: $($process.ExitCode)" }
            $owned = @(Get-KageSmokeProcesses -WorkRoot $root)
            if (@($owned | Where-Object Name -eq 'Kage.Guardian.exe').Count -and
                (Test-Path -LiteralPath (Join-Path $profile 'logs/agent-session.json'))) { return $root }
            Start-Sleep -Milliseconds 150
        } while ([DateTime]::UtcNow -lt $deadline)
        throw 'Cleanup fixture did not start its Agent and guardian.'
    } finally { $process.Dispose() }
}

try {
    $survivor = New-CleanupFixture
    $survivorProcesses = @(Get-KageSmokeProcesses -WorkRoot $survivor)
    foreach ($scenario in @('normal','missing-state','exception-before-pid')) {
        $root = New-CleanupFixture
        $guardianRoot = Join-Path $root 'profile with spaces/guardian'
        $expectedFailure = $false
        try {
            if ($scenario -eq 'missing-state') {
                # No reliable metadata/PID is available to the cleanup code.
                foreach ($name in @('status.json','refresh.json')) {
                    $path = Join-Path $guardianRoot $name
                    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
                }
            }
            if ($scenario -eq 'exception-before-pid') {
                # Corrupt/stale state must not abort cleanup or target this
                # other fixture. Simulate failure before recording backgroundId.
                [IO.File]::WriteAllText((Join-Path $guardianRoot 'status.json'), '{invalid json')
                [IO.File]::WriteAllText((Join-Path $guardianRoot 'refresh.json'),
                    (@{ processId = $survivorProcesses[0].ProcessId } | ConvertTo-Json))
                throw 'Expected fixture failure before background PID was saved.'
            }
        } catch {
            if ($_.Exception.Message -ne 'Expected fixture failure before background PID was saved.') { throw }
            $expectedFailure = $true
        } finally {
            # Exercise forced cleanup even if the CLI itself cannot exit.
            Stop-KageSmokeFixture -WorkRoot $root -ExitAgent { throw 'Fixture CLI exit unavailable.' }
        }
        if ($scenario -eq 'exception-before-pid' -and !$expectedFailure) { throw 'Failure scenario did not execute.' }
        if (@(Get-KageSmokeProcesses -WorkRoot $root).Count) { throw "Processes survived $scenario cleanup." }
        foreach ($entry in $survivorProcesses) {
            if (!(Get-Process -Id $entry.ProcessId -ErrorAction SilentlyContinue)) { throw 'Cleanup stopped another fixture.' }
        }
        Write-Output "PASS: $scenario cleanup removes Agent/guardian processes and preserves another fixture."
    }
    $rejected = $false
    try { Stop-KageSmokeFixture -WorkRoot $buildRoot } catch { $rejected = $_.Exception.Message -like 'Not an isolated CLI smoke directory:*' }
    if (!$rejected) { throw 'Cleanup accepted a shared build directory.' }
    Write-Output 'PASS: cleanup rejects paths outside one isolated smoke fixture.'
} finally {
    $cleanupErrors = @()
    foreach ($root in $roots) {
        try { Stop-KageSmokeFixture -WorkRoot $root } catch { $cleanupErrors += $_ }
    }
    if ($cleanupErrors.Count) { throw ($cleanupErrors -join [Environment]::NewLine) }
}
