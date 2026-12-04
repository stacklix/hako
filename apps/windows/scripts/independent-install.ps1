#requires -Version 7.0

function Write-KageInstallState([string]$Path, $Value) {
    $temporary = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($temporary, ($Value | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
        $deadline = [DateTime]::UtcNow.AddSeconds(2)
        while ($true) {
            try { [IO.File]::Move($temporary, $Path, $true); break }
            catch {
                if (($_.Exception.InnerException -isnot [IO.IOException] -and
                     $_.Exception.InnerException -isnot [UnauthorizedAccessException]) -or
                    [DateTime]::UtcNow -ge $deadline) { throw }
                Start-Sleep -Milliseconds 50
            }
        }
    } finally { if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary } }
}

function Read-KageInstallState([string]$Path) {
    # Polling must allow the worker to atomically replace the status file.
    $stream = [IO.File]::Open($Path, 'Open', 'Read', ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    $reader = [IO.StreamReader]::new($stream)
    try { $json = $reader.ReadToEnd() }
    finally { $reader.Dispose() }
    return $json | ConvertFrom-Json
}

function Invoke-KageInstallTask([string]$RequestPath) {
    $ErrorActionPreference = 'Stop'
    $request = Get-Content -LiteralPath $RequestPath -Raw | ConvertFrom-Json -AsHashtable
    $directory = Split-Path -Parent $RequestPath
    $statePath = Join-Path $directory 'status.json'
    $transcribing = $false
    $exitCode = 1
    try {
        # These variables describe a guardian command, not this independent task.
        Remove-Item Env:KAGE_COMMAND_TASK_DIRECTORY,Env:KAGE_COMMAND_EXECUTABLE -ErrorAction SilentlyContinue
        Start-Transcript -LiteralPath (Join-Path $directory 'install.log') | Out-Null
        $transcribing = $true
        Write-KageInstallState $statePath @{status='running';processId=$PID;taskName=$request.taskName;startedAt=[DateTimeOffset]::UtcNow.ToString('o')}
        Set-Location -LiteralPath $request.workingDirectory
        $parameters = $request.parameters
        # Render pipeline output inside the transcript even without an attached
        # console; otherwise native build/test output can remain buffered.
        & $request.script @parameters | Out-Default
        if (!$?) { throw 'The independent installer failed.' }
        Write-KageInstallState $statePath @{status='complete';processId=$PID;taskName=$request.taskName;finishedAt=[DateTimeOffset]::UtcNow.ToString('o')}
        $exitCode = 0
    } catch {
        Write-KageInstallState $statePath @{status='failed';processId=$PID;taskName=$request.taskName;error=$_.Exception.Message;finishedAt=[DateTimeOffset]::UtcNow.ToString('o')}
        Write-Output $_
    } finally {
        if ($transcribing) { Stop-Transcript | Out-Null }
        # Keep records on disk, but do not accumulate one-shot scheduled tasks.
        try {
            $scheduler = New-Object -ComObject Schedule.Service
            $scheduler.Connect()
            $scheduler.GetFolder('\').DeleteTask($request.taskName, 0)
        } catch { Write-Warning ('Could not remove completed installer task: ' + $_.Exception.GetType().Name) }
    }
    exit $exitCode
}

function Start-KageInstallTask {
    param(
        [Parameter(Mandatory)][string]$Script,
        [Parameter(Mandatory)][hashtable]$Parameters,
        [Parameter(Mandatory)][string]$RecordRoot
    )
    $ErrorActionPreference = 'Stop'
    $id = (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '-' + [guid]::NewGuid().ToString('N')
    $directory = [IO.Path]::GetFullPath((Join-Path $RecordRoot $id))
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    $taskName = 'KageInstall-' + $id
    $statePath = Join-Path $directory 'status.json'
    $requestPath = Join-Path $directory 'request.json'
    # Snapshot the runner so subsequent source edits cannot change task dispatch.
    $runner = Join-Path $directory 'runner.ps1'
    Copy-Item -LiteralPath $PSCommandPath -Destination $runner
    Write-KageInstallState $requestPath @{
        taskName=$taskName;script=[IO.Path]::GetFullPath($Script);parameters=$Parameters
        workingDirectory=(Split-Path -Parent ([IO.Path]::GetFullPath($Script)))
    }
    Write-KageInstallState $statePath @{status='submitted';taskName=$taskName;submittedAt=[DateTimeOffset]::UtcNow.ToString('o')}
    $registered = $false
    $started = $false
    try {
        $scheduler = New-Object -ComObject Schedule.Service
        $scheduler.Connect()
        $folder = $scheduler.GetFolder('\')
        $definition = $scheduler.NewTask(0)
        $definition.RegistrationInfo.Description = 'Independent Kage installation; records: ' + $directory
        $definition.Principal.UserId = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $definition.Principal.LogonType = 3 # Current interactive user, no stored password.
        $definition.Principal.RunLevel = 0
        $definition.Settings.AllowDemandStart = $true
        $definition.Settings.DisallowStartIfOnBatteries = $false
        $definition.Settings.StopIfGoingOnBatteries = $false
        $definition.Settings.ExecutionTimeLimit = 'PT0S'
        $definition.Settings.MultipleInstances = 2 # IgnoreNew
        $definition.Settings.Hidden = $true
        $action = $definition.Actions.Create(0)
        $action.Path = Join-Path $PSHOME 'pwsh.exe'
        $literalRunner = "'" + $runner.Replace("'", "''") + "'"
        $literalRequest = "'" + $requestPath.Replace("'", "''") + "'"
        $command = ". $literalRunner; Invoke-KageInstallTask -RequestPath $literalRequest"
        $action.Arguments = '-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -EncodedCommand ' +
            [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $action.WorkingDirectory = $directory
        $task = $folder.RegisterTaskDefinition($taskName, $definition, 2, $definition.Principal.UserId, $null, 3)
        $registered = $true
        $null = $task.Run($null)
        $started = $true
        # A scheduler receipt alone is not proof that PowerShell could start.
        $deadline = [DateTime]::UtcNow.AddSeconds(20)
        do {
            $state = Read-KageInstallState $statePath
            if ($state.status -ne 'submitted') { break }
            if ([DateTime]::UtcNow -ge $deadline) {
                throw "Installer startup is unconfirmed. Inspect $statePath and task $taskName before retrying."
            }
            Start-Sleep -Milliseconds 100
        } while ($true)
        if ($state.status -eq 'failed') { throw $state.error }
        [pscustomobject]@{status=$state.status;taskName=$taskName;processId=$state.processId;record=$directory;log=(Join-Path $directory 'install.log');statusFile=$statePath}
    } catch {
        # Once Run succeeds, do not stop an installation with an uncertain result.
        if (!$started) {
            if ($registered) { $folder.DeleteTask($taskName, 0) }
            Write-KageInstallState $statePath @{status='failed';taskName=$taskName;error=$_.Exception.Message;finishedAt=[DateTimeOffset]::UtcNow.ToString('o')}
        }
        throw
    }
}
