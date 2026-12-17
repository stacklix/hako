using System;
using System.IO;
using System.Security.Cryptography;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Kage.Core;
using Kage.Platform;
using Microsoft.Win32;

namespace Kage.Shell;

public partial class ServerSettingsView : UserControl
{
    private readonly Func<string, string, int, Task> apply;
    private readonly Func<Task> clear;
    private readonly Func<string, Task> saveKey;
    private readonly AgentStartup startup;
    private readonly Func<int, Task> saveDevice;
    private bool loadingStartup = true;
    private string privateKey = "";
    public ServerSettingsView(Func<string, string, int, Task> apply, Func<Task> clear, Func<string, Task> saveKey, AgentStartup startup, Func<int, Task> saveDevice)
    {
        this.startup = startup; this.saveDevice = saveDevice;
        InitializeComponent(); this.apply = apply; this.clear = clear; this.saveKey = saveKey;
        Loaded += (_, _) => { RefreshStartup(); RefreshPairing(); };
    }

    internal AgentRuntime? Runtime { get; set; }
    private void RefreshPairing()
    {
        RevokePhone.IsEnabled = Runtime?.Pairing.Paired == true;
        PairStatus.Text = RevokePhone.IsEnabled ? "已配对一台手机 · 清除服务器凭据不会撤销配对" : "尚未配对手机";
    }

    private void PairClick(object sender, RoutedEventArgs e)
    {
        if (Runtime is not { DevicePort: > 0 } runtime || DevicePort.Text.Trim() != runtime.DevicePort.ToString())
        { PairStatus.Text = "请先设置并保存非零设备端口。"; return; }
        var addresses = AgentLanEndpoint.Addresses();
        string deviceId;
        try { deviceId = runtime.Pairing.DeviceId; }
        catch (Exception) { PairStatus.Text = "无法读取设备 ID，请检查配置目录。"; return; }
        var owner = Window.GetWindow(this);
        if (MessageBox.Show(owner, "配对后，手机可通过内网或已配置的公网入口管理本机，包括文件、服务、Android 设备和密钥。新配对成功将替换之前的手机。是否生成一次性配对码？",
            "允许手机管理本机", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        var code = runtime.Pairing.Begin();
        try
        {
            MessageBox.Show(owner, $"在 Hako 的「设备管理 → 编辑设备 → 直连配对」中填写，或选择「添加 Agent → 直连配对」。\n\n设备 ID    {deviceId}\nApp ID    device-{deviceId}\n内网地址    {(addresses.Length == 0 ? "无" : string.Join("、", addresses))}\n设备端口    {runtime.DevicePort}\n配对码    {code}\n\n仅限本人使用，3 分钟内有效。配对成功后再关闭此窗口，关闭即失效。",
                "配对手机", MessageBoxButton.OK, MessageBoxImage.Information);
        }
        finally { runtime.Pairing.Cancel(); RefreshPairing(); }
    }

    private void RevokeClick(object sender, RoutedEventArgs e)
    {
        if (Runtime == null || MessageBox.Show(Window.GetWindow(this), "撤销后，手机需要重新配对才能直连。", "撤销手机配对",
            MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        try { Runtime.Pairing.Revoke(); RefreshPairing(); }
        catch (Exception) { PairStatus.Text = "撤销失败，请检查本机配置目录权限。"; }
    }
    private void InputRowMouseUp(object sender, MouseButtonEventArgs e) => FormInput.FocusRow(sender, e);
    private void RefreshStartup()
    {
        loadingStartup = true;
        try
        {
            var enabled = startup.IsEnabled;
            StartupToggle.IsChecked = enabled;
            StartupMessage.Text = enabled ? "已启用自动启动。" : "未启用自动启动。";
        }
        catch (Exception error) { StartupToggle.IsChecked = false; StartupMessage.Text = "读取自动启动设置失败：" + error.Message; }
        finally { loadingStartup = false; }
    }
    private void StartupChanged(object sender, RoutedEventArgs e)
    {
        if (loadingStartup) return;
        try { startup.SetEnabled(StartupToggle.IsChecked == true); RefreshStartup(); }
        catch (Exception error)
        {
            RefreshStartup();
            StartupMessage.Text = "自动启动设置失败：" + error.Message;
        }
    }
    public void Load(AgentSettings settings) { ServerUrl.Text = settings.Url; Username.Text = settings.Username; DevicePort.Text = settings.DevicePort.ToString(); privateKey = settings.PrivateKey; UpdateKey(); }
    private async void SaveDeviceClick(object sender, RoutedEventArgs e)
    {
        IsEnabled = false;
        try { await saveDevice(ParseDevicePort()); Message.Text = "设备端口已保存。"; }
        catch (Exception error) { Message.Text = error.Message; }
        finally { IsEnabled = true; }
    }
    private int ParseDevicePort() => int.TryParse(DevicePort.Text, out var port) && port is >= 0 and <= 65535
        ? port : throw new ArgumentException("设备端口必须为 0–65535 的整数。");
    private void UpdateKey()
    {
        ExportPublicKey.IsEnabled = privateKey.Length > 0;
        if (privateKey.Length == 0) { KeyStatus.Text = "尚未配置"; return; }
        using var rsa = RSA.Create(); rsa.ImportFromPem(privateKey);
        KeyStatus.Text = $"RSA {rsa.KeySize} · 指纹 {AgentSettings.KeyId(rsa)}";
    }
    private async void ImportClick(object sender, RoutedEventArgs e)
    {
        try
        {
            var dialog = new OpenFileDialog { Title = "导入 RSA 私钥（未加密 PKCS#8 或 PKCS#1 PEM）", Filter = "PEM 私钥|*.pem;*.key|所有文件|*.*" };
            if (dialog.ShowDialog() != true) return;
            if (!ConfirmKeyReplacement()) return;
            IsEnabled = false;
            var normalized = AgentKeys.NormalizePrivateKey(await File.ReadAllTextAsync(dialog.FileName));
            await saveKey(normalized);
            privateKey = normalized; UpdateKey(); Message.Text = "私钥已导入并加密保存。请导出公钥登记到服务端，再保存并连接。";
        }
        catch (Exception error) { Message.Text = "导入失败：" + error.Message; }
        finally { IsEnabled = true; }
    }
    private bool ConfirmKeyReplacement() => privateKey.Length == 0 || MessageBox.Show("替换密钥会断开当前连接，需要重新登记服务端公钥。继续？", "替换设备密钥", MessageBoxButton.YesNo) == MessageBoxResult.Yes;
    private async void GenerateClick(object sender, RoutedEventArgs e)
    {
        if (!ConfirmKeyReplacement()) return;
        IsEnabled = false;
        try
        {
            Message.Text = "正在生成 RSA 3072 位公私钥对…";
            var generated = await Task.Run(AgentKeys.GeneratePrivateKey);
            await saveKey(generated);
            privateKey = generated; UpdateKey(); Message.Text = "公私钥对已生成并加密保存。请导出公钥登记到服务端，再保存并连接。";
        }
        catch (Exception error) { Message.Text = "生成失败：" + error.Message; }
        finally { IsEnabled = true; }
    }
    private void ExportClick(object sender, RoutedEventArgs e)
    {
        try
        {
            var dialog = new SaveFileDialog { Title = "导出服务端使用的公钥", FileName = "desktop.public.pem", Filter = "PEM 公钥|*.pem" };
            if (dialog.ShowDialog() == true)
            {
                File.WriteAllText(dialog.FileName, AgentKeys.ExportPublicKey(privateKey));
                Message.Text = "公钥已导出。将其登记到服务端后，点击保存并连接。";
            }
        }
        catch (Exception error) { Message.Text = "导出失败：" + error.Message; }
    }
    private async void SaveClick(object sender, RoutedEventArgs e)
    {
        IsEnabled = false;
        try { await apply(ServerUrl.Text.Trim().TrimEnd('/'), Username.Text.Trim(), ParseDevicePort()); Message.Text = "已加密保存，正在连接。"; }
        catch (Exception error) { Message.Text = error.Message; }
        finally { IsEnabled = true; }
    }
    private async void ClearClick(object sender, RoutedEventArgs e)
    {
        if (MessageBox.Show("清除本机服务器设置和私钥并断开连接？", "清除配置", MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
        IsEnabled = false;
        try { await clear(); ServerUrl.Text = ""; Username.Text = ""; privateKey = ""; UpdateKey(); Message.Text = "服务器凭据已清除，独立直连端口保留。"; }
        catch (Exception error) { Message.Text = error.Message; }
        finally { IsEnabled = true; }
    }
}
