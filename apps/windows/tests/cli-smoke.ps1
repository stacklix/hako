param([Parameter(Mandatory = $true)][string]$Executable, [switch]$RestrictBackgroundLaunch)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'smoke-cleanup.ps1')
$sourceExecutablePath = (Resolve-Path -LiteralPath $Executable).Path
$appRoot = Split-Path -Parent $PSScriptRoot
$workRoot = Join-Path $appRoot ('build/cli-smoke-' + [Guid]::NewGuid().ToString('N'))
$profileDirectory = Join-Path $workRoot 'profile with spaces'
New-Item -ItemType Directory -Path $workRoot -Force | Out-Null
# Guardian images live beside the executable. Isolate those too: a previous
# published guardian must not trigger an upgrade against the intentionally
# unreachable fixture server, or change another smoke test's installation.
$installationDirectory = Join-Path $workRoot 'installation'
New-Item -ItemType Directory -Path $installationDirectory -Force | Out-Null
$executablePath = Join-Path $installationDirectory 'Kage.exe'
Copy-Item -LiteralPath $sourceExecutablePath -Destination $executablePath
if ((Get-FileHash -LiteralPath $sourceExecutablePath -Algorithm SHA256).Hash -ne
    (Get-FileHash -LiteralPath $executablePath -Algorithm SHA256).Hash) { throw 'Smoke candidate copy changed.' }
$backgroundId = $null
$controlledHost = $null

if (-not ('HakoSmokeProcessJob' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
public static class HakoSmokeProcessJob {
    private static IntPtr restrictedJob;
    [StructLayout(LayoutKind.Sequential)]
    private struct BasicLimits {
        public long ProcessTime, JobTime;
        public uint Flags;
        public UIntPtr Minimum, Maximum;
        public uint Active;
        public UIntPtr Affinity;
        public uint Priority, Scheduling;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct IoCounters { public ulong Read, Write, Other, ReadBytes, WriteBytes, OtherBytes; }
    [StructLayout(LayoutKind.Sequential)]
    private struct Limits {
        public BasicLimits Basic;
        public IoCounters Io;
        public UIntPtr ProcessMemory, JobMemory, PeakProcessMemory, PeakJobMemory;
    }
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool IsProcessInJob(IntPtr process, IntPtr job, out bool result);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr CreateJobObjectW(IntPtr attributes, string name);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetInformationJobObject(IntPtr job, int kind, ref Limits limits, int size);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool QueryInformationJobObject(IntPtr job, int kind, out Limits limits, int size, out int length);
    public static void RestrictCurrentProcess() {
        // Require a real lifetime restriction: an unrestricted scheduler job
        // may safely be inherited when Windows prohibits breakaway.
        restrictedJob = CreateJobObjectW(IntPtr.Zero, null);
        var limits = new Limits { Basic = new BasicLimits { Flags = 0x2000 } };
        using var process = Process.GetCurrentProcess();
        if (restrictedJob == IntPtr.Zero || !SetInformationJobObject(restrictedJob, 9, ref limits, Marshal.SizeOf<Limits>())
            || !AssignProcessToJobObject(restrictedJob, process.Handle))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
    }
    public static bool CurrentJobHasLimits() {
        if (!Contains(Environment.ProcessId)) return false;
        if (!QueryInformationJobObject(IntPtr.Zero, 9, out var limits, Marshal.SizeOf<Limits>(), out _))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        return limits.Basic.Flags != 0;
    }
    public static bool Contains(int processId) {
        using var process = Process.GetProcessById(processId);
        if (!IsProcessInJob(process.Handle, IntPtr.Zero, out var result))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        return result;
    }
}

'@
}

if ($RestrictBackgroundLaunch) { [HakoSmokeProcessJob]::RestrictCurrentProcess() }

function Invoke-HakoCheck {
    param([string[]]$Arguments, [int[]]$ExpectedExit = @(0), [switch]$Text)
    $operation = ($Arguments | Select-Object -First 2) -join ' '
    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    $start = [System.Diagnostics.ProcessStartInfo]::new($executablePath)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $start.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $start.ArgumentList.Add('--data-dir'); $start.ArgumentList.Add($profileDirectory)
    if (-not $Text) { $start.ArgumentList.Add('--json') }
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $start
    try {
        [void]$process.Start()
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        $errorTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(45000)) { $process.Kill($true); throw 'CLI did not exit within 45 seconds.' }
        $output = $outputTask.WaitAsync([TimeSpan]::FromSeconds(10)).GetAwaiter().GetResult()
        $errorOutput = $errorTask.WaitAsync([TimeSpan]::FromSeconds(10)).GetAwaiter().GetResult()
        if ($process.ExitCode -notin $ExpectedExit) { throw "CLI '$operation' after $($elapsed.ElapsedMilliseconds) ms: unexpected exit $($process.ExitCode), expected $ExpectedExit. Output: $output $errorOutput" }
        if ($output -match 'BEGIN (RSA )?PRIVATE KEY') { throw 'Private key leaked through CLI output.' }
        if ($Text) { return $output }
        $reply = $output | ConvertFrom-Json
        if ($reply.exitCode -ne $process.ExitCode) { throw 'JSON exit code does not match process exit code.' }
        return $reply
    }
    finally { $process.Dispose() }
}

try {
    # Exercise raw stdin/stdout on the published WinExe without an Agent instance.
    foreach ($trim in @($false, $true)) {
        $start = [Diagnostics.ProcessStartInfo]::new($executablePath)
        $start.UseShellExecute = $false; $start.CreateNoWindow = $true
        $start.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
        $start.RedirectStandardInput = $true; $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
        $start.StandardInputEncoding = [Text.UTF8Encoding]::new($false)
        $start.StandardOutputEncoding = [Text.Encoding]::UTF8
        $start.ArgumentList.Add('pbcopy')
        $start.ArgumentList.Add('--data-dir'); $start.ArgumentList.Add($profileDirectory)
        if ($trim) { $start.ArgumentList.Add('--trim') }
        $copy = [Diagnostics.Process]::Start($start)
        try {
            $output = $copy.StandardOutput.ReadToEndAsync()
            $errors = $copy.StandardError.ReadToEndAsync()
            $copy.StandardInput.Write("  clipboard-test 中文`r`n"); $copy.StandardInput.Close()
            if (!$copy.WaitForExit(15000)) { $copy.Kill($true); throw 'pbcopy did not exit after EOF.' }
            $text = if ($trim) { 'clipboard-test 中文' } else { "  clipboard-test 中文`r`n" }
            $expected = [string][char]27 + ']52;c;' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($text)) + [char]7
            if ($copy.ExitCode -ne 0 -or $output.GetAwaiter().GetResult() -cne $expected -or $errors.GetAwaiter().GetResult()) {
                throw 'Published pbcopy emitted invalid framing or unexpected output.'
            }
        } finally { $copy.Dispose() }
    }
    if (Test-Path -LiteralPath $profileDirectory) { throw 'pbcopy created Agent settings or started a local instance.' }
    foreach ($helpArgs in @(@('help'), @('--help'), @('-h'), @('help','key'), @('config','set','--help'))) {
        $helpText = Invoke-HakoCheck -Arguments $helpArgs -Text
        if ($helpText -notmatch 'Kage Windows Agent') { throw 'Help did not reach stdout.' }
    }
    $helpJson = Invoke-HakoCheck -Arguments @('help')
    if ($helpJson.data.commands.Count -lt 10) { throw 'Structured help is incomplete.' }
    $invalid = Invoke-HakoCheck -Arguments @('unknown-command') -ExpectedExit 2
    if ($invalid.error.code -ne 'invalid_arguments') { throw 'Invalid command error is not structured.' }
    $initial = Invoke-HakoCheck -Arguments @('status')
    if ($initial.data.running) { throw 'Status started a background instance.' }
    $key = Invoke-HakoCheck -Arguments @('key','generate')
    if (-not $key.data.keyId) { throw 'Generated key has no fingerprint.' }
    $null = Invoke-HakoCheck -Arguments @('key','generate') -ExpectedExit 1
    $publicPath = Join-Path $workRoot 'public key.pem'
    $null = Invoke-HakoCheck -Arguments @('key','export-public','--output',$publicPath)
    if (-not (Test-Path -LiteralPath $publicPath)) { throw 'Public key export file missing.' }
    $null = Invoke-HakoCheck -Arguments @('key','export-public','--output',$publicPath) -ExpectedExit 1
    $export = Invoke-HakoCheck -Arguments @('key','export-public')
    if ($export.data.publicKeyPem -notmatch 'BEGIN PUBLIC KEY') { throw 'Public PEM missing from JSON.' }
    $null = Invoke-HakoCheck -Arguments @('config','set','--url','http://127.0.0.1:1','--account','owner')
    $configuration = Invoke-HakoCheck -Arguments @('config','show')
    $serverCheck = Invoke-HakoCheck -Arguments @('--check-server-version') -ExpectedExit 4
    if ($serverCheck.error.code -ne 'server_version_unavailable') { throw 'An unreachable server did not block candidate installation preflight.' }
    if ($configuration.data.keyId -ne $key.data.keyId -or $configuration.data.account -ne 'owner') { throw 'Shared configuration was not persisted.' }
    $null = Invoke-HakoCheck -Arguments @('config','set','--url','http://example.com') -ExpectedExit 1
    $metrics = Invoke-HakoCheck -Arguments @('metrics')
    if ($metrics.data.memoryTotalBytes -le 0 -or $metrics.data.cpuUsagePercent -lt 0 -or $metrics.data.cpuUsagePercent -gt 100) { throw 'Live metrics invalid.' }
    $connected = Invoke-HakoCheck -Arguments @('connect') -ExpectedExit @(0, 3)
    $independentLaunch = $connected.ok
    if (-not $independentLaunch) {
        if ($connected.error.code -ne 'background_launch_denied') { throw "Unexpected connect failure: $($connected.error.code)" }
        if ((Invoke-HakoCheck -Arguments @('status')).data.running) { throw 'A denied independent launch left a background Agent running.' }
        Write-Output 'PASS: restricted Windows job rejects independent startup with a structured error and no child Agent.'
        # This supervised test host exercises IPC when the runner forbids
        # persistent children. Production CLI never falls back to this path.
        $hostStart = [Diagnostics.ProcessStartInfo]::new($executablePath)
        $hostStart.UseShellExecute = $false; $hostStart.CreateNoWindow = $true
        $hostStart.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
        foreach ($argument in @('--background', '--data-dir', $profileDirectory)) { $hostStart.ArgumentList.Add($argument) }
        $controlledHost = [Diagnostics.Process]::Start($hostStart)
        $backgroundId = $controlledHost.Id
        $deadline = [DateTime]::UtcNow.AddSeconds(15)
        do {
            Start-Sleep -Milliseconds 150
            $hostStatus = Invoke-HakoCheck -Arguments @('status')
        } until ($hostStatus.data.running -or [DateTime]::UtcNow -ge $deadline)
        if (-not $hostStatus.data.running -or $hostStatus.data.processId -ne $backgroundId) { throw 'Supervised test Agent did not become ready.' }
        $connected = Invoke-HakoCheck -Arguments @('connect')
    } elseif ($RestrictBackgroundLaunch) { throw 'Restricted job unexpectedly permitted independent startup.' }
    if (-not $connected.data.running -or $connected.data.processId -le 0) { throw 'Connect did not start an independent background process.' }
    $backgroundId = $connected.data.processId
    if ($independentLaunch -and [HakoSmokeProcessJob]::CurrentJobHasLimits() -and [HakoSmokeProcessJob]::Contains($backgroundId)) { throw 'Background Agent inherited a limited job and can be killed when its launching command exits.' }
    $status = Invoke-HakoCheck -Arguments @('status')
    if ($status.data.processId -ne $backgroundId) { throw 'Status did not reuse the running background process.' }
    $null = Invoke-HakoCheck -Arguments @('config','set','--account','updatedowner')
    $status = Invoke-HakoCheck -Arguments @('status')
    if ($status.data.processId -ne $backgroundId -or $status.data.configuration.account -ne 'updatedowner') { throw 'IPC configuration is not shared with running instance.' }
    $disconnected = Invoke-HakoCheck -Arguments @('disconnect')
    if ($disconnected.data.connectionState -ne 'disconnected') { throw 'Disconnect did not stop retrying.' }
    $null = Invoke-HakoCheck -Arguments @('exit')
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while ((Get-Process -Id $backgroundId -ErrorAction SilentlyContinue) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
    $stopped = Invoke-HakoCheck -Arguments @('status')
    if ($stopped.data.running -or $stopped.data.configuration.keyId -ne $key.data.keyId) { throw 'Exit did not stop the process or preserve the key.' }
    $backgroundId = $null
    $guiStart = [System.Diagnostics.ProcessStartInfo]::new($executablePath)
    $guiStart.UseShellExecute = $false; $guiStart.CreateNoWindow = $true
    $guiStart.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
    $guiStart.ArgumentList.Add('--data-dir'); $guiStart.ArgumentList.Add($profileDirectory)
    $guiProcess = [System.Diagnostics.Process]::Start($guiStart)
    $backgroundId = $guiProcess.Id
    $deadline = [DateTime]::UtcNow.AddSeconds(15)
    do {
        Start-Sleep -Milliseconds 150
        $guiStatus = Invoke-HakoCheck -Arguments @('status')
    } until ($guiStatus.data.running -or [DateTime]::UtcNow -ge $deadline)
    if (-not $guiStatus.data.running -or $guiStatus.data.processId -ne $backgroundId) { throw 'CLI could not control the GUI runtime.' }
    $null = Invoke-HakoCheck -Arguments @('config','set','--account','guiowner')
    $guiStatus = Invoke-HakoCheck -Arguments @('status')
    if ($guiStatus.data.configuration.account -ne 'guiowner' -or $guiStatus.data.processId -ne $backgroundId) { throw 'GUI and CLI do not share one runtime/configuration.' }
    $null = Invoke-HakoCheck -Arguments @('exit')
    if (-not $guiProcess.WaitForExit(10000)) { throw 'GUI runtime did not exit through CLI.' }
    $guiProcess.Dispose(); $backgroundId = $null
    $lifecyclePath = Join-Path $profileDirectory 'logs/agent-lifecycle.jsonl'
    $lifecycle = @(Get-Content -LiteralPath $lifecyclePath | ForEach-Object { $_ | ConvertFrom-Json })
    $starts = @($lifecycle | Where-Object event -eq 'started')
    $stops = @($lifecycle | Where-Object event -eq 'exited')
    if ($starts.Count -ne 2 -or $stops.Count -ne 2 -or
        @($stops | Where-Object { !$_.details.clean -or $_.details.reason -ne 'cli_exit' }).Count) {
        throw 'GUI/CLI Agent lifecycle did not record clean exits or CLI status created extra sessions.'
    }
    $guiStart.ArgumentList.Add('--background')
    for ($iteration = 0; $iteration -lt 2; $iteration++) {
        $fixture = [Diagnostics.Process]::Start($guiStart)
        $backgroundId = $fixture.Id
        $deadline = [DateTime]::UtcNow.AddSeconds(15)
        do {
            Start-Sleep -Milliseconds 150
            $fixtureStatus = Invoke-HakoCheck -Arguments @('status')
        } until ($fixtureStatus.data.running -or [DateTime]::UtcNow -ge $deadline)
        if (!$fixtureStatus.data.running -or $fixtureStatus.data.processId -ne $backgroundId) { throw 'Lifecycle fixture did not start its own isolated Agent.' }
        if ($iteration -eq 0) {
            $owned = Get-CimInstance Win32_Process -Filter "ProcessId=$backgroundId"
            if (!$owned -or !$owned.CommandLine.Contains($profileDirectory)) { throw 'Forced-exit fixture does not own the isolated test profile.' }
            $forcedId = $backgroundId
            $fixture.Kill()
            if (!$fixture.WaitForExit(10000)) { throw 'Forced-exit fixture did not stop.' }
            $backgroundId = $null
        }
        $fixture.Dispose()
    }
    $lifecycle = @(Get-Content -LiteralPath $lifecyclePath | ForEach-Object { $_ | ConvertFrom-Json })
    $unclean = @($lifecycle | Where-Object { $_.event -eq 'previous_unclean_exit' -and $_.details.previous.processId -eq $forcedId })
    if ($unclean.Count -ne 1) { throw 'Restart did not record the forcibly terminated Agent session.' }
    $null = Invoke-HakoCheck -Arguments @('exit')
    Write-Output 'PASS: lifecycle logs cover GUI/CLI exits and recovery after a forcibly terminated Agent.'
    Write-Output 'PASS: EXE help/aliases/JSON, exit codes, encrypted keys, safe export, metrics, background control and shared GUI/CLI runtime.'
}
finally {
    try {
        Stop-KageSmokeFixture -WorkRoot $workRoot -ExitAgent { Invoke-HakoCheck -Arguments @('exit') }
    } finally {
        if ($null -ne $controlledHost) { $controlledHost.Dispose() }
    }
}
