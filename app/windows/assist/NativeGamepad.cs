using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

internal static class NativeGamepad {
    const int Style = -16;
    const int CaptionAndFrame = 0x00C40000;
    const int Child = 0x40000000;
    const int Popup = unchecked((int)0x80000000);
    const uint FrameChanged = 0x0034; // NOZORDER | NOACTIVATE | FRAMECHANGED
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left, Top, Right, Bottom; }
    delegate bool EnumProc(IntPtr window, IntPtr unused);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr unused);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out int pid);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr window, StringBuilder text, int size);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr window, int index);
    [DllImport("user32.dll")] static extern int SetWindowLong(IntPtr window, int index, int style);
    [DllImport("user32.dll")] static extern IntPtr GetParent(IntPtr window);
    [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SetParent(IntPtr window, IntPtr parent);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int w, int h, uint flags);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int cmd);
    [DllImport("user32.dll")] static extern IntPtr GetWindowDpiAwarenessContext(IntPtr window);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);

    sealed class Owner : IWin32Window {
        public IntPtr Handle { get; private set; }
        public Owner(IntPtr window) { Handle = window; }
    }
    static IntPtr FindHostWindow(int pid) {
        var found = IntPtr.Zero;
        EnumWindows((window, _) => {
            int candidate; GetWindowThreadProcessId(window, out candidate);
            if (candidate != pid) return true;
            var title = new StringBuilder(128);
            GetWindowText(window, title, title.Capacity);
            if (!title.ToString().StartsWith("GKME", StringComparison.OrdinalIgnoreCase)) return true;
            found = window;
            return false;
        }, IntPtr.Zero);
        return found;
    }
    static IntPtr RunningHost() {
        using (var self = Process.GetCurrentProcess()) {
            foreach (var process in Process.GetProcessesByName("GKME")) {
                using (process) {
                    try {
                        if (process.SessionId != self.SessionId) continue;
                        var window = FindHostWindow(process.Id);
                        if (window != IntPtr.Zero) return window;
                    } catch (InvalidOperationException) { }
                }
            }
        }
        return IntPtr.Zero;
    }
    static bool UsesBundledHost(IntPtr window) {
        int pid;
        GetWindowThreadProcessId(window, out pid);
        try {
            using (var process = Process.GetProcessById(pid)) {
                var bundled = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "GamepadHost", "GKME.exe");
                return string.Equals(process.MainModule.FileName, bundled, StringComparison.OrdinalIgnoreCase);
            }
        } catch (System.ComponentModel.Win32Exception) { return false; }
          catch (InvalidOperationException) { return false; }
          catch (ArgumentException) { return false; }
    }

    public static int Open(int ownerId) {
        using (var parent = Process.GetProcessById(ownerId)) {
            var owner = parent.MainWindowHandle;
            if (owner == IntPtr.Zero) return 4;
            var bundledHost = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "GamepadHost", "GKME.exe");
            if (!File.Exists(bundledHost)) return 3;
            if (!GamepadConnections.PrepareDriver(bundledHost, new Owner(owner))) return 5;
            var window = RunningHost();
            Process started = null;
            try {
                if (window == IntPtr.Zero) {
                    var dir = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "GamepadHost");
                    var exe = Path.Combine(dir, "GKME.exe");
                    if (!File.Exists(exe)) return 3;
                    started = Process.Start(new ProcessStartInfo(exe) {
                        WorkingDirectory = dir, UseShellExecute = false, WindowStyle = ProcessWindowStyle.Hidden,
                    });
                    var timer = Stopwatch.StartNew();
                    while (window == IntPtr.Zero && timer.ElapsedMilliseconds < 20000 && !parent.HasExited) {
                        window = RunningHost();
                        if (window == IntPtr.Zero) Thread.Sleep(100);
                    }
                    if (window == IntPtr.Zero) return 4;
                }
                try { SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(window)); }
                catch (EntryPointNotFoundException) { }
                return ShowGamepad(owner, window, parent, started);
            } finally {
                if (started != null) {
                    // This instance belongs to this session, including a host that minimizes to its tray on close.
                    if (!started.HasExited) {
                        started.CloseMainWindow();
                        if (!started.WaitForExit(900)) started.Kill();
                    }
                    started.Dispose();
                }
            }
        }
    }

    static int ShowGamepad(IntPtr owner, IntPtr window, Process parent, Process started) {
        bool visible = IsWindowVisible(window), minimized = IsIconic(window);
        var originalParent = GetParent(window);
        var style = GetWindowLong(window, Style);
        Rect rect;
        if (!GetWindowRect(window, out rect)) return 4;
        using (var form = new Form()) using (var panel = new Panel()) using (var watch = new System.Windows.Forms.Timer()) {
            form.Text = "言易";
            form.FormBorderStyle = FormBorderStyle.None;
            form.StartPosition = FormStartPosition.Manual;
            form.Bounds = Screen.FromHandle(owner).Bounds;
            form.ShowInTaskbar = false;
            form.BackColor = Color.FromArgb(30,30,30);
            form.AutoScaleMode = AutoScaleMode.None;
            var bar = new FlowLayoutPanel {
                Dock=DockStyle.Top, AutoSize=true, WrapContents=false, Padding=new Padding(6,2,6,2),
                BackColor=Color.FromArgb(36,38,38)
            };
            var back = new Button { Text="‹  返回会话", AutoSize=true, FlatStyle=FlatStyle.Flat, ForeColor=Color.White };
            back.AccessibleName = "返回会话"; back.Click += (s,e) => form.Close();
            bar.Controls.Add(back);
            bar.Controls.Add(new Label { Text="言易  ·  手柄模式2", AutoSize=true, ForeColor=Color.White, Margin=new Padding(12,7,12,0) });
            var host = Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"GamepadHost","GKME.exe");
            var connections = new Button { Text="连接与驱动", AutoSize=true, FlatStyle=FlatStyle.Flat, ForeColor=Color.White };
            connections.Click += (s,e) => GamepadConnections.Show(form,host);
            bar.Controls.Add(connections);
            if (started == null && !UsesBundledHost(window)) {
                bar.Controls.Add(new Label {
                    Text = "当前使用已打开的 GKME。退出该主机后重开手柄模式2，即可使用本版言易内置主机。",
                    AutoSize = true, ForeColor = Color.White, Margin = new Padding(12,7,6,2)
                });
            }
            panel.Dock = DockStyle.Fill; form.Controls.Add(panel); form.Controls.Add(bar);
            bool attached = false;
            Action size = () => {
                if (attached) SetWindowPos(window,IntPtr.Zero,0,0,panel.ClientSize.Width,panel.ClientSize.Height,FrameChanged);
            };
            panel.Resize += (s,e) => size();
            int result = 0;
            form.Shown += (s,e) => {
                if (minimized) ShowWindow(window,9);
                SetWindowLong(window,Style,(style & ~(CaptionAndFrame | Popup)) | Child);
                SetParent(window,panel.Handle);
                attached = GetParent(window) == panel.Handle;
                if (!attached) { result=4; form.Close(); return; }
                size(); ShowWindow(window,5);
                watch.Interval=200; watch.Start();
            };
            watch.Tick += (s,e) => { if (parent.HasExited || !IsWindow(window) || !IsWindowVisible(window)) form.Close(); };
            form.FormClosing += (s,e) => {
                watch.Stop();
                if (!IsWindow(window)) return;
                ShowWindow(window,0);
                if (attached) SetParent(window,originalParent);
                attached=false;
                SetWindowLong(window,Style,style & ~0x10000000);
                SetWindowPos(window,IntPtr.Zero,rect.Left,rect.Top,rect.Right-rect.Left,rect.Bottom-rect.Top,FrameChanged);
                if (started == null && visible) ShowWindow(window,minimized ? 7 : 8);
            };
            using (var diagnostics = new GamepadDriverReply())
            using (var input = new GamepadText()) {
                if (!input.Available) bar.Controls.Add(new Label { Text="手机输入法快捷键被占用", AutoSize=true, ForeColor=Color.White });
                form.ShowDialog(new Owner(owner));
            }
            return result;
        }
    }
}
