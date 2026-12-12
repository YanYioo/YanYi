using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Management;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Threading.Tasks;
using System.Windows.Forms;

internal static class GamepadConnections {
    internal enum Health : byte { Ready = 1, Missing = 2, Inactive = 3, Error = 4, Unknown = 5 }

    internal static Health Inspect(out string detail) {
        bool registered = false, running = false, device = false, healthyDevice = false;
        string problem = null;
        try {
            using (var query = new ManagementObjectSearcher("SELECT State FROM Win32_SystemDriver WHERE Name='usbip2_ude'"))
            using (var rows = query.Get()) foreach (ManagementObject row in rows) using (row) {
                registered = true;
                running = string.Equals(Convert.ToString(row["State"]), "Running", StringComparison.OrdinalIgnoreCase);
            }
            using (var query = new ManagementObjectSearcher("SELECT ConfigManagerErrorCode FROM Win32_PnPEntity WHERE Service='usbip2_ude' AND Present=TRUE"))
            using (var rows = query.Get()) foreach (ManagementObject row in rows) using (row) {
                device = true;
                var code = row["ConfigManagerErrorCode"];
                if (code != null && Convert.ToUInt32(code) == 0) healthyDevice = true;
                else problem = code == null ? "无法读取设备状态" : "设备管理器错误码 " + code;
            }
        } catch (Exception e) { detail = "无法读取电脑驱动状态：" + e.Message; return Health.Unknown; }
        if (problem != null) { detail = "USB/IP 虚拟总线异常：" + problem; return Health.Error; }
        if (running && healthyDevice) { detail = "USB/IP 虚拟总线正常，驱动已运行，设备管理器状态正常。"; return Health.Ready; }
        if (!registered) { detail = "未检测到 USB/IP 虚拟总线驱动。"; return Health.Missing; }
        detail = device ? "已发现虚拟总线，驱动尚未运行。" : "已注册驱动，未发现在线的虚拟总线设备。";
        return Health.Inactive;
    }

    static string LanAddresses() {
        var addresses = NetworkInterface.GetAllNetworkInterfaces()
            .Where(n => n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType != NetworkInterfaceType.Loopback)
            .SelectMany(n => n.GetIPProperties().UnicastAddresses.Where(a => a.Address.AddressFamily == AddressFamily.InterNetwork)
                .Select(a => n.Name + "   " + a.Address))
            .ToArray();
        return addresses.Length == 0 ? "未发现可用的局域网 IPv4 地址。" : "本机局域网地址" + Environment.NewLine + string.Join(Environment.NewLine, addresses);
    }

    static string UsbDevices() {
        var dir = Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"GamepadHost","platform-tools","windows");
        var exe = Path.Combine(dir,"adb.exe");
        if (!File.Exists(exe)) return "随包的 USB 连接组件缺失。";
        using (var process = Process.Start(new ProcessStartInfo(exe, "-d get-state") {
            WorkingDirectory=dir, UseShellExecute=false, CreateNoWindow=true, RedirectStandardOutput=true, RedirectStandardError=true
        })) {
            var output = process.StandardOutput.ReadToEndAsync();
            var error = process.StandardError.ReadToEndAsync();
            if (!process.WaitForExit(8000)) { process.Kill(); return "USB 设备检测超时。"; }
            if (process.ExitCode != 0) {
                var reason = error.Result.Trim();
                if (reason.Contains("unauthorized")) return "已识别 USB 设备，请在手机上确认 USB 调试授权。";
                return "USB 检测结果：" + reason;
            }
            var state = output.Result.Trim();
            return state == "device" ? "已识别并授权 USB 设备。" : "USB 设备状态：" + state;
        }
    }

    static int Maintenance(string host, bool configure) {
        using (var process = Process.Start(new ProcessStartInfo(host, configure ? "--install-usbip" : "--usbip-status") {
            WorkingDirectory = Path.GetDirectoryName(host), UseShellExecute = configure,
            Verb = configure ? "runas" : "", CreateNoWindow = !configure
        })) {
            process.WaitForExit();
            return process.ExitCode;
        }
    }

    internal static bool PrepareDriver(string host, IWin32Window owner) {
        try {
            int status = Maintenance(host, false);
            if (status == 2) {
                status = Maintenance(host, true);
                if (status == 0) status = Maintenance(host, false);
            }
            if (status == 0) return true;
            MessageBox.Show(owner, status == 3010 ? "虚拟手柄驱动已配置，请重新启动 Windows 后连接。" :
                "系统未能启用内置虚拟手柄驱动，状态码 " + status, "言易 · 手柄模式");
        } catch (Win32Exception ex) {
            MessageBox.Show(owner, ex.NativeErrorCode == 1223 ? "已取消 Windows 驱动授权。" : ex.Message, "言易 · 手柄模式");
        }
        return false;
    }

    public static void Show(Form owner, string host) {
        using (var dialog = new Form()) {
            dialog.Text = "言易 · 连接与驱动";
            dialog.StartPosition = FormStartPosition.CenterParent;
            dialog.MinimizeBox = dialog.MaximizeBox = false;
            dialog.ClientSize = new System.Drawing.Size(480,345);
            var page = new FlowLayoutPanel { Dock=DockStyle.Fill, Padding=new Padding(12), FlowDirection=FlowDirection.TopDown, WrapContents=false, AutoScroll=true };
            var modes = new ComboBox { DropDownStyle=ComboBoxStyle.DropDownList, Width=252 };
            modes.Items.AddRange(new object[] {"局域网 Wi-Fi","USB 数据线","蓝牙"});
            var connection = new TextBox { Multiline=true, ReadOnly=true, Width=434, Height=70, ScrollBars=ScrollBars.Vertical };
            var check = new Button { AutoSize=true };
            var status = new Label { Width=434, Height=42, Text="正在检测电脑驱动…" };
            var row = new FlowLayoutPanel { AutoSize=true };
            var refresh = new Button { Text="重新检测驱动", AutoSize=true };
            var install = new Button { Text="启用内置驱动", AutoSize=true, Enabled=File.Exists(host) };
            var done = new Button { Text="返回手柄", AutoSize=true, DialogResult=DialogResult.Cancel };
            Func<Task> checkDriver = async () => {
                refresh.Enabled = false;
                var result = await Task.Run(() => { string detail; Inspect(out detail); return detail; });
                if (dialog.IsDisposed) return;
                status.Text = result; refresh.Enabled = true;
            };
            refresh.Click += async (s,e) => await checkDriver();
            install.Click += async (s,e) => {
                install.Enabled = false;
                PrepareDriver(host,dialog);
                await checkDriver();
                if (!dialog.IsDisposed) install.Enabled = true;
            };
            modes.SelectedIndexChanged += (s,e) => {
                string[] actions = {"查看局域网地址","检测 USB 设备","打开系统蓝牙配对"};
                string[] hints = {"手机选择 Wi-Fi，连接同一局域网后在手柄主机中配对。","手机选择 USB，连接数据线后确认 USB 调试授权。","手机选择蓝牙，在系统蓝牙设置中完成配对。"};
                check.Text=actions[modes.SelectedIndex]; connection.Text=hints[modes.SelectedIndex];
            };
            check.Click += async (s,e) => {
                int selected = modes.SelectedIndex;
                try {
                    if (selected == 2) { Process.Start(new ProcessStartInfo("ms-settings:bluetooth") { UseShellExecute=true }); return; }
                    check.Enabled=false;
                    string result = await Task.Run(selected == 0 ? (Func<string>)LanAddresses : UsbDevices);
                    if (!dialog.IsDisposed && selected == modes.SelectedIndex) connection.Text=result;
                } catch (Exception ex) { if (!dialog.IsDisposed) connection.Text=ex.Message; }
                finally { if (!dialog.IsDisposed) check.Enabled=true; }
            };
            modes.SelectedIndex=0;
            row.Controls.AddRange(new Control[] {refresh,install,done});
            page.Controls.AddRange(new Control[] {new Label { Text="检查的连接方式",AutoSize=true },modes,connection,check,new Label { Text="Windows 虚拟手柄驱动",AutoSize=true,Margin=new Padding(3,14,3,3) },status,row});
            dialog.Controls.Add(page); dialog.CancelButton=done;
            dialog.Shown += async (s,e) => await checkDriver();
            dialog.ShowDialog(owner);
        }
    }
}
