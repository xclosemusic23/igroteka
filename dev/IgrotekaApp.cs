// Игротека — своё окно программы (WinForms + встроенный движок WebView2).
// Запускает мини-сервер tools\server.ps1 без окна браузера и показывает Игротеку в собственном окне.
// Собирается скриптом build-exe\build.ps1 встроенным в Windows компилятором (C# 5, .NET Framework 4.x).
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Net.Sockets;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

[assembly: System.Reflection.AssemblyTitle("Игротека")]
[assembly: System.Reflection.AssemblyProduct("Игротека")]
[assembly: System.Reflection.AssemblyDescription("Игротека — библиотека пройденных игр")]
[assembly: System.Reflection.AssemblyVersion("13.1.0.0")]
[assembly: System.Reflection.AssemblyFileVersion("13.1.0.0")]

namespace Igroteka
{
    static class Program
    {
        public const int Port = 17345;
        public static string Root;      // папка программы (где лежит Igroteka.exe)
        public static string AppData;   // %LOCALAPPDATA%\Igroteka — настройки окна и кэш движка

        [STAThread]
        static void Main(string[] args)
        {
            Root = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
            AppData = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Igroteka");
            try { Directory.CreateDirectory(AppData); } catch { }

            bool first;
            using (var mutex = new Mutex(true, "Local\\IgrotekaApp-13", out first))
            {
                var showEvent = new EventWaitHandle(false, EventResetMode.AutoReset, "Local\\IgrotekaApp-Show");
                if (!first)
                {
                    // Игротека уже запущена (может быть, свёрнута в трей) — просто показать её окно
                    showEvent.Set();
                    return;
                }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                var form = new MainForm(showEvent);
                Application.Run(form);
                GC.KeepAlive(mutex);
            }
        }

        public static bool ServerAlive()
        {
            try
            {
                using (var c = new TcpClient())
                {
                    var ar = c.BeginConnect("127.0.0.1", Port, null, null);
                    if (!ar.AsyncWaitHandle.WaitOne(300)) return false;
                    c.EndConnect(ar);
                    return true;
                }
            }
            catch { return false; }
        }

        public static void StartServer(bool withBrowserWindow)
        {
            string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "WindowsPowerShell\\v1.0\\powershell.exe");
            string script = Path.Combine(Root, "tools\\server.ps1");
            string a = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File \"" + script + "\"";
            if (!withBrowserWindow) a += " -NoWindow -OwnerPid " + Process.GetCurrentProcess().Id;
            var psi = new ProcessStartInfo(ps, a);
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.WorkingDirectory = Root;
            Process.Start(psi);
        }
    }

    class MainForm : Form
    {
        readonly EventWaitHandle showEvent;
        WebView2 web;
        NotifyIcon tray;
        bool exiting;
        bool fullScreen;
        FormWindowState stateBeforeFull;
        string placeFile;
        string trayHintFile;

        static readonly Color Bg = Color.FromArgb(18, 18, 22);

        public MainForm(EventWaitHandle showEvent)
        {
            this.showEvent = showEvent;
            placeFile = Path.Combine(Program.AppData, "window.txt");
            trayHintFile = Path.Combine(Program.AppData, "tray-hint.flag");

            Text = "Игротека";
            BackColor = Bg;
            MinimumSize = new Size(900, 600);
            StartPosition = FormStartPosition.Manual;
            KeyPreview = true;
            Icon appIcon = LoadIcon();
            if (appIcon != null) Icon = appIcon;
            RestorePlacement();

            web = new WebView2();
            web.Dock = DockStyle.Fill;
            web.DefaultBackgroundColor = Bg;
            Controls.Add(web);

            tray = new NotifyIcon();
            tray.Icon = appIcon ?? SystemIcons.Application;
            tray.Text = "Игротека";
            var menu = new ContextMenuStrip();
            var open = new ToolStripMenuItem("Открыть Игротеку");
            open.Font = new Font(open.Font, FontStyle.Bold);
            open.Click += delegate { ShowFromTray(); };
            var quit = new ToolStripMenuItem("Выход");
            quit.Click += delegate { exiting = true; Close(); };
            menu.Items.Add(open);
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add(quit);
            tray.ContextMenuStrip = menu;
            tray.DoubleClick += delegate { ShowFromTray(); };
            tray.BalloonTipClicked += delegate { ShowFromTray(); };
            tray.Visible = true;

            // второй запуск exe — показать это окно
            var t = new Thread(delegate ()
            {
                while (true)
                {
                    showEvent.WaitOne();
                    try { BeginInvoke(new Action(ShowFromTray)); } catch { return; }
                }
            });
            t.IsBackground = true;
            t.Start();

            Shown += async delegate { await StartAsync(); };
        }

        [DllImport("dwmapi.dll")]
        static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            // тёмная рамка окна в цветах Игротеки (Windows 10 20H1+ / Windows 11)
            try
            {
                int on = 1;
                if (DwmSetWindowAttribute(Handle, 20, ref on, 4) != 0) DwmSetWindowAttribute(Handle, 19, ref on, 4);
                int caption = 0x00161212;   // #121216 (COLORREF = 0x00BBGGRR)
                DwmSetWindowAttribute(Handle, 35, ref caption, 4);
                int text = 0x00CCD4D9;      // светлый текст заголовка
                DwmSetWindowAttribute(Handle, 36, ref text, 4);
                int border = 0x002A2A30;
                DwmSetWindowAttribute(Handle, 34, ref border, 4);
            }
            catch { }
        }

        Icon LoadIcon()
        {
            try { return Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }
            try { return new Icon(Path.Combine(Program.Root, "tools\\igroteka.ico")); } catch { }
            return null;
        }

        async Task StartAsync()
        {
            try
            {
                var opts = new CoreWebView2EnvironmentOptions(
                    "--autoplay-policy=no-user-gesture-required --disable-background-timer-throttling --disable-renderer-backgrounding --disable-features=CalculateNativeWinOcclusion");
                var env = await CoreWebView2Environment.CreateAsync(null, Path.Combine(Program.AppData, "WebView2"), opts);
                await web.EnsureCoreWebView2Async(env);
            }
            catch (Exception ex)
            {
                // движка WebView2 нет (очень старая Windows) — открыть по-старому, в окне Edge
                MessageBox.Show(this,
                    "Не удалось запустить встроенный движок окна (Microsoft Edge WebView2).\n\n" + ex.Message +
                    "\n\nИгротека откроется по-старому — в окне браузера Edge.\n" +
                    "Чтобы работало своё окно, установите «WebView2 Runtime» с сайта Microsoft.",
                    "Игротека", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                if (!Program.ServerAlive()) Program.StartServer(true);
                exiting = true; Close();
                return;
            }

            var core = web.CoreWebView2;
            core.Settings.IsStatusBarEnabled = false;
            core.Settings.IsZoomControlEnabled = true;
            core.Settings.AreDevToolsEnabled = File.Exists(Path.Combine(Program.Root, "debug.flag"));
            core.DocumentTitleChanged += delegate
            {
                string tt = core.DocumentTitle;
                Text = (string.IsNullOrEmpty(tt) || tt.StartsWith("localhost") || tt.StartsWith("127.0.0.1")) ? "Игротека" : tt;
            };
            // ссылки «в новом окне» (вики, гайды, магазины) — в обычный браузер Windows
            core.NewWindowRequested += delegate (object s, CoreWebView2NewWindowRequestedEventArgs e)
            {
                e.Handled = true;
                OpenExternal(e.Uri);
            };
            // уход со страницы Игротеки на внешний сайт — тоже в обычный браузер
            core.NavigationStarting += delegate (object s, CoreWebView2NavigationStartingEventArgs e)
            {
                Uri u;
                if (Uri.TryCreate(e.Uri, UriKind.Absolute, out u) && (u.Scheme == "http" || u.Scheme == "https") &&
                    !(u.Host == "localhost" || u.Host == "127.0.0.1"))
                {
                    e.Cancel = true;
                    OpenExternal(e.Uri);
                }
            };
            core.ContainsFullScreenElementChanged += delegate { SetFullScreen(core.ContainsFullScreenElement); };

            core.NavigateToString(LoadingPage());

            bool alive = await Task.Run(() => Program.ServerAlive());
            if (!alive)
            {
                try { Program.StartServer(false); }
                catch (Exception ex)
                {
                    MessageBox.Show(this, "Не удалось запустить сервер Игротеки:\n" + ex.Message, "Игротека", MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
                var sw = Stopwatch.StartNew();
                while (!alive && sw.Elapsed.TotalSeconds < 40)
                {
                    await Task.Delay(300);
                    alive = await Task.Run(() => Program.ServerAlive());
                }
            }
            if (!alive)
            {
                core.NavigateToString(ErrorPage());
                return;
            }
            await MigratePrefsFromEdge();
            web.Source = new Uri("http://localhost:" + Program.Port + "/");
        }

        // Один раз: настройки вида и звуков, которые жили в браузере Edge (до v13), переносятся в data\prefs.json
        async Task MigratePrefsFromEdge()
        {
            string prefs = Path.Combine(Program.Root, "data\\prefs.json");
            if (File.Exists(prefs) || !File.Exists(Path.Combine(Program.Root, "data\\igroteka.json"))) return;
            string a = "--app=http://localhost:" + Program.Port + "/prefs-export.html --window-size=420,160";
            bool started = false;
            foreach (string b in new[] { "msedge", "chrome" })
            {
                try { Process.Start(b, a); started = true; break; } catch { }
            }
            if (!started) return;
            var sw = Stopwatch.StartNew();
            while (!File.Exists(prefs) && sw.Elapsed.TotalSeconds < 12) await Task.Delay(250);
            Activate();
        }

        static void OpenExternal(string url)
        {
            Uri u;
            if (Uri.TryCreate(url, UriKind.Absolute, out u) && (u.Scheme == "http" || u.Scheme == "https"))
            {
                try { Process.Start(u.AbsoluteUri); } catch { }
            }
        }

        static string LoadingPage()
        {
            return "<!doctype html><html><head><meta charset='utf-8'><style>" +
                   "html,body{margin:0;height:100%;background:#121216;color:#d9d4cc;font:16px 'Segoe UI',sans-serif;display:flex;align-items:center;justify-content:center}" +
                   ".b{text-align:center}.t{font-size:30px;font-weight:600;letter-spacing:.5px;color:#f0a040;margin-bottom:12px}" +
                   ".d{width:180px;height:4px;background:#2a2a30;border-radius:2px;overflow:hidden;margin:16px auto 0}" +
                   ".d i{display:block;width:40%;height:100%;background:#f0a040;animation:m 1.1s ease-in-out infinite}" +
                   "@keyframes m{0%{transform:translateX(-100%)}100%{transform:translateX(250%)}}</style></head>" +
                   "<body><div class='b'><div class='t'>Игротека</div><div>загружаю полку…</div><div class='d'><i></i></div></div></body></html>";
        }

        static string ErrorPage()
        {
            return "<!doctype html><html><head><meta charset='utf-8'><style>" +
                   "html,body{margin:0;height:100%;background:#121216;color:#d9d4cc;font:16px 'Segoe UI',sans-serif;display:flex;align-items:center;justify-content:center}" +
                   ".b{max-width:560px;text-align:center;line-height:1.5}.t{font-size:24px;color:#f0a040;margin-bottom:10px}</style></head>" +
                   "<body><div class='b'><div class='t'>Сервер Игротеки не запустился</div>" +
                   "Закройте Игротеку (значок у часов → «Выход») и запустите Igroteka-debug.bat — там будет видна ошибка.</div></body></html>";
        }

        void SetFullScreen(bool on)
        {
            if (on == fullScreen) return;
            fullScreen = on;
            if (on)
            {
                stateBeforeFull = WindowState;
                WindowState = FormWindowState.Normal;
                FormBorderStyle = FormBorderStyle.None;
                WindowState = FormWindowState.Maximized;
            }
            else
            {
                FormBorderStyle = FormBorderStyle.Sizable;
                WindowState = stateBeforeFull;
            }
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            if (e.KeyCode == Keys.F11) { SetFullScreen(!fullScreen); e.Handled = true; }
            base.OnKeyDown(e);
        }

        void ShowFromTray()
        {
            if (!Visible) Show();
            if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal;
            Activate();
            BringToFront();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (!exiting && e.CloseReason == CloseReason.UserClosing)
            {
                // крестик — свернуть к часам; время игр продолжает считаться
                e.Cancel = true;
                SavePlacement();
                Hide();
                if (!File.Exists(trayHintFile))
                {
                    try { File.WriteAllText(trayHintFile, "1"); } catch { }
                    tray.ShowBalloonTip(5000, "Игротека здесь",
                        "Окно свернулось к часам — время игр продолжает считаться. Полностью закрыть: правой кнопкой по значку → «Выход».",
                        ToolTipIcon.Info);
                }
                return;
            }
            SavePlacement();
            tray.Visible = false;
            tray.Dispose();
            base.OnFormClosing(e);
        }

        void SavePlacement()
        {
            try
            {
                if (fullScreen) return;
                Rectangle r = WindowState == FormWindowState.Normal ? Bounds : RestoreBounds;
                File.WriteAllText(placeFile, r.X + "," + r.Y + "," + r.Width + "," + r.Height + "," + (WindowState == FormWindowState.Maximized ? 1 : 0));
            }
            catch { }
        }

        void RestorePlacement()
        {
            Rectangle wa = Screen.PrimaryScreen.WorkingArea;
            Size = new Size(Math.Min(1400, wa.Width - 40), Math.Min(900, wa.Height - 40));
            Location = new Point(wa.X + (wa.Width - Width) / 2, wa.Y + (wa.Height - Height) / 2);
            try
            {
                if (!File.Exists(placeFile)) return;
                string[] p = File.ReadAllText(placeFile).Trim().Split(',');
                var r = new Rectangle(int.Parse(p[0]), int.Parse(p[1]), int.Parse(p[2]), int.Parse(p[3]));
                // v17.9.2: окно годится, только если полоса заголовка видна на каком-то экране — иначе его не за что ухватить
                bool onScreen = false;
                foreach (Screen s in Screen.AllScreens)
                {
                    Rectangle w = s.WorkingArea;
                    int ty = r.Y + 12, tx = r.X + r.Width / 2;
                    if (ty >= w.Top && ty < w.Bottom - 8 && tx >= w.Left && tx < w.Right) onScreen = true;
                }
                if (onScreen && r.Width >= 600 && r.Height >= 400) { Bounds = r; }
                if (p.Length > 4 && p[4] == "1") WindowState = FormWindowState.Maximized;
            }
            catch { }
        }
    }
}
