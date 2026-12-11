using System;
using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;
using Kage.Platform;

internal static class AgentInstallationChecks
{
    private static void Check(bool value, string message) { if (!value) throw new Exception(message); }
    internal static async Task RunAsync(string executable)
    {
        executable = Path.GetFullPath(executable);
        await using var server = new GuardianChecks.Server();
        await using (var fixture = new GuardianChecks.Fixture(executable, server.Origin))
        {
            AgentGuardianControl.Write(AgentGuardianControl.FileFor(fixture.Profile, "config.json"), fixture.Options);
            var id = Guid.NewGuid().ToString("N"); var candidate = fixture.Candidate();
            await using (var broker = new GuardianBroker(fixture.Profile))
            {
                var response = await LocalRpc.CallAsync(LocalRpc.GuardianPipe(fixture.Profile),
                    LocalRpc.Request("installation", "submit", new { id, path = candidate.Path, sha256 = candidate.Sha256 }), default);
                var receipt = response.Deserialize<AgentInstallation>(AgentConnection.Json)!;
                Check(receipt.State == "queued" && AgentGuardian.Hash(receipt.Candidate.Path) == candidate.Sha256, "Guardian acknowledged before staging a verified candidate.");
                File.Delete(candidate.Path);
                var repeat = await LocalRpc.CallAsync(LocalRpc.GuardianPipe(fixture.Profile),
                    LocalRpc.Request("installation", "submit", new { id, path = candidate.Path, sha256 = candidate.Sha256 }), default);
                Check(repeat.GetProperty("id").GetString() == id, "Receipt retry required the original source or created another task.");
                var read = await LocalRpc.CallAsync(LocalRpc.GuardianPipe(fixture.Profile), LocalRpc.Request("installation", "read", new { id }), default);
                Check(read.GetProperty("candidate").GetProperty("sha256").GetString() == candidate.Sha256, "Installation status lost candidate identity.");
                try { await AgentInstallQueue.SubmitAsync(fixture.Options, id, executable, new string('0', 64), default); throw new Exception("Conflicting request ID was accepted."); }
                catch (InvalidDataException) { }
            }
            // Keep the real fixture main from bootstrapping its own guardian.
            File.WriteAllText(AgentGuardianControl.FileFor(fixture.Profile, "config.json"), "invalid guardian configuration");
            using var old = await fixture.StartAsync();
            var originalHash = AgentGuardian.Hash(fixture.Target);
            var configurationHash = AgentGuardian.Hash(Path.Combine(fixture.Profile, "agent.dat"));
            var blockedRelease = new TaskCompletionSource<AgentUpdateCandidate?>();
            var guardian = new AgentGuardian(fixture.Options, new GuardianChecks.Source { Waiting = blockedRelease.Task }, GuardianChecks.Fixture.Launch, fixture.PreviousVersion);
            server.MinimumAgentVersion = "99.0.0";
            await guardian.TickAsync(default);
            Check(!old.HasExited && AgentGuardian.Hash(fixture.Target) == originalHash && AgentInstallQueue.Read(fixture.Profile, id)!.State == "waiting_server",
                "Incompatible candidate stopped or replaced the main process.");
            server.MinimumAgentVersion = "1.6.0";
            await Task.Delay(5100); await guardian.TickAsync(default);
            var complete = AgentInstallQueue.Read(fixture.Profile, id)!;
            Check(complete.State == "complete" && complete.ProcessId == fixture.Session!.ProcessId && old.HasExited,
                "Durable local queue did not complete after server recovery.");
            Check(AgentGuardian.Hash(fixture.Target) == candidate.Sha256 && AgentGuardian.Hash(Path.Combine(fixture.Profile, "agent.dat")) == configurationHash,
                "Installation changed identity/configuration or installed an unverified file.");
            blockedRelease.TrySetResult(null);
            Console.WriteLine("PASS: guardian IPC staging/receipt/query, deleted-source idempotency, conflicting IDs, compatibility wait and real main replacement/readiness.");
        }
        await using (var fixture = new GuardianChecks.Fixture(executable, server.Origin))
        {
            using var old = await fixture.StartAsync();
            var previousHash = AgentGuardian.Hash(fixture.Target);
            var candidate = fixture.Candidate(); var id = Guid.NewGuid().ToString("N");
            await AgentInstallQueue.SubmitAsync(fixture.Options, id, candidate.Path, candidate.Sha256, default);
            var calls = 0;
            var guardian = new AgentGuardian(fixture.Options, new GuardianChecks.Source(), (path, args) =>
            {
                if (++calls == 1) throw new IOException("fixture startup failure");
                return GuardianChecks.Fixture.Launch(path, args);
            }, fixture.PreviousVersion);
            await guardian.TickAsync(default);
            var failed = AgentInstallQueue.Read(fixture.Profile, id)!;
            Check(failed.State == "rolled_back" && AgentGuardian.Hash(fixture.Target) == previousHash && failed.Backup is not null
                && fixture.Session!.ProcessId != old.Id, "Failed startup did not restore and restart the previous Agent.");
            await AgentInstallQueue.RetryAsync(fixture.Profile, id, default);
            await Task.Delay(5100); await guardian.TickAsync(default);
            Check(AgentInstallQueue.Read(fixture.Profile, id)!.State == "complete", "Explicit retry did not reuse the verified staged candidate.");
            Console.WriteLine("PASS: startup fault rollback, previous-process recovery and explicit durable-task retry.");
        }
        await CheckIndependentSessionAsync(executable, server);
    }
    private static async Task CheckIndependentSessionAsync(string executable, GuardianChecks.Server server)
    {
        var root = Path.Combine(Path.GetTempPath(), "kage-native-install-" + Guid.NewGuid().ToString("N"));
        var profile = Path.Combine(root, "profile"); var directory = Path.Combine(root, "install 中文");
        var target = Path.Combine(directory, "Kage.exe");
        Directory.CreateDirectory(directory);
        using var rsa = RSA.Create(2048);
        new AgentSettingsStore(profile).Save(new AgentSettings(server.Origin, "installation-fixture", rsa.ExportPkcs8PrivateKeyPem()));
        var configurationHash = AgentGuardian.Hash(Path.Combine(profile, "agent.dat"));
        var options = new AgentGuardianOptions(target, profile, "stacklix/hako", PollSeconds: 1, UpdatePollSeconds: 86400);
        AgentGuardianControl.Write(AgentGuardianControl.FileFor(profile, "config.json"), options);
        FileStream? update = new(Path.Combine(directory, "update.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        Process? submitter = null;
        AgentInstallSession? session = null;
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(80));
        var token = deadline.Token;
        try
        {
            var start = new ProcessStartInfo(executable) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
            foreach (var arg in new[] { "install", "--directory", directory, "--data-dir", profile, "--json" }) start.ArgumentList.Add(arg);
            submitter = Process.Start(start)!;
            while (!Directory.Exists(AgentInstallClient.Sessions(profile)) || Directory.GetFiles(AgentInstallClient.Sessions(profile), "*.request.json").Length == 0)
            { token.ThrowIfCancellationRequested(); if (submitter.HasExited) throw new Exception("Installation submitter exited: " + await submitter.StandardError.ReadToEndAsync(token)); await Task.Delay(100, token); }
            var request = Directory.GetFiles(AgentInstallClient.Sessions(profile), "*.request.json")[0];
            session = AgentGuardianControl.Read<AgentInstallSession>(request)!;
            AgentInstallation? accepted;
            while ((accepted = AgentInstallQueue.Read(profile, session.Id)) is null) await Task.Delay(100, token);
            var state = AgentGuardianControl.Read<AgentInstallSessionState>(AgentInstallClient.StatePath(session))!;
            using var candidate = Process.GetProcessById(state.CandidateProcessId!.Value);
            Check(!candidate.HasExited && !state.Finished && !File.Exists(target), "Candidate exited or claimed completion while update lock was held.");
            submitter.Kill(entireProcessTree: true); await submitter.WaitForExitAsync(token);
            Check(!candidate.HasExited, "Independent candidate was killed with the submitting workshop tree.");
            update.Dispose(); update = null;
            var result = await AgentInstallClient.WaitAsync(session, token);
            Check(result.State == "complete" && result.InstalledProcessId > 0, "Native first installation failed: " + result.Error);
            Check(AgentGuardian.Hash(target) == AgentGuardian.Hash(executable) && AgentGuardian.Hash(Path.Combine(profile, "agent.dat")) == configurationHash,
                "Native installation changed configuration or candidate bytes.");
            var guardian = AgentGuardianControl.ExecutableFor(options);
            Check(AgentGuardianControl.Running(profile, guardian) is not null, "First installation did not establish a guardian.");
            var status = await AgentPipeClient.TrySendAsync(new AgentProfile(profile), new("status", new()));
            Check(status?.ExitCode == 0 && status.Data?.GetProperty("processId").GetInt32() == result.InstalledProcessId, "Formal process status was not verified.");
            Console.WriteLine("PASS: no-guardian native installation, quoted Unicode directory, waiting candidate, submitter-tree termination survival, formal PID/hash/configuration verification.");
        }
        finally
        {
            update?.Dispose();
            if (submitter is not null) { if (!submitter.HasExited) submitter.Kill(true); submitter.Dispose(); }
            try { _ = await AgentPipeClient.TrySendAsync(new AgentProfile(profile), new("exit", new())); } catch { }
            var guardian = AgentGuardianControl.Read<AgentGuardian.Session>(Path.Combine(profile, "logs", "agent-session.json"));
            if (guardian is not null) { try { using var main = Process.GetProcessById(guardian.ProcessId); await main.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(15)); } catch (ArgumentException) { } }
            File.WriteAllText(AgentGuardianControl.FileFor(profile, "stop"), "test cleanup");
            var identity = AgentGuardianControl.Running(profile, AgentGuardianControl.ExecutableFor(options));
            if (identity is int pid) { using var process = Process.GetProcessById(pid); await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(15)); }
            if (session is not null)
            {
                var state = AgentGuardianControl.Read<AgentInstallSessionState>(AgentInstallClient.StatePath(session));
                if (state?.CandidateProcessId is int candidatePid)
                {
                    try { using var process = Process.GetProcessById(candidatePid); if (!process.HasExited) { if (!state.Finished) process.Kill(); await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(10)); } } catch (ArgumentException) { }
                }
                try { ScheduledAgentProcess.Remove(session.TaskName); } catch { }
            }
            // Keep isolated records for inspection; no fixture credentials are published.
            Console.WriteLine("Installation fixture records: " + root);
        }
    }

    internal static async Task UiFixtureAsync(string executable, string root)
    {
        root = Path.GetFullPath(root); Directory.CreateDirectory(root);
        var profile = Path.Combine(root, "profile"); var directory = Path.Combine(root, "installation");
        await using var server = new GuardianChecks.Server { MinimumAgentVersion = "99.0.0" };
        using var key = RSA.Create(2048);
        new AgentSettingsStore(profile).Save(new AgentSettings(server.Origin, "installation-ui", key.ExportPkcs8PrivateKeyPem()));
        var session = AgentInstallClient.Begin(executable, profile, true, directory);
        using var deadline = new CancellationTokenSource(TimeSpan.FromMinutes(4));
        try
        {
            AgentInstallSessionState? state;
            do { await Task.Delay(100, deadline.Token); state = AgentGuardianControl.Read<AgentInstallSessionState>(AgentInstallClient.StatePath(session)); }
            while (state?.State != "waiting_server");
            AgentGuardianControl.Write(Path.Combine(root, "ready.json"), state);
            Console.WriteLine("UI fixture waiting: " + root);
            while (!File.Exists(Path.Combine(root, "release"))) await Task.Delay(200, deadline.Token);
            server.MinimumAgentVersion = "1.6.0";
            state = await AgentInstallClient.WaitAsync(session, deadline.Token);
            Check(state.State == "complete", "UI candidate did not finish installation: " + state.Error);
            Console.WriteLine("PASS: waiting UI remained active until guardian completion and installed-program readiness.");
        }
        finally
        {
            try { _ = await AgentPipeClient.TrySendAsync(new AgentProfile(profile), new("exit", new())); } catch { }
            var options = session.Options;
            Directory.CreateDirectory(AgentGuardianControl.DirectoryFor(profile));
            File.WriteAllText(AgentGuardianControl.FileFor(profile, "stop"), "UI fixture cleanup");
            if (AgentGuardianControl.Running(profile, AgentGuardianControl.ExecutableFor(options)) is int id)
            { using var guardian = Process.GetProcessById(id); await guardian.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(15)); }
            var state = AgentGuardianControl.Read<AgentInstallSessionState>(AgentInstallClient.StatePath(session));
            if (state?.CandidateProcessId is int pid)
            { try { using var candidate = Process.GetProcessById(pid); if (!candidate.HasExited) { candidate.Kill(); await candidate.WaitForExitAsync(); } } catch (ArgumentException) { } }
            try { ScheduledAgentProcess.Remove(session.TaskName); } catch { }
        }
    }
}
