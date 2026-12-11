using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Security.Principal;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;

namespace Kage.Core;

internal sealed record CodexLockProcess(int Id, long CreatedAt, string Name, string ImagePath);
internal sealed record CodexLockImpact(CodexLockProcess Process, string[] Threads);
internal interface ICodexTakeoverProcess : IDisposable
{
    bool TerminationRequested { get; }
    void Terminate();
}
internal interface ICodexTakeoverSystem
{
    CodexLockImpact Inspect(string home, string threadId, CancellationToken token);
    ICodexTakeoverProcess Open(CodexLockProcess process);
}

// Restart Manager lists users of a file, not byte-lock owners. Only a single
// identified user of a file with a confirmed byte lock is accepted. Ambiguity,
// incomplete scans and identity changes must never become a termination plan.
internal sealed class CodexTakeoverSystem(Func<string, bool>? permittedExecutable = null) : ICodexTakeoverSystem
{
    private readonly Func<string, bool> permitted = permittedExecutable ?? (path =>
        string.Equals(Path.GetFileName(path), "codex.exe", StringComparison.OrdinalIgnoreCase));

    public CodexLockImpact Inspect(string home, string threadId, CancellationToken token)
    {
        var target = Guid.Parse(threadId).ToString("D");
        var directory = Path.Combine(home, "thread-writer-locks");
        if (CodexWriterLock.Read(home, target) != CodexWriterState.Held)
            throw new InvalidOperationException("目标会话当前没有可确认的外部写锁，请刷新占用状态。");
        if ((File.GetAttributes(directory) & FileAttributes.ReparsePoint) != 0)
            throw new InvalidOperationException("写锁目录是链接，无法可靠检查影响范围。");
        var owners = Users(Path.Combine(directory, target + ".lock"));
        if (owners.Length != 1) throw new InvalidOperationException("无法唯一识别占用进程，不能强制接管。");
        var owner = owners[0];
        CodexLockProcess identity;
        using (var process = new PinnedProcess(owner.Id, owner.CreatedAt, permitted)) identity = process.Identity;
        var affected = new List<string>();
        var visited = 0;
        foreach (var file in Directory.EnumerateFiles(directory, "*.lock"))
        {
            token.ThrowIfCancellationRequested();
            if (++visited > 10000) throw new InvalidOperationException("写锁文件过多，无法完整核对影响范围。");
            if (!Guid.TryParse(Path.GetFileNameWithoutExtension(file), out var id)) continue;
            if ((File.GetAttributes(file) & FileAttributes.ReparsePoint) != 0)
                throw new InvalidOperationException("存在无法检查的写锁链接，不能确认全部受影响会话。");
            var thread = id.ToString("D");
            var state = CodexWriterLock.Read(home, thread);
            if (state == CodexWriterState.Free) continue;
            if (state != CodexWriterState.Held) throw new InvalidOperationException("部分写锁无法读取，不能确认全部受影响会话。");
            var users = thread == target ? owners : Users(file);
            if (users.Length == 0) throw new InvalidOperationException("部分写锁的占用进程无法识别，不能确认影响范围。");
            if (!users.Any(user => user == owner)) continue;
            if (users.Length != 1) throw new InvalidOperationException("受影响会话存在多个文件使用者，不能可靠识别持锁方。");
            affected.Add(thread);
            if (affected.Count > 128) throw new InvalidOperationException("受影响会话过多，不能完整展示确认清单。");
        }
        token.ThrowIfCancellationRequested();
        if (!affected.Contains(target) || CodexWriterLock.Read(home, target) != CodexWriterState.Held ||
            !Users(Path.Combine(directory, target + ".lock")).SequenceEqual(owners))
            throw new InvalidOperationException("占用状态已变化，请重新检查。");
        return new(identity, affected.Order(StringComparer.Ordinal).ToArray());
    }

    public ICodexTakeoverProcess Open(CodexLockProcess process)
    {
        var pinned = new PinnedProcess(process.Id, process.CreatedAt, permitted);
        if (pinned.Identity != process) { pinned.Dispose(); throw new InvalidOperationException("占用进程身份已变化。"); }
        return pinned;
    }

    private readonly record struct User(int Id, long CreatedAt);
    private static User[] Users(string path)
    {
        var key = new StringBuilder(33);
        var error = RmStartSession(out var session, 0, key);
        if (error != 0) throw new Win32Exception(error);
        try
        {
            error = RmRegisterResources(session, 1, [path], 0, IntPtr.Zero, 0, IntPtr.Zero);
            if (error != 0) throw new Win32Exception(error);
            uint needed = 0, count = 0;
            error = RmGetList(session, out needed, ref count, null, out var reasons);
            for (var attempt = 0; error == 234 && attempt < 3; attempt++)
            {
                if (needed > 256) throw new InvalidOperationException("文件使用进程过多。");
                var data = new ProcessInfo[needed]; count = needed;
                error = RmGetList(session, out needed, ref count, data, out reasons);
                if (error == 0 && reasons == 0)
                    return data.Take((int)count).Select(value => new User(value.Process.Id, Time(value.Process.Started))).Distinct()
                        .OrderBy(value => value.Id).ThenBy(value => value.CreatedAt).ToArray();
            }
            if (error != 0) throw new Win32Exception(error);
            if (reasons != 0) throw new InvalidOperationException("系统无法完整识别文件使用者。");
            return [];
        }
        finally { RmEndSession(session); }
    }

    private sealed class PinnedProcess : ICodexTakeoverProcess
    {
        private readonly SafeProcessHandle handle;
        internal CodexLockProcess Identity { get; }
        public bool TerminationRequested { get; private set; }
        internal PinnedProcess(int id, long createdAt, Func<string, bool> permitted)
        {
            if (id <= 4 || id == Environment.ProcessId) throw new InvalidOperationException("不能接管当前 Agent 或系统进程。");
            handle = OpenProcess(0x00101001, false, id); // synchronize, query-limited, terminate
            if (handle.IsInvalid) { handle.Dispose(); throw new Win32Exception(Marshal.GetLastWin32Error()); }
            try
            {
                if (!GetProcessTimes(handle, out var created, out _, out _, out _) || Time(created) != createdAt || WaitForSingleObject(handle, 0) != 258)
                    throw new InvalidOperationException("占用进程已经结束或 PID 已被复用。");
                var path = new StringBuilder(32768); var size = path.Capacity;
                if (!QueryFullProcessImageName(handle, 0, path, ref size)) throw new Win32Exception(Marshal.GetLastWin32Error());
                if (!permitted(path.ToString())) throw new InvalidOperationException("占用方不是可确认的 Codex 进程，不能强制结束。");
                if (!OpenProcessToken(handle, 8, out var access)) throw new Win32Exception(Marshal.GetLastWin32Error());
                using (access)
                {
                    GetTokenInformation(access, 1, IntPtr.Zero, 0, out var bytes);
                    if (bytes <= 0 || bytes > 65536) throw new InvalidOperationException("无法确认占用进程的用户。");
                    var buffer = Marshal.AllocHGlobal(bytes);
                    try
                    {
                        if (!GetTokenInformation(access, 1, buffer, bytes, out _)) throw new Win32Exception(Marshal.GetLastWin32Error());
                        using var current = WindowsIdentity.GetCurrent();
                        if (current.User is null || !new SecurityIdentifier(Marshal.ReadIntPtr(buffer)).Equals(current.User))
                            throw new InvalidOperationException("不能接管其他 Windows 用户的进程。");
                    }
                    finally { Marshal.FreeHGlobal(buffer); }
                }
                Identity = new(id, createdAt, Path.GetFileName(path.ToString()), path.ToString());
            }
            catch { handle.Dispose(); throw; }
        }
        public void Terminate()
        {
            if (WaitForSingleObject(handle, 0) != 258) throw new InvalidOperationException("占用进程已经结束，请重新检查。");
            if (!TerminateProcess(handle, 1)) throw new Win32Exception(Marshal.GetLastWin32Error());
            TerminationRequested = true;
            if (WaitForSingleObject(handle, 10000) != 0) throw new InvalidOperationException("进程结束结果待确认，请重新检查占用状态。");
        }
        public void Dispose() => handle.Dispose();
    }

    private static long Time(FILETIME time) => ((long)time.dwHighDateTime << 32) | (uint)time.dwLowDateTime;
    [StructLayout(LayoutKind.Sequential)] private struct UniqueProcess { internal int Id; internal FILETIME Started; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] private struct ProcessInfo
    {
        internal UniqueProcess Process;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] internal string Name;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] internal string Service;
        internal int Type; internal uint Status; internal uint Session;
        [MarshalAs(UnmanagedType.Bool)] internal bool Restartable;
    }
    [DllImport("rstrtmgr", CharSet = CharSet.Unicode)] private static extern int RmStartSession(out uint session, uint flags, StringBuilder key);
    [DllImport("rstrtmgr", CharSet = CharSet.Unicode)] private static extern int RmRegisterResources(uint session, uint files, string[] names, uint apps, IntPtr processes, uint services, IntPtr serviceNames);
    [DllImport("rstrtmgr", CharSet = CharSet.Unicode)] private static extern int RmGetList(uint session, out uint needed, ref uint count, [In, Out] ProcessInfo[]? info, out uint reasons);
    [DllImport("rstrtmgr")] private static extern int RmEndSession(uint session);
    [DllImport("kernel32", SetLastError = true)] private static extern SafeProcessHandle OpenProcess(uint access, bool inherit, int id);
    [DllImport("kernel32", SetLastError = true)] private static extern bool GetProcessTimes(SafeProcessHandle process, out FILETIME created, out FILETIME exited, out FILETIME kernel, out FILETIME user);
    [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool QueryFullProcessImageName(SafeProcessHandle process, int flags, StringBuilder path, ref int size);
    [DllImport("kernel32", SetLastError = true)] private static extern bool TerminateProcess(SafeProcessHandle process, uint exitCode);
    [DllImport("kernel32")] private static extern uint WaitForSingleObject(SafeProcessHandle process, uint milliseconds);
    [DllImport("advapi32", SetLastError = true)] private static extern bool OpenProcessToken(SafeProcessHandle process, uint access, out SafeAccessTokenHandle token);
    [DllImport("advapi32", SetLastError = true)] private static extern bool GetTokenInformation(SafeAccessTokenHandle token, int kind, IntPtr data, int length, out int needed);
}
