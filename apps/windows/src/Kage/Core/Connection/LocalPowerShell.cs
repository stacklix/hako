using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Channels;
using System.Threading.Tasks;
using Microsoft.Win32.SafeHandles;

namespace Kage.Core;

// One ConPTY per authenticated web terminal. The executable, arguments and working
// directory are device-owned. No startup command or environment comes from the client.
internal static class LocalPowerShell
{
    internal static bool TryParse(JsonElement value, out int columns, out int rows)
    {
        columns = rows = 0;
        return value.ValueKind == JsonValueKind.Object && value.EnumerateObject().Count() == 3 &&
            value.TryGetProperty("shell", out var shell) && shell.ValueKind == JsonValueKind.String && shell.ValueEquals("powershell") &&
            Dimensions(value, out columns, out rows);
    }

    private static bool Dimensions(JsonElement value, out int columns, out int rows)
    {
        columns = rows = 0;
        return value.TryGetProperty("columns", out var width) && width.ValueKind == JsonValueKind.Number && width.TryGetInt32(out columns)
            && value.TryGetProperty("rows", out var height) && height.ValueKind == JsonValueKind.Number && height.TryGetInt32(out rows)
            && AgentSshLogin.ValidSize(columns, rows);
    }

    internal static async Task RunAsync(int columns, int rows, ChannelReader<(int Kind, byte[] Data)> input,
        Func<int, byte[], CancellationToken, Task> send, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        Check(CreatePipe(out var consoleInput, out var writer, IntPtr.Zero, 0));
        using var inputPipe = consoleInput;
        using var stdin = new FileStream(writer, FileAccess.Write, 1);
        Check(CreatePipe(out var reader, out var consoleOutput, IntPtr.Zero, 0));
        using var outputPipe = consoleOutput;
        using var stdout = new FileStream(reader, FileAccess.Read, 1);
        Marshal.ThrowExceptionForHR(CreatePseudoConsole(new Size(columns, rows), inputPipe, outputPipe, 0, out var console));
        inputPipe.Dispose(); outputPipe.Dispose();
        using var io = CancellationTokenSource.CreateLinkedTokenSource(token);
        using var job = CreateJobObjectW(IntPtr.Zero, null);
        Process? process = null;
        Task output = Task.CompletedTask, incoming = Task.CompletedTask;
        try
        {
            if (job.IsInvalid) throw new Win32Exception();
            var limits = new JobLimits { Flags = 0x2000 }; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
            Check(SetInformationJobObject(job, 9, ref limits, Marshal.SizeOf<JobLimits>()));
            process = Start(console, job);
            await send(1, Encoding.UTF8.GetBytes("powershell_ready"), token);
            output = Task.Run(async () =>
            {
                var buffer = new byte[4096];
                int count;
                // Keep draining during ClosePseudoConsole, which can block on pending output.
                while ((count = stdout.Read(buffer)) != 0)
                    if (!io.IsCancellationRequested) await send(2, buffer.AsSpan(0, count).ToArray(), io.Token);
            });
            incoming = Task.Run(async () =>
            {
                await foreach (var frame in input.ReadAllAsync(io.Token))
                {
                    io.Token.ThrowIfCancellationRequested();
                    if (frame.Kind == 2)
                    {
                        try { stdin.Write(frame.Data); }
                        finally { Array.Clear(frame.Data); }
                    }
                    else
                    {
                        using var message = JsonDocument.Parse(frame.Data);
                        if (!Dimensions(message.RootElement, out var width, out var height)) throw new InvalidDataException();
                        Marshal.ThrowExceptionForHR(ResizePseudoConsole(console, new Size(width, height)));
                    }
                }
            });
            var exit = process.WaitForExitAsync(token);
            var completed = await Task.WhenAny(exit, output, incoming);
            await completed;
        }
        finally
        {
            await io.CancelAsync();
            job.Dispose();
            process?.Dispose();
            // A failed transport may have stopped the output pump already.
            if (output.IsCompleted) stdout.Dispose();
            try { await incoming; }
            catch (Exception e) when (e is OperationCanceledException or IOException) { }
            finally
            {
                stdin.Dispose();
                ClosePseudoConsole(console);
                try { await output; }
                catch (Exception e) when (e is OperationCanceledException or IOException or ObjectDisposedException) { }
            }
        }
    }

    private static Process Start(IntPtr console, SafeFileHandle job)
    {
        // STARTF_USESTDHANDLES with null streams prevents inheriting redirected Agent I/O.
        var info = new StartupInfoEx { Size = Marshal.SizeOf<StartupInfoEx>(), Flags = 0x100 };
        nuint bytes = 0;
        InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref bytes);
        info.Attributes = Marshal.AllocHGlobal(checked((int)bytes));
        try
        {
            Check(InitializeProcThreadAttributeList(info.Attributes, 1, 0, ref bytes));
            try
            {
                Check(UpdateProcThreadAttribute(info.Attributes, 0, 0x20016, console, (nuint)IntPtr.Size, IntPtr.Zero, IntPtr.Zero));
                var exe = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
                var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                // Suspend until assigned to the session job, including all future children.
                Check(CreateProcessW(exe, new StringBuilder($"\"{exe}\" -NoLogo -NoProfile"), IntPtr.Zero, IntPtr.Zero,
                    false, 0x80000 | 0x4, IntPtr.Zero, home, ref info, out var child));
                using var handle = new SafeProcessHandle(child.Process, true);
                using var thread = new SafeWaitHandle(child.Thread, true);
                try
                {
                    Check(AssignProcessToJobObject(job, handle));
                    Check(ResumeThread(thread) != uint.MaxValue);
                    return Process.GetProcessById(child.Id);
                }
                catch { TerminateProcess(handle, 1); throw; }
            }
            finally { DeleteProcThreadAttributeList(info.Attributes); }
        }
        finally { Marshal.FreeHGlobal(info.Attributes); }
    }

    private static void Check(bool result) { if (!result) throw new Win32Exception(); }

    [StructLayout(LayoutKind.Sequential)]
    private readonly struct Size(int columns, int rows)
    {
        public readonly short X = (short)columns, Y = (short)rows;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct StartupInfoEx
    {
        public int Size;
        public IntPtr Reserved, Desktop, Title;
        public int X, Y, Width, Height, Columns, Rows, Fill, Flags;
        public short Show, ReservedSize;
        public IntPtr ReservedBytes, Input, Output, Error, Attributes;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInfo { public IntPtr Process, Thread; public int Id, ThreadId; }
    [StructLayout(LayoutKind.Sequential)]
    private struct JobLimits
    {
        public long ProcessTime, JobTime;
        public uint Flags;
        public nuint MinWorkingSet, MaxWorkingSet;
        public uint Processes;
        public nuint Affinity;
        public uint Priority, Scheduling;
        public ulong Reads, Writes, Other, ReadBytes, WriteBytes, OtherBytes;
        public nuint ProcessMemory, JobMemory, PeakProcess, PeakJob;
    }

    private const string Kernel = "kernel32.dll";
    [DllImport(Kernel, SetLastError = true)] private static extern bool CreatePipe(out SafeFileHandle read, out SafeFileHandle write, IntPtr attributes, int size);
    [DllImport(Kernel)] private static extern int CreatePseudoConsole(Size size, SafeFileHandle input, SafeFileHandle output, int flags, out IntPtr console);
    [DllImport(Kernel)] private static extern int ResizePseudoConsole(IntPtr console, Size size);
    [DllImport(Kernel)] private static extern void ClosePseudoConsole(IntPtr console);
    [DllImport(Kernel, SetLastError = true)] private static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref nuint size);
    [DllImport(Kernel, SetLastError = true)] private static extern bool UpdateProcThreadAttribute(IntPtr list, int flags, nuint attribute, IntPtr value, nuint size, IntPtr previous, IntPtr returned);
    [DllImport(Kernel)] private static extern void DeleteProcThreadAttributeList(IntPtr list);
    [DllImport(Kernel, SetLastError = true, CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern bool CreateProcessW(string app, StringBuilder arguments, IntPtr processAttributes, IntPtr threadAttributes,
        bool inherit, uint flags, IntPtr environment, string directory, ref StartupInfoEx startup, out ProcessInfo child);
    [DllImport(Kernel, SetLastError = true)] private static extern SafeFileHandle CreateJobObjectW(IntPtr attributes, string? name);
    [DllImport(Kernel, SetLastError = true)] private static extern bool SetInformationJobObject(SafeFileHandle job, int kind, ref JobLimits limits, int size);
    [DllImport(Kernel, SetLastError = true)] private static extern bool AssignProcessToJobObject(SafeFileHandle job, SafeProcessHandle process);
    [DllImport(Kernel, SetLastError = true)] private static extern uint ResumeThread(SafeWaitHandle thread);
    [DllImport(Kernel)] private static extern bool TerminateProcess(SafeProcessHandle process, int code);
}
