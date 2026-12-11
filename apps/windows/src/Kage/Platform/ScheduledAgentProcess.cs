using System;
using System.IO;
using System.Security.Principal;

namespace Kage.Platform;

// Task Scheduler creates the candidate outside the old workshop's process tree.
// Breaking out of a Windows Job alone does not protect against Kill(entireProcessTree).
internal static class ScheduledAgentProcess
{
    private static string Quote(string value) => value.IndexOfAny(['"', '\0']) >= 0
        ? throw new ArgumentException("Invalid process argument.")
        : "\"" + value + new string('\\', value.Length - value.TrimEnd('\\').Length) + "\"";
    internal static void Start(string name, string executable, string[] arguments)
    {
        dynamic service = Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service", true)!)!;
        service.Connect();
        dynamic folder = service.GetFolder("\\");
        dynamic definition = service.NewTask(0);
        definition.RegistrationInfo.Description = "Kage independent installation session";
        definition.Principal.UserId = WindowsIdentity.GetCurrent().User!.Value;
        definition.Principal.LogonType = 3; // Current interactive user; never store a password.
        definition.Principal.RunLevel = 0;
        definition.Settings.AllowDemandStart = true;
        definition.Settings.DisallowStartIfOnBatteries = false;
        definition.Settings.StopIfGoingOnBatteries = false;
        definition.Settings.ExecutionTimeLimit = "PT0S";
        definition.Settings.MultipleInstances = 2;
        definition.Settings.Hidden = true;
        dynamic action = definition.Actions.Create(0);
        action.Path = Path.GetFullPath(executable);
        action.WorkingDirectory = Path.GetDirectoryName(action.Path);
        action.Arguments = string.Join(" ", Array.ConvertAll(arguments, Quote));
        bool registered = false;
        try
        {
            dynamic task = folder.RegisterTaskDefinition(name, definition, 2, definition.Principal.UserId, null, 3);
            registered = true;
            task.Run(null);
        }
        catch { if (registered) folder.DeleteTask(name, 0); throw; }
    }
    internal static void Remove(string name)
    {
        dynamic service = Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service", true)!)!;
        service.Connect(); service.GetFolder("\\").DeleteTask(name, 0);
    }
}
