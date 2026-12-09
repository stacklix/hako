using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace Hako.Platform;

// Launch the registered Windows command line itself. Only the explicitly named
// executable runs; quoting and shell operators are never interpreted by a shell.
internal static class RegisteredServiceProcess
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct StartupInfo
    {
        public int Size;
        public string? Reserved, Desktop, Title;
        public int X, Y, Width, Height, CharactersX, CharactersY, Fill, Flags;
        public short Show, ReservedSize;
        public IntPtr ReservedPointer, Input, Output, Error;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct StartupInfoEx { public StartupInfo Startup; public IntPtr Attributes; }
    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInfo { public IntPtr Process, Thread; public int ProcessId, ThreadId; }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CommandLineToArgvW(string commandLine, out int count);
    [DllImport("kernel32.dll")] private static extern IntPtr LocalFree(IntPtr memory);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcessW(string? application, StringBuilder arguments, IntPtr processAttributes,
        IntPtr threadAttributes, bool inherit, uint flags, IntPtr environment, string directory,
        ref StartupInfoEx startup, out ProcessInfo information);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref IntPtr size);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool UpdateProcThreadAttribute(IntPtr list, uint flags, IntPtr attribute, IntPtr value, IntPtr size, IntPtr previous, IntPtr returned);
    [DllImport("kernel32.dll")] private static extern void DeleteProcThreadAttributeList(IntPtr list);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool DuplicateHandle(IntPtr sourceProcess, IntPtr source, IntPtr targetProcess,
        out IntPtr target, uint access, bool inherit, uint options);
    [DllImport("kernel32.dll")] private static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern uint ResumeThread(IntPtr thread);
    [DllImport("kernel32.dll")] private static extern bool TerminateProcess(IntPtr process, uint code);

    internal static string Executable(string command)
    {
        if (string.IsNullOrWhiteSpace(command) || command.IndexOfAny(['\r', '\n', '\0']) >= 0)
            throw new ArgumentException("Expected one Windows executable command line.");
        var argv = CommandLineToArgvW(command.Trim(), out var count);
        if (argv == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
        try
        {
            var executable = count > 0 ? Marshal.PtrToStringUni(Marshal.ReadIntPtr(argv)) : null;
            if (string.IsNullOrWhiteSpace(executable) || executable.IndexOfAny(['\'', '&', '|', ';', '<', '>']) >= 0)
                throw new ArgumentException("The command must begin with an executable, not shell syntax.");
            return executable;
        }
        finally { LocalFree(argv); }
    }

    internal static Process Start(string command, string directory, string log)
    {
        var executable = Executable(command);
        // Let Windows search PATH for a bare executable name. An explicit path
        // is resolved against the configured working directory.
        if (executable.Contains('/') || executable.Contains('\\')) executable = Path.GetFullPath(executable, directory);
        else
        {
            string? resolved = null;
            foreach (var part in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
            {
                if (string.IsNullOrWhiteSpace(part)) continue;
                var candidate = Path.Combine(Environment.ExpandEnvironmentVariables(part.Trim('"')), Path.HasExtension(executable) ? executable : executable + ".exe");
                if (File.Exists(candidate)) { resolved = Path.GetFullPath(candidate); break; }
            }
            executable = resolved ?? throw new Win32Exception(2, "Registered executable was not found on PATH.");
        }
        using var output = new FileStream(log, FileMode.CreateNew, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
        using var input = new FileStream("NUL", FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        var current = GetCurrentProcess();
        IntPtr inheritedOutput = IntPtr.Zero, inheritedInput = IntPtr.Zero, attributes = IntPtr.Zero, handles = IntPtr.Zero;
        var initialized = false;
        ProcessInfo native = default;
        Process? process = null;
        var resumed = false;
        try
        {
            if (!DuplicateHandle(current, output.SafeFileHandle.DangerousGetHandle(), current, out inheritedOutput, 0, true, 2)
                || !DuplicateHandle(current, input.SafeFileHandle.DangerousGetHandle(), current, out inheritedInput, 0, true, 2))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            IntPtr size = IntPtr.Zero;
            InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref size);
            attributes = Marshal.AllocHGlobal(size);
            if (!InitializeProcThreadAttributeList(attributes, 1, 0, ref size)) throw new Win32Exception(Marshal.GetLastWin32Error());
            initialized = true;
            handles = Marshal.AllocHGlobal(2 * IntPtr.Size);
            Marshal.WriteIntPtr(handles, inheritedInput);
            Marshal.WriteIntPtr(handles, IntPtr.Size, inheritedOutput);
            if (!UpdateProcThreadAttribute(attributes, 0, (IntPtr)0x20002, handles, (IntPtr)(2 * IntPtr.Size), IntPtr.Zero, IntPtr.Zero))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            var startup = new StartupInfoEx { Startup = new StartupInfo {
                Size = Marshal.SizeOf<StartupInfoEx>(), Flags = 0x101,
                Input = inheritedInput, Output = inheritedOutput, Error = inheritedOutput
            }, Attributes = attributes };
            // File handles belong to the child too, so its logs keep working
            // after the guardian restarts. No parent-owned output pipe is used.
            if (!CreateProcessW(executable, new StringBuilder(command.Trim()), IntPtr.Zero, IntPtr.Zero, true,
                0x08080004, IntPtr.Zero, directory, ref startup, out native))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            process = Process.GetProcessById(native.ProcessId);
            _ = process.Handle;
            if (ResumeThread(native.Thread) == uint.MaxValue) throw new Win32Exception(Marshal.GetLastWin32Error());
            resumed = true;
            return process;
        }
        finally
        {
            if (!resumed && native.Process != IntPtr.Zero) { TerminateProcess(native.Process, 1); process?.Dispose(); }
            if (native.Thread != IntPtr.Zero) CloseHandle(native.Thread);
            if (native.Process != IntPtr.Zero) CloseHandle(native.Process);
            if (initialized) DeleteProcThreadAttributeList(attributes);
            if (attributes != IntPtr.Zero) Marshal.FreeHGlobal(attributes);
            if (handles != IntPtr.Zero) Marshal.FreeHGlobal(handles);
            if (inheritedInput != IntPtr.Zero) CloseHandle(inheritedInput);
            if (inheritedOutput != IntPtr.Zero) CloseHandle(inheritedOutput);
        }
    }
}
