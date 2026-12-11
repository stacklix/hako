using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;
using Kage.Platform;

internal static class WorkshopTakeoverChecks
{
    private static void Check(bool value, string message) { if (!value) throw new Exception(message); }
    internal static async Task FixtureAsync(string home, string ids)
    {
        var handles = new List<FileStream>();
        try
        {
            Directory.CreateDirectory(Path.Combine(home, "thread-writer-locks"));
            foreach (var id in ids.Split(','))
            {
                var file = new FileStream(Path.Combine(home, "thread-writer-locks", id + ".lock"), FileMode.OpenOrCreate,
                    FileAccess.ReadWrite, FileShare.ReadWrite | FileShare.Delete);
                file.Lock(0, 1); handles.Add(file);
            }
            Console.WriteLine("ready"); Console.Out.Flush();
            await Console.In.ReadLineAsync();
        }
        finally { foreach (var file in handles) file.Dispose(); }
    }

    internal static async Task RunAsync()
    {
        await PolicyAsync();
        var home = Path.Combine(Path.GetTempPath(), "hako-takeover-" + Guid.NewGuid().ToString("N"));
        var one = Guid.NewGuid().ToString(); var two = Guid.NewGuid().ToString(); var other = Guid.NewGuid().ToString();
        var executable = Path.Combine(AppContext.BaseDirectory, "Kage.Checks.exe");
        Process Start(params string[] ids)
        {
            var start = new ProcessStartInfo(executable) { UseShellExecute = false, CreateNoWindow = true,
                RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true };
            foreach (var arg in new[] { "--workshop-takeover-lock-fixture", home, string.Join(',', ids) }) start.ArgumentList.Add(arg);
            return Process.Start(start)!;
        }
        using var first = Start(one, two); using var unrelated = Start(other);
        try
        {
            Check(await first.StandardOutput.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(5)) == "ready", "First lock fixture failed");
            Check(await unrelated.StandardOutput.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(5)) == "ready", "Other lock fixture failed");
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(30));
            var system = new CodexTakeoverSystem(path => string.Equals(path, executable, StringComparison.OrdinalIgnoreCase));
            var impact = system.Inspect(home, one, timeout.Token);
            Check(impact.Process.Id == first.Id && impact.Threads.SequenceEqual(new[] { one, two }.Order()), "Native process/session impact mapping failed");
            Check(!first.HasExited && !unrelated.HasExited, "Preview terminated a process");
            try { using var wrong = system.Open(impact.Process with { CreatedAt = impact.Process.CreatedAt + 1 }); throw new Exception("PID identity mismatch accepted"); }
            catch (InvalidOperationException) { }
            try { new CodexTakeoverSystem(_ => false).Inspect(home, one, timeout.Token); throw new Exception("Disallowed image accepted"); }
            catch (InvalidOperationException) { }
            using (var reader = new FileStream(Path.Combine(home, "thread-writer-locks", one + ".lock"), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                try { system.Inspect(home, one, timeout.Token); throw new Exception("Ambiguous file users accepted"); }
                catch (InvalidOperationException) { }
            }
            using (var process = system.Open(impact.Process)) process.Terminate();
            await first.WaitForExitAsync(timeout.Token);
            Check(!unrelated.HasExited && CodexWriterLock.Read(home, one) == CodexWriterState.Free && CodexWriterLock.Read(home, two) == CodexWriterState.Free &&
                CodexWriterLock.Read(home, other) == CodexWriterState.Held, "Takeover escaped its process boundary or locks were not released");
            Check(File.Exists(Path.Combine(home, "thread-writer-locks", one + ".lock")), "Takeover deleted a lock file");
            Console.WriteLine("PASS: native lock owner/impact mapping, read-only preview, ambiguous owners, PID identity, image boundary and isolated termination");
        }
        finally
        {
            if (!first.HasExited) { first.StandardInput.WriteLine(); await first.WaitForExitAsync(); }
            if (!unrelated.HasExited) { unrelated.StandardInput.WriteLine(); await unrelated.WaitForExitAsync(); }
            if (Directory.Exists(home)) Directory.Delete(home, true);
        }
    }

    private sealed class FakeSystem(string one, string two) : ICodexTakeoverSystem
    {
        internal CodexLockImpact Impact = new(new(12345, 123456, "codex.exe", "C:/fixture/codex.exe"), [one, two]);
        internal int Terminations;
        internal bool UnknownAfterTermination;
        public CodexLockImpact Inspect(string home, string thread, CancellationToken token) { token.ThrowIfCancellationRequested(); return Impact; }
        public ICodexTakeoverProcess Open(CodexLockProcess process)
        {
            if (process != Impact.Process) throw new InvalidOperationException("Process identity changed");
            return new Pinned(this);
        }
        private sealed class Pinned(FakeSystem system) : ICodexTakeoverProcess
        {
            public bool TerminationRequested { get; private set; }
            public void Terminate()
            {
                Interlocked.Increment(ref system.Terminations); TerminationRequested = true;
                if (system.UnknownAfterTermination) throw new InvalidOperationException("Unconfirmed wait");
            }
            public void Dispose() { }
        }
    }

    private static async Task PolicyAsync()
    {
        var one = Guid.NewGuid().ToString(); var two = Guid.NewGuid().ToString(); var third = Guid.NewGuid().ToString();
        long now = 1000;
        var system = new FakeSystem(one, two);
        var invalidations = 0;
        var service = new WorkshopTakeovers("fixture", system,
            (id, _) => Task.FromResult(new WorkshopTakeoverSession(id, id == one ? "Hako" : "Lingrove", id == one ? "hako" : "lingrove")),
            _ => new(system.Terminations == 0 ? "occupied" : "available", now), () => invalidations++, default, () => now);
        async Task Reject(Func<Task> action, string code)
        {
            try { await action(); throw new Exception("Expected takeover rejection: " + code); }
            catch (WorkshopException error) when (error.Code == code) { }
        }
        var preview = await service.PreviewAsync(one, "app", default);
        Check(system.Terminations == 0 && preview.Sessions.Length == 2 && preview.Sessions[1].Project == "lingrove", "Preview mutated or omitted another project");
        await Reject(() => service.ConfirmAsync(two, "app", preview.Id, default), "codex_takeover_expired");
        await Reject(() => service.ConfirmAsync(one, "other-app", preview.Id, default), "codex_takeover_expired");
        now = preview.ExpiresAt;
        await Reject(() => service.ConfirmAsync(one, "app", preview.Id, default), "codex_takeover_expired");
        now++;
        var changed = await service.PreviewAsync(one, "app", default);
        system.Impact = system.Impact with { Threads = [one, two, third] };
        await Reject(() => service.ConfirmAsync(one, "app", changed.Id, default), "codex_takeover_changed");
        Check(system.Terminations == 0, "Changed impact terminated a process");
        var changedProcess = await service.PreviewAsync(one, "app", default);
        system.Impact = system.Impact with { Process = system.Impact.Process with { CreatedAt = 987654 } };
        await Reject(() => service.ConfirmAsync(one, "app", changedProcess.Id, default), "codex_takeover_unavailable");
        Check(system.Terminations == 0, "Changed process identity terminated a process");
        var ready = await service.PreviewAsync(one, "app", default);
        var calls = await Task.WhenAll(Enumerable.Range(0, 5).Select(_ => service.ConfirmAsync(one, "app", ready.Id, default)));
        Check(system.Terminations == 1 && invalidations == 1 && calls.All(result => result.Access.State == "available"), "Concurrent confirmation replayed termination");
        now = ready.ExpiresAt + 1;
        Check((await service.ConfirmAsync(one, "app", ready.Id, default)).Terminated && system.Terminations == 1, "Completed result was not recoverable");
        await service.DrainAsync();

        var unknown = new FakeSystem(one, two) { UnknownAfterTermination = true };
        var uncertain = new WorkshopTakeovers("fixture", unknown, (id, _) => Task.FromResult(new WorkshopTakeoverSession(id, id, "app")),
            _ => new("occupied", now), () => { }, default, () => now);
        var uncertainPreview = await uncertain.PreviewAsync(one, "app", default);
        var outcome = await uncertain.ConfirmAsync(one, "app", uncertainPreview.Id, default);
        Check(outcome.Terminated && outcome.Access.State == "unknown", "Unconfirmed native outcome was reported as released");
        await uncertain.ConfirmAsync(one, "app", uncertainPreview.Id, default);
        Check(unknown.Terminations == 1, "Unconfirmed outcome was replayed");

        var cancelled = new FakeSystem(one, two);
        var asynchronous = new WorkshopTakeovers("fixture", cancelled, (id, _) => Task.FromResult(new WorkshopTakeoverSession(id, id, "app")),
            _ => new(cancelled.Terminations == 0 ? "occupied" : "available", now), () => { }, default, () => now);
        var queued = await asynchronous.PreviewAsync(one, "app", default);
        using var wait = new CancellationTokenSource();
        var pending = asynchronous.ConfirmAsync(one, "app", queued.Id, wait.Token);
        wait.Cancel();
        try { await pending; } catch (OperationCanceledException) { }
        await asynchronous.DrainAsync();
        Check(cancelled.Terminations == 1, "An accepted confirmation was discarded with the phone wait");

        var shared = new FakeSystem(one, two);
        var serialized = new WorkshopTakeovers("fixture", shared, (id, _) => Task.FromResult(new WorkshopTakeoverSession(id, id, "app")),
            _ => new(shared.Terminations == 0 ? "occupied" : "available", now), () => { }, default, () => now);
        var left = await serialized.PreviewAsync(one, "app", default);
        var right = await serialized.PreviewAsync(two, "app", default);
        var outcomes = await Task.WhenAll(
            Attempt(() => serialized.ConfirmAsync(one, "app", left.Id, default)),
            Attempt(() => serialized.ConfirmAsync(two, "app", right.Id, default)));
        Check(shared.Terminations == 1 && outcomes.Count(value => value) == 1, "Separate plans repeated termination of the same owner");
        static async Task<bool> Attempt(Func<Task<WorkshopTakeoverResult>> action)
        {
            try { await action(); return true; }
            catch (WorkshopException error) when (error.Code == "codex_takeover_changed") { return false; }
        }
        Console.WriteLine("PASS: takeover project/thread binding, expiry, changed impact/process rejection, confirmation deduplication, unknown outcomes and disconnected waits");
    }
}
