using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using System.Collections.Generic;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;

// Connects only to the parent session's ephemeral loopback listener.
class AttendedHost {
    static TcpClient channel;
    static TextReader commands=Console.In;
    static TextWriter responses=Console.Out;
    [DllImport("user32.dll")] static extern void keybd_event(byte key,byte scan,uint flags,UIntPtr extra);
    static readonly HashSet<int> heldKeys=new HashSet<int>();
    static readonly HashSet<int> heldMouse=new HashSet<int>();
    static int VirtualKey(int hid) {
        if(hid>=4 && hid<=29)return 65+hid-4;
        if(hid>=30 && hid<=38)return 49+hid-30;
        if(hid>=58 && hid<=69)return 112+hid-58;
        int[] common={48,13,27,8,9,32,189,187,219,221,220,220,186,222,192,188,190,191,20};
        if(hid>=39 && hid<=57)return common[hid-39];
        int[] nav={44,145,19,45,36,33,46,35,34,39,37,40,38};
        if(hid>=70 && hid<=82)return nav[hid-70];
        int[] keypad={144,111,106,109,107,13,97,98,99,100,101,102,103,104,105,96,110};
        if(hid>=83 && hid<=99)return keypad[hid-83];
        int[] modifiers={162,160,164,91,163,161,165,92};
        return hid>=224 && hid<=231 ? modifiers[hid-224] : 0;
    }
    static void Key(int hid,bool down) {
        int vk=VirtualKey(hid);
        if(vk==0 || !(down?heldKeys.Add(hid):heldKeys.Remove(hid)))return;
        uint extended=(hid>=73 && hid<=82)||hid==84||hid==88||hid==228||hid==230?1u:0u;
        keybd_event((byte)vk,0,extended|(down?0u:2u),UIntPtr.Zero);
    }
    static void Mouse(int bit,bool down) {
        if(bit<0 || bit>4 || !(down?heldMouse.Add(bit):heldMouse.Remove(bit)))return;
        uint[] flags=down?new uint[]{2,8,32,128,128}:new uint[]{4,16,64,256,256};
        mouse_event(flags[bit],0,0,bit>=3?(uint)(bit-2):0,UIntPtr.Zero);
    }
    static void ReleaseInput() {
        foreach(int hid in new List<int>(heldKeys))Key(hid,false);
        foreach(int bit in new List<int>(heldMouse))Mouse(bit,false);
    }
    static bool DispatchInput(string line) {
        lock(heldKeys) {
            // Pause remote input while the local operator adjusts authorization.
            if(localPanel) return true;
            return active && HandleInput(line);
        }
    }
    static bool HandleInput(string line) {
        if(line=="release-input"){ReleaseInput();return true;}
        if(line.StartsWith("text ") && line.Length<=2740) return YanYiText.FromBase64(line.Substring(5));
        string[] p=line.Split(' ');
        if(p.Length==4 && p[0]=="pointer") {
            int x,y,mask;
            if(!Int32.TryParse(p[1],out x)||!Int32.TryParse(p[2],out y)||!Int32.TryParse(p[3],out mask)||
                x<0||x>10000||y<0||y>10000||mask<0||mask>127)return false;
            Point at=Pixel(Screen.PrimaryScreen.Bounds,p[1],p[2]);
            if(!SetCursorPos(at.X,at.Y))return false;
            Mouse(0,(mask&1)!=0);Mouse(2,(mask&2)!=0);Mouse(1,(mask&4)!=0);
            if((mask&8)!=0)mouse_event(2048,0,0,120,UIntPtr.Zero);
            if((mask&16)!=0)mouse_event(2048,0,0,unchecked((uint)-120),UIntPtr.Zero);
            return true;
        }
        if(p.Length==3 && (p[0]=="key" || p[0]=="mb")){
            int code;if(!Int32.TryParse(p[1],out code)||(p[2]!="1" && p[2]!="0"))return false;
            if(p[0]=="key")Key(code,p[2]=="1");else Mouse(code,p[2]=="1");
            return true;
        }
        if(p.Length!=5 || p[0]!="move")return false;
        int[] a=new int[4];for(int i=0;i<4;i++)if(!Int32.TryParse(p[i+1],out a[i])||Math.Abs(a[i])>2000)return false;
        if(a[0]!=0||a[1]!=0)mouse_event(1,(uint)a[0],(uint)a[1],0,UIntPtr.Zero);
        if(a[2]!=0)mouse_event(2048,0,0,(uint)(120*a[2]),UIntPtr.Zero);
        if(a[3]!=0)mouse_event(4096,0,0,(uint)(120*a[3]),UIntPtr.Zero);
        return true;
    }
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    static volatile bool active, localPanel;
    static bool visible;
    static long heartbeat;
    static volatile int previewFps=30, previewEdge=960, previewQuality=62;
    static readonly AutoResetEvent captureRequest=new AutoResetEvent(false);
    static string latestFrame="";
    static long frameAt;
    static readonly Stopwatch captureClock=Stopwatch.StartNew();
    static Point Pixel(Rectangle bounds, string x, string y) {
        int a = Int32.Parse(x), b = Int32.Parse(y);
        if (a < 0 || a > 10000 || b < 0 || b > 10000) throw new ArgumentException();
        return new Point(bounds.Left + (int)((bounds.Width - 1) * a / 10000L),
                         bounds.Top + (int)((bounds.Height - 1) * b / 10000L));
    }
    sealed class ScreenEncoder : IDisposable {
        [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr window);
        [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr window, IntPtr dc);
        [DllImport("gdi32.dll")] static extern int SetStretchBltMode(IntPtr dc, int mode);
        [DllImport("gdi32.dll")] static extern bool SetBrushOrgEx(IntPtr dc, int x, int y, IntPtr old);
        [DllImport("gdi32.dll")] static extern bool StretchBlt(IntPtr dst,int x,int y,int w,int h,IntPtr src,int sx,int sy,int sw,int sh,uint rop);
        Bitmap raw,small;
        Graphics source,target;
        readonly MemoryStream bytes=new MemoryStream(128*1024);
        readonly ImageCodecInfo jpeg=Array.Find(ImageCodecInfo.GetImageEncoders(),c=>c.MimeType=="image/jpeg");
        bool CaptureScaled(Rectangle bounds, int w, int h, int quality) {
            IntPtr desktop = GetDC(IntPtr.Zero);
            if (desktop == IntPtr.Zero) return false;
            try {
                IntPtr dst = target.GetHdc();
                try {
                    SetStretchBltMode(dst, quality >= 65 ? 4 : 3);
                    if (quality >= 65) SetBrushOrgEx(dst, 0, 0, IntPtr.Zero);
                    return StretchBlt(dst, 0, 0, w, h, desktop, bounds.X, bounds.Y, bounds.Width, bounds.Height, 0x40CC0020);
                } finally { target.ReleaseHdc(dst); }
            } finally { ReleaseDC(IntPtr.Zero, desktop); }
        }
        public Bitmap Capture(Rectangle bounds,int edge,int quality,bool even) {
            double scale=Math.Min(1,edge/(double)Math.Max(bounds.Width,bounds.Height));
            int w=Math.Max(1,(int)(bounds.Width*scale)),h=Math.Max(1,(int)(bounds.Height*scale));
            if(even) {w=Math.Max(2,w&~1);h=Math.Max(2,h&~1);}
            if(small==null || small.Width!=w || small.Height!=h) {
                if(target!=null)target.Dispose();if(small!=null)small.Dispose();
                small=new Bitmap(w,h);target=Graphics.FromImage(small);
                target.InterpolationMode=System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
            }
            if (w == bounds.Width && h == bounds.Height) {
                target.CopyFromScreen(bounds.Location, Point.Empty, bounds.Size);
            } else if (!CaptureScaled(bounds, w, h, quality)) {
                if (raw == null || raw.Size != bounds.Size) {
                    if (source != null) source.Dispose();
                    if (raw != null) raw.Dispose();
                    raw = new Bitmap(bounds.Width, bounds.Height);
                    source = Graphics.FromImage(raw);
                }
                source.CopyFromScreen(bounds.Location,Point.Empty,bounds.Size);
                target.DrawImage(raw,new Rectangle(0,0,w,h));
            }
            return small;
        }
        public string Encode(Rectangle bounds,int edge,int quality) {
            Capture(bounds,edge,quality,false);
            // Tight JPEG has a 22-bit length field. Stay within the peer's 3 MB frame limit.
            for (;;) {
                bytes.SetLength(0);
                bytes.Position=0;
                using(EncoderParameters parameters=new EncoderParameters(1)) {
                    parameters.Param[0]=new EncoderParameter(System.Drawing.Imaging.Encoder.Quality,(long)quality);
                    small.Save(bytes,jpeg,parameters);
                }
                if (bytes.Length<=3000000) break;
                if (quality<=20) return "";
                quality-=12;
            }
            return Convert.ToBase64String(bytes.GetBuffer(),0,(int)bytes.Length);
        }
        public void Dispose() {
            if(source!=null)source.Dispose();if(target!=null)target.Dispose();
            if(raw!=null)raw.Dispose();if(small!=null)small.Dispose();bytes.Dispose();
        }
    }
    [DllImport("AvcEncoder.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    static extern IntPtr avc_open(int w,int h,int fps,int bitrate,StringBuilder name,int chars);
    [DllImport("AvcEncoder.dll")] static extern void avc_set_rate(IntPtr encoder,int fps,int bitrate);
    [DllImport("AvcEncoder.dll")] static extern int avc_encode(IntPtr encoder,IntPtr pixels,int stride,[Out] byte[] output,int capacity);
    [DllImport("AvcEncoder.dll")] static extern void avc_close(IntPtr encoder);
    static readonly object videoLock=new object();
    static int videoGeneration, credits;
    static bool videoRunning;
    static void VideoCommand(string cmd) {
        lock(videoLock) {
            if(cmd=="avc-stop") { videoGeneration++; videoRunning=false; credits=0; }
            else if(cmd=="avc-credit") { if(videoRunning && credits<2)credits++; }
            else if(!videoRunning) {
                int gen=++videoGeneration; videoRunning=true; credits=2;
                new Thread(()=>VideoLoop(gen)){IsBackground=true}.Start();
            }
            Monitor.PulseAll(videoLock);
        }
    }
    // Stdout is a dedicated binary pipe. The authenticated control connection stays responsive.
    static readonly object outputLock=new object();
    static void VideoLoop(int generation) {
        IntPtr encoder=IntPtr.Zero;
        try {
            using(var capture=new ScreenEncoder()) {
                Stream output=Console.OpenStandardOutput();
                byte[] encoded=new byte[2000000], label=null;
                int width=0,height=0,speed=0,quality=0,empty=0;
                double next=0;
                while(active) {
                    lock(videoLock) {
                        while(active && generation==videoGeneration && credits==0)Monitor.Wait(videoLock,250);
                        if(!active || generation!=videoGeneration)return;
                    }
                    int fps=Math.Min(previewFps,120),q=previewQuality;
                    // Carry fractional milliseconds forward. Reset missed deadlines
                    // after stalls so old frames never trigger a burst of captures.
                    double now=captureClock.Elapsed.TotalMilliseconds;
                    if(speed!=fps || now-next>1000.0/fps)next=now;
                    int delay=(int)Math.Ceiling(next-now);
                    if(delay>0)Thread.Sleep(delay);
                    next+=1000.0/fps;
                    var bitmap=capture.Capture(Screen.PrimaryScreen.Bounds,previewEdge,q,true);
                    int bitrate=(int)Math.Max(450000,Math.Min(65000000,(long)bitmap.Width*bitmap.Height*fps*q/350));
                    if(bitmap.Width!=width || bitmap.Height!=height || quality!=q) {
                        if(encoder!=IntPtr.Zero){avc_close(encoder);encoder=IntPtr.Zero;}
                        width=bitmap.Width;height=bitmap.Height;speed=fps;quality=q;empty=0;
                        var name=new StringBuilder(120);
                        encoder=avc_open(width,height,fps,bitrate,name,name.Capacity);
                        if(encoder==IntPtr.Zero)throw new IOException("Hardware encoder unavailable");
                        label=Encoding.UTF8.GetBytes(name.ToString());
                        if(label.Length>240)label=Encoding.UTF8.GetBytes("Hardware MFT");
                        next=captureClock.Elapsed.TotalMilliseconds+1000.0/fps;
                    } else if(speed!=fps) {
                        avc_set_rate(encoder,fps,bitrate);
                        speed=fps;
                    }
                    var pixels=bitmap.LockBits(new Rectangle(0,0,width,height),ImageLockMode.ReadOnly,PixelFormat.Format32bppArgb);
                    int n;
                    try { n=avc_encode(encoder,pixels.Scan0,pixels.Stride,encoded,encoded.Length); }
                    finally { bitmap.UnlockBits(pixels); }
                    if(n<0 || (n==0 && ++empty>fps*2))throw new IOException("No encoder output");
                    if(n==0)continue;
                    empty=0;
                    int total=9+label.Length+n;
                    byte[] header={(byte)(total>>24),(byte)(total>>16),(byte)(total>>8),(byte)total,
                        89,65,86,49,(byte)(width>>8),(byte)width,(byte)(height>>8),(byte)height,(byte)label.Length};
                    lock(outputLock) {
                        lock(videoLock) {if(!active || generation!=videoGeneration)return; credits--;}
                        output.Write(header,0,header.Length);output.Write(label,0,label.Length);
                        output.Write(encoded,0,n);output.Flush();
                    }
                }
            }
        } catch(Exception) {
            lock(outputLock) {
                lock(videoLock) { if(generation!=videoGeneration)return;videoRunning=false; }
                try {var s=Console.OpenStandardOutput();s.Write(new byte[4],0,4);s.Flush();}catch(IOException){}
            }
        } finally { if(encoder!=IntPtr.Zero)avc_close(encoder); }
    }
    static void CaptureLoop() {
        using(ScreenEncoder encoder=new ScreenEncoder()) {
            long previous=0;
            while(active) {
                if(!captureRequest.WaitOne(500))continue;
                if(!active)break;
                int wait=(int)(1000/previewFps-(captureClock.ElapsedMilliseconds-previous));
                if(wait>0)Thread.Sleep(wait);
                if(!active)break;
                previous=captureClock.ElapsedMilliseconds;
                try {
                    string frame=encoder.Encode(Screen.PrimaryScreen.Bounds,previewEdge,previewQuality);
                    Interlocked.Exchange(ref frameAt,captureClock.ElapsedMilliseconds);
                    Interlocked.Exchange(ref latestFrame,frame);
                } catch(Exception) { Interlocked.Exchange(ref latestFrame,""); }
            }
        }
    }
    static bool ConfigurePreview(string line) {
        string[] p=line.Split(' ');int f,e,q;
        if(p.Length!=4 || p[0]!="preview" || !Int32.TryParse(p[1],out f) || !Int32.TryParse(p[2],out e) || !Int32.TryParse(p[3],out q))return false;
        if(f<1 || f>240 || e<480 || e>3840 || q<35 || q>92)return false;
        previewFps=f;previewEdge=e;previewQuality=q;return true;
    }
    static string Frame() {
        string frame=Interlocked.Exchange(ref latestFrame,"");
        if(captureClock.ElapsedMilliseconds-Interlocked.Read(ref frameAt)>500)frame="";
        captureRequest.Set();
        return frame;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct GuiThreadInfo {
        public int size, flags;
        public IntPtr active, focus, capture, menu, move, caret;
        public int left, top, right, bottom;
    }
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint thread, ref GuiThreadInfo info);
    static string lastEdit = "";
    static int checkingFocus, focusChanged;
    static void InspectFocus() {
        try {
            var state = new GuiThreadInfo(); state.size = Marshal.SizeOf(state);
            string identity = GetGUIThreadInfo(0,ref state) && state.caret != IntPtr.Zero ? "caret:" + state.caret : "";
            try {
                var element = System.Windows.Automation.AutomationElement.FocusedElement;
                object value;
                if (element != null && element.Current.IsEnabled) {
                    bool editable = element.TryGetCurrentPattern(System.Windows.Automation.ValuePattern.Pattern, out value)
                        ? !((System.Windows.Automation.ValuePattern)value).Current.IsReadOnly
                        : element.Current.ControlType == System.Windows.Automation.ControlType.Edit;
                    if (editable) identity = "edit:" + String.Join(".", element.GetRuntimeId());
                }
            } catch (Exception) { /* Native caret is available for legacy controls. */ }
            if (identity.Length > 0 && identity != lastEdit) Interlocked.Exchange(ref focusChanged,1);
            lastEdit = identity;
        } catch (Exception) { lastEdit = ""; } finally { Interlocked.Exchange(ref checkingFocus,0); }
    }
    static bool NewCaret() {
        if (Interlocked.CompareExchange(ref checkingFocus,1,0) == 0)
            ThreadPool.QueueUserWorkItem(_ => InspectFocus());
        return Interlocked.Exchange(ref focusChanged,0) != 0;
    }
    static void Listen(Form banner) {
        try {
            responses.WriteLine("ready"); responses.Flush();
            string line;
            while(active && (line=commands.ReadLine())!=null) {
                Interlocked.Exchange(ref heartbeat, DateTime.UtcNow.Ticks);
                Rectangle bounds=Screen.PrimaryScreen.Bounds;
                string reply="ok";
                if(line=="frame" && visible) reply=Frame();
                else if(visible && channel!=null && (line=="avc-start" || line=="avc-credit" || line=="avc-stop"))VideoCommand(line);
                else if(ConfigurePreview(line)) { }
                else if(line=="focus-ping") reply=NewCaret() ? "editable" : "ok";
                else if(line=="ping" || DispatchInput(line)) { }
                else {
                    string[] p=line.Split(' ');
                    if(p.Length!=5 || p[0]!="gesture") break;
                    Point a=Pixel(bounds,p[1],p[2]), b=Pixel(bounds,p[3],p[4]);
                    if(!active || !SetCursorPos(a.X,a.Y)) break;
                    mouse_event(2,0,0,0,UIntPtr.Zero);
                    try {
                        if(a!=b) for(int i=1;i<=12 && active;i++) {
                            SetCursorPos(a.X+(b.X-a.X)*i/12,a.Y+(b.Y-a.Y)*i/12);
                            Thread.Sleep(16);
                        }
                    } finally { mouse_event(4,0,0,0,UIntPtr.Zero); }
                }
                if (!active) break;
                responses.WriteLine(reply); responses.Flush();
            }
        } catch(Exception) { }
        finally { lock(heldKeys){active=false;ReleaseInput();} try { banner.BeginInvoke((Action)banner.Close); } catch(Exception) {} }
    }
    [STAThread] static void Main(string[] args) {
        if((args.Length!=1 && args.Length!=3) || (args[0]!="screen" && args[0]!="blind")) return;
        if(args.Length==3) {
            int port;
            if(!Int32.TryParse(args[1],out port)||port<1||port>65535||args[2].Length!=44)return;
            try {
                channel=new TcpClient();channel.NoDelay=true;
                channel.Connect(IPAddress.Loopback,port);
                commands=new StreamReader(channel.GetStream(),new UTF8Encoding(false));
                responses=new StreamWriter(channel.GetStream(),new UTF8Encoding(false));
                responses.WriteLine(args[2]);responses.Flush();
            }catch(Exception){return;}
        }
        visible=args[0]=="screen";
        SetProcessDPIAware();
        Application.EnableVisualStyles();
        using(Form banner=new Form()) using(Button stop=new Button()) using(System.Windows.Forms.Timer timer=new System.Windows.Forms.Timer()) {
            banner.Text="言易 · "+(visible?"正在共享屏幕与操作":"仅共享操作");
            banner.TopMost=true; banner.ShowInTaskbar=false;
            banner.FormBorderStyle=FormBorderStyle.None; banner.StartPosition=FormStartPosition.Manual;
            banner.BackColor=Color.FromArgb(22,34,49);
            string mode=Environment.GetEnvironmentVariable("YANYI_CONNECTION");
            bool remembered=mode=="remember", canChange=remembered || mode=="ask";
            float scale;
            using(var g=banner.CreateGraphics()) scale=g.DpiX/96f;
            Func<int,int> px=n=>(int)Math.Round(n*scale);
            var toggle=new Button { AccessibleName="展开言易远程协助", TabStop=false };
            var permission=new Button { Enabled=canChange };
            var status=new Label { Text=visible ? "言易 · 屏幕共享中" : "言易 · 仅操作", ForeColor=Color.White, TextAlign=ContentAlignment.MiddleLeft };
            var hint=new Label { Text="已暂停远程操作，收起后恢复", ForeColor=Color.LightSteelBlue };
            var tip=new ToolTip();
            banner.Font=new Font("Microsoft YaHei UI",9f);
            foreach(Button b in new[]{toggle,permission,stop}) {
                b.FlatStyle=FlatStyle.Flat; b.FlatAppearance.BorderSize=0;
                b.ForeColor=Color.White; b.BackColor=Color.FromArgb(40,62,84);
                b.Cursor=Cursors.Hand;
                banner.Controls.Add(b);
            }
            banner.Controls.Add(status); banner.Controls.Add(hint);
            toggle.BackColor=Color.FromArgb(0,117,119);
            toggle.Paint+=(sender,e)=>{
                if(localPanel)return;
                var g=e.Graphics;
                using(var pen=new Pen(Color.White,px(2))) {
                    g.DrawRectangle(pen,px(8),px(9),px(23),px(16));
                    g.DrawLine(pen,px(20),px(25),px(20),px(30));
                    g.DrawLine(pen,px(14),px(30),px(26),px(30));
                }
                g.FillEllipse(Brushes.LimeGreen,px(26),px(5),px(9),px(9));
            };
            stop.Text="断开 (F12)";
            stop.BackColor=Color.FromArgb(164,53,63);
            stop.Click+=(s,e)=>banner.Close();
            status.SetBounds(px(12),px(6),px(178),px(28));
            hint.SetBounds(px(12),px(37),px(222),px(24));
            permission.SetBounds(px(10),px(66),px(112),px(34));
            stop.SetBounds(px(128),px(66),px(102),px(34));
            Action dock=()=>{
                Rectangle work=Screen.PrimaryScreen.WorkingArea;
                banner.Location=new Point(work.Right-banner.Width,work.Bottom-banner.Height);
            };
            Action layout=()=>{
                banner.SuspendLayout();
                banner.ClientSize=localPanel ? new Size(px(240),px(110)) : new Size(px(40),px(40));
                toggle.SetBounds(localPanel?px(192):0,0,px(localPanel?48:40),px(40));
                toggle.Text=localPanel?"收起":"";
                toggle.AccessibleName=localPanel?"收起言易远程协助":"展开言易远程协助";
                tip.SetToolTip(toggle,localPanel?"收起并恢复操作":status.Text+" · F12 断开");
                permission.Text=remembered?"持续连接":"单次连接";
                tip.SetToolTip(permission,canChange?"点击切换此设备下次连接是否需要确认":"一次性邀请仅在本次有效");
                status.Visible=hint.Visible=permission.Visible=stop.Visible=localPanel;
                banner.ResumeLayout();
                dock();
                toggle.Invalidate();
            };
            toggle.Click+=(s,e)=>{
                lock(heldKeys) {
                    localPanel=!localPanel;
                    if(localPanel)ReleaseInput();
                }
                layout();
            };
            permission.Click+=(s,e)=>{
                if(!localPanel || !canChange || !permission.Enabled)return;
                permission.Enabled=false;
                Console.Error.WriteLine(remembered?"forget":"remember");
                Console.Error.Flush();
                new Thread(()=>{
                    try {
                        if(Console.ReadLine()!="saved")return;
                        banner.BeginInvoke((Action)(()=>{
                            remembered=!remembered;
                            permission.Enabled=true;
                            layout();
                        }));
                    } catch(Exception) {}
                }){IsBackground=true}.Start();
            };
            layout();
            banner.FormClosing+=(s,e)=>{lock(heldKeys){active=false;ReleaseInput();}};
            heartbeat=DateTime.UtcNow.Ticks;
            Microsoft.Win32.SystemEvents.SessionSwitch+=(s,e)=>{
                if(e.Reason==Microsoft.Win32.SessionSwitchReason.SessionLock && active) banner.BeginInvoke((Action)banner.Close);
            };
            timer.Interval=100; timer.Tick+=(s,e)=>{
                var work=Screen.PrimaryScreen.WorkingArea;
                if(banner.Right!=work.Right || banner.Bottom!=work.Bottom)dock();
                if(GetAsyncKeyState(0x7B)<0 || DateTime.UtcNow.Ticks-Interlocked.Read(ref heartbeat)>TimeSpan.FromSeconds(12).Ticks) banner.Close();
            };
            banner.Shown+=(s,e)=>{
                dock();active=true;timer.Start();
                if(visible)new Thread(CaptureLoop){IsBackground=true,Priority=ThreadPriority.BelowNormal}.Start();
                new Thread(()=>Listen(banner)){IsBackground=true}.Start();
            };
            Application.Run(banner);
        }
        if(channel!=null)channel.Close();
    }
}
