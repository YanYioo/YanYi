using System;
using System.IO;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

class GkmeEditor {
    sealed class EditorForm : Form {
        private System.Drawing.Rectangle savedBounds;
        private FormWindowState previousState;
        private bool immersive;
        protected override bool ShowWithoutActivation { get { return true; } }
        public EditorForm() {
            StartPosition = FormStartPosition.Manual;
            var area = Screen.FromPoint(Cursor.Position).WorkingArea;
            var width = Math.Min(area.Width, Math.Max(640, area.Width * 3 / 5));
            var height = Math.Min(area.Height, Math.Max(420, area.Height * 3 / 4));
            MinimumSize = new System.Drawing.Size(Math.Min(420, area.Width), Math.Min(280, area.Height));
            Bounds = new System.Drawing.Rectangle(area.Right-width,area.Top+(area.Height-height)/2,width,height);
        }

        public void SetImmersive(bool value) {
            if (immersive == value) return;
            immersive = value;
            if (value) {
                var monitor = Screen.FromControl(this);
                previousState = WindowState;
                savedBounds = previousState == FormWindowState.Normal ? Bounds : RestoreBounds;
                WindowState = FormWindowState.Normal;
                FormBorderStyle = FormBorderStyle.None;
                Bounds = monitor.Bounds;
            } else {
                FormBorderStyle = FormBorderStyle.Sizable;
                Bounds = savedBounds;
                WindowState = previousState;
            }
        }
    }
    static void Report(Exception error) {
        try {
            var folder=Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"logs");
            Directory.CreateDirectory(folder);
            File.AppendAllText(Path.Combine(folder,"gkme.log"),DateTime.Now.ToString("o")+Environment.NewLine+error+Environment.NewLine);
        } catch { }
    }
    [STAThread] static int Main(string[] args) {
        int ownerId;
        if (args.Length == 2 && args[0] == "--native-gamepad" && int.TryParse(args[1], out ownerId)) {
            try { return NativeGamepad.Open(ownerId); }
            catch (Exception error) { Report(error); return 4; }
        }
        Uri url;
        if(args.Length!=1 || !Uri.TryCreate(args[0],UriKind.Absolute,out url) ||
           url.Scheme!="http" || url.Host!="127.0.0.1" || url.Port!=39276)return 2;
        Application.EnableVisualStyles();
        using(var form=new EditorForm()) using(var web=new WebView2()) {
            form.Text="言易 · 远程协助与 GKME";
            web.Dock=DockStyle.Fill;form.Controls.Add(web);
            int result=0;
            form.Shown+=async (s,e)=>{
                try {
                    var profile=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"YanYiStandalone","GKME");
                    await web.EnsureCoreWebView2Async(await CoreWebView2Environment.CreateAsync(null,profile));
                    web.CoreWebView2.NewWindowRequested+=(o,a)=>a.Handled=true;
                    web.CoreWebView2.NavigationStarting+=(o,a)=>{if(a.Uri!=url.AbsoluteUri)a.Cancel=true;};
                    web.CoreWebView2.WebMessageReceived+=(o,a)=>{
                        if(a.Source!=url.AbsoluteUri)return;
                        try {
                            switch(a.TryGetWebMessageAsString()) {
                                case "return-to-yanyi": form.Close(); break;
                                case "enter-fullscreen": form.SetImmersive(true); break;
                                case "exit-fullscreen": form.SetImmersive(false); break;
                            }
                        } catch(ArgumentException) { }
                    };
                    web.Source=url;
                } catch(Exception error) {
                    result=1;
                    Report(error);
                    web.Visible=false;
                    var message=new TextBox { Multiline=true, ReadOnly=true, Dock=DockStyle.Fill,
                        Text="GKME 界面启动失败，请返回言易后重试。"+Environment.NewLine+error.Message,
                        ScrollBars=ScrollBars.Vertical };
                    form.Controls.Add(message);message.BringToFront();
                    var back=new Button {Text="返回言易",Dock=DockStyle.Bottom,Height=48};
                    back.Click+=(o,a)=>form.Close();form.Controls.Add(back);back.BringToFront();
                }
            };
            Application.Run(form);
            return result;
        }
    }
}
