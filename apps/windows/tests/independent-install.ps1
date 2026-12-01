#requires -Version 7.0
$ErrorActionPreference = 'Stop'
$helper = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../scripts/independent-install.ps1'))
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot ("../build/independent-install-" + [guid]::NewGuid().ToString('N') + "/中文 ' fixture")))
New-Item -ItemType Directory -Path $root -Force | Out-Null
$parent = $null
$receipt = $null
function Wait-File([string]$Path) {
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    while (!(Test-Path -LiteralPath $Path)) {
        if ($parent -and $parent.HasExited) { throw ('Submitter exited: ' + $errors.GetAwaiter().GetResult()) }
        if ([DateTime]::UtcNow -ge $deadline) { throw "Timed out waiting for $Path" }
        Start-Sleep -Milliseconds 100
    }
}
try {
    $fixture = Join-Path $root 'fixture.ps1'
    @'
param([string]$Directory, [string]$Text, [bool]$Enabled)
$ErrorActionPreference = 'Stop'
if ($Text -cne "引号 ' space" -or !$Enabled) { throw 'Parameters changed during dispatch.' }
if ($env:KAGE_COMMAND_EXECUTABLE -or $env:KAGE_COMMAND_TASK_DIRECTORY) { throw 'Inherited guardian command context.' }
[IO.File]::WriteAllText((Join-Path $Directory 'ready'), "$PID")
Write-Output 'Independent installer ready.'
$deadline = [DateTime]::UtcNow.AddSeconds(40)
while (!(Test-Path -LiteralPath (Join-Path $Directory 'release'))) {
    if ([DateTime]::UtcNow -ge $deadline) { throw 'Fixture was not released.' }
    Start-Sleep -Milliseconds 100
}
Write-Output 'Independent installer survived submitter tree termination.'
[IO.File]::WriteAllText((Join-Path $Directory 'done'), "$PID")
'@ | Set-Content -LiteralPath $fixture -Encoding utf8
    $parentScript = Join-Path $root 'parent.ps1'
    @'
param([string]$Helper, [string]$Directory)
$ErrorActionPreference = 'Stop'
. $Helper
$env:KAGE_COMMAND_EXECUTABLE='fixture-host.exe'
$env:KAGE_COMMAND_TASK_DIRECTORY=$Directory
$result = Start-KageInstallTask -Script (Join-Path $Directory 'fixture.ps1') -Parameters @{
    Directory=$Directory;Text="引号 ' space";Enabled=$true
} -RecordRoot (Join-Path $Directory 'records')
[IO.File]::WriteAllText((Join-Path $Directory 'receipt.json'), ($result | ConvertTo-Json))
Start-Sleep -Seconds 60
'@ | Set-Content -LiteralPath $parentScript -Encoding utf8
    $start = [Diagnostics.ProcessStartInfo]::new((Join-Path $PSHOME 'pwsh.exe'))
    $start.UseShellExecute = $false; $start.CreateNoWindow = $true
    $start.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    foreach ($arg in @('-NoProfile','-NonInteractive','-File',$parentScript,'-Helper',$helper,'-Directory',$root)) { $start.ArgumentList.Add($arg) }
    $start.RedirectStandardError = $true
    $parent = [Diagnostics.Process]::Start($start)
    $errors = $parent.StandardError.ReadToEndAsync()
    Wait-File (Join-Path $root 'receipt.json')
    $receipt = Get-Content (Join-Path $root 'receipt.json') -Raw | ConvertFrom-Json
    Wait-File (Join-Path $root 'ready')
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while ((Get-Content $receipt.log -Raw) -notlike '*Independent installer ready.*') {
        if ([DateTime]::UtcNow -ge $deadline) { throw 'Running task output was not recorded before completion.' }
        Start-Sleep -Milliseconds 100
    }
    $parent.Kill($true)
    if (!$parent.WaitForExit(10000)) { throw 'Submitter did not stop.' }
    $parent.Dispose(); $parent = $null
    [IO.File]::WriteAllText((Join-Path $root 'release'), 'continue')
    Wait-File (Join-Path $root 'done')
    $deadline = [DateTime]::UtcNow.AddSeconds(15)
    do {
        $state = Get-Content $receipt.statusFile -Raw | ConvertFrom-Json
        if ($state.status -in @('complete','failed')) { break }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $deadline)
    if ($state.status -ne 'complete') { throw "Independent task failed: $($state.error)" }
    if ((Get-Content (Join-Path $root 'done')) -ne $receipt.processId) { throw 'Another process wrote the completion record.' }
    $scheduler = New-Object -ComObject Schedule.Service; $scheduler.Connect()
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    do {
        $tasks = @($scheduler.GetFolder('\').GetTasks(1) | Where-Object Name -eq $receipt.taskName)
        if (!$tasks.Count) { break }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $deadline)
    if ($tasks.Count) { throw 'Completed task was not removed.' }
    if ((Get-Content $receipt.log -Raw) -notlike '*survived submitter tree termination*') { throw 'Durable installation log is missing.' }
    Write-Output 'PASS: scheduled installer survives submitter tree termination; Unicode/quoted parameters, command isolation, durable results/logs, and task cleanup.'

    . $helper
    $failureScript = Join-Path $root 'failure.ps1'
    "throw 'fixture install failed'" | Set-Content $failureScript
    try { $null = Start-KageInstallTask -Script $failureScript -Parameters @{} -RecordRoot (Join-Path $root 'failures') }
    catch { if ($_.Exception.Message -ne 'fixture install failed') { throw } }
    $deadline = [DateTime]::UtcNow.AddSeconds(15)
    do {
        $failureState = Get-ChildItem (Join-Path $root 'failures') -Filter status.json -Recurse | Get-Content -Raw | ConvertFrom-Json
        if ($failureState.status -in @('complete','failed')) { break }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $deadline)
    if ($failureState.status -ne 'failed' -or $failureState.error -ne 'fixture install failed') { throw 'Failure result was not preserved.' }
    Write-Output 'PASS: independent installation errors are persisted and surfaced to the submitter.'
    Write-Output "Records: $root"
} finally {
    if ($parent) { if (!$parent.HasExited) { $parent.Kill($true); $parent.WaitForExit() }; $parent.Dispose() }
    if ($receipt -and !(Test-Path (Join-Path $root 'done'))) {
        $scheduler = New-Object -ComObject Schedule.Service; $scheduler.Connect()
        try { $task=$scheduler.GetFolder('\').GetTask($receipt.taskName); $task.Stop(0); $scheduler.GetFolder('\').DeleteTask($receipt.taskName,0) } catch { }
    }
}
