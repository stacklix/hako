using System;
using System.IO;
using System.Security.Cryptography;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using Kage.Core;
using Kage.Platform;
using Microsoft.Win32;

namespace Kage.Shell;

public partial class ServerSettingsView : UserControl
{
    private readonly Func<AgentSettings, Task> apply;
    private readonly Func<Task> clear;
    private readonly Func<string, Task> saveKey;
    private readonly AgentStartup startup;
    private readonly Func<int, int, string, Task> saveDirect;
    private bool loadingStartup = true;
    private string privateKey = "";
    public ServerSettingsView(Func<AgentSettings, Task> apply, Func<Task> clear, Func<string, Task> saveKey, AgentStartup startup, Func<int, int, string, Task> saveDirect)
    {
        this.startup = startup; this.saveDirect = saveDirect;
        InitializeComponent(); this.apply = apply; this.clear = clear; this.saveKey = saveKey;
        Loaded += (_, _) => RefreshStartup();
    }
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
    public void Load(AgentSettings settings) { ServerUrl.Text = settings.Url; Username.Text = settings.Username; DirectPort.Text = settings.DirectPort.ToString(); DevicePort.Text = settings.DevicePort.ToString(); WorkshopOrigins.Text = settings.WorkshopOrigins; privateKey = settings.PrivateKey; UpdateKey(); }
    private async void SaveDirectClick(object sender, RoutedEventArgs e)
    {
        IsEnabled = false;
        try { await saveDirect(ParseDirectPort(), ParseDevicePort(), WorkshopOrigins.Text.Trim()); Message.Text = "局域网直连配置已保存。"; }
        catch (Exception error) { Message.Text = error.Message; }
        finally { IsEnabled = true; }
    }
    private int ParseDirectPort() => int.TryParse(DirectPort.Text, out var port) && port is >= 0 and <= 65535
        ? port : throw new ArgumentException("直连端口必须为 0–65535 的整数。");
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
        try { await apply(new AgentSettings(ServerUrl.Text.Trim().TrimEnd('/'), Username.Text.Trim(), privateKey, ParseDirectPort(), ParseDevicePort(), WorkshopOrigins.Text.Trim())); Message.Text = "已加密保存，正在连接。"; }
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
