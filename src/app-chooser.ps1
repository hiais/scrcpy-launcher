param([string]$AutoPick = '', [switch]$RefreshCache, [switch]$DryRun, [int]$OverlayWatch = 0, [long]$OverlayTicks = 0, [switch]$StartHidden)

$ErrorActionPreference = 'SilentlyContinue'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# C# 类型首次编译到本地缓存（按源码哈希命名），后续冷启动直接 Add-Type -Path 加载，省去每次都走 csc 编译
function Add-CachedTypeDefinition {
    param([string]$Source, [string[]]$References, [string]$CacheTag)
    $isElevated = $false
    try {
        $wp = New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())
        $isElevated = $wp.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {}
    if ($isElevated) {
        Add-Type -TypeDefinition $Source -ReferencedAssemblies $References -ErrorAction Stop
        return
    }
    $cacheDir = Join-Path $env:LOCALAPPDATA 'scrcpy-launcher\cache'
    if (-not (Test-Path -LiteralPath $cacheDir)) {
        New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null
    }
    $sha = [System.Security.Cryptography.SHA1]::Create()
    try {
        $keyText = $Source + '|' + ($References -join ',') + '|' + $PSVersionTable.PSVersion.ToString()
        $hash = ([BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($keyText)))).Replace('-', '').Substring(0, 12).ToLower()
    } finally {
        $sha.Dispose()
    }
    $dllPath = Join-Path $cacheDir ($CacheTag + '-' + $hash + '.dll')
    if (-not (Test-Path -LiteralPath $dllPath)) {
        $tmpPath = Join-Path $cacheDir ($CacheTag + '-' + $hash + '-' + $PID + '.dll')
        try {
            Add-Type -TypeDefinition $Source -ReferencedAssemblies $References -OutputAssembly $tmpPath -OutputType Library -ErrorAction Stop
            Move-Item -LiteralPath $tmpPath -Destination $dllPath -Force -ErrorAction Stop
        } catch {
            if (Test-Path -LiteralPath $tmpPath) { Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $dllPath) {
                Add-Type -Path $dllPath -ErrorAction Stop
                return
            }
            Add-Type -TypeDefinition $Source -ReferencedAssemblies $References -ErrorAction Stop
            return
        }
    }
    try {
        Add-Type -Path $dllPath -ErrorAction Stop
    } catch {
        Remove-Item -LiteralPath $dllPath -Force -ErrorAction SilentlyContinue
        Add-Type -TypeDefinition $Source -ReferencedAssemblies $References -ErrorAction Stop
        return
    }
    $stablePattern = '^' + [regex]::Escape($CacheTag) + '-[0-9a-f]{12}\.dll$'
    Get-ChildItem -LiteralPath $cacheDir -Filter ($CacheTag + '-*.dll') -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -ne $dllPath -and $_.Name -match $stablePattern } |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

# 给 PowerShell 宿主进程设置独立 AppUserModelID，否则任务栏按钮会沿用 powershell.exe 的蓝色图标
$uiCoreTypeSource = @"
using System;
using System.Runtime.InteropServices;
[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
public static class AppIdentity {
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    public static extern void SetCurrentProcessExplicitAppUserModelID(string appId);
}
public static class NativeCue {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);
    [DllImport("user32.dll")]
    public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
    [StructLayout(LayoutKind.Sequential)]
    private struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    private struct POINT { public int X; public int Y; }
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] private static extern bool ClientToScreen(IntPtr hWnd, ref POINT lpPoint);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out POINT lpPoint);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
    [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(POINT point);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr hWnd, uint gaFlags);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] private static extern IntPtr GetWindowLongPtr64(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] private static extern IntPtr SetWindowLongPtr64(IntPtr hWnd, int nIndex, IntPtr dwNewLong);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong32(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongW")] private static extern int SetWindowLong32(IntPtr hWnd, int nIndex, int dwNewLong);
    [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hWnd);

    public static void ShowAndActivate(IntPtr hWnd) {
        if (hWnd == IntPtr.Zero) return;
        ShowWindow(hWnd, 9);
        SetForegroundWindow(hWnd);
    }

    public static bool TrySetDwmColor(IntPtr hWnd, int attr, int colorRef) {
        try {
            int v = colorRef;
            return DwmSetWindowAttribute(hWnd, attr, ref v, 4) == 0;
        } catch { return false; }
    }

    public static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
    public static readonly IntPtr HWND_NOTOPMOST = new IntPtr(-2);

    public static int[] GetWindowRectArr(IntPtr hWnd) {
        RECT r;
        if (!GetWindowRect(hWnd, out r)) return null;
        return new int[] { r.Left, r.Top, r.Right, r.Bottom };
    }
    public static int[] GetClientInfoArr(IntPtr hWnd) {
        RECT wr; RECT cr; POINT p = new POINT();
        if (!GetWindowRect(hWnd, out wr)) return null;
        if (!GetClientRect(hWnd, out cr)) return null;
        if (!ClientToScreen(hWnd, ref p)) return null;
        return new int[] { cr.Right - cr.Left, cr.Bottom - cr.Top, p.X - wr.Left, p.Y - wr.Top };
    }
    public static int[] GetCursorPosArr() {
        POINT p;
        if (!GetCursorPos(out p)) return null;
        return new int[] { p.X, p.Y };
    }
    public static bool IsWindowMinimized(IntPtr hWnd) { return IsIconic(hWnd); }
    public static bool IsWindowShown(IntPtr hWnd) { return IsWindowVisible(hWnd); }
    public static bool IsPointOverWindow(IntPtr hWnd, int x, int y) {
        POINT p; p.X = x; p.Y = y;
        IntPtr w = WindowFromPoint(p);
        if (w == IntPtr.Zero) return false;
        IntPtr root = GetAncestor(w, 2);
        return root == hWnd || w == hWnd;
    }
    public static bool SetWindowTopmost(IntPtr hWnd, bool topmost) {
        return SetWindowPos(hWnd, topmost ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0, 0x0002 | 0x0001 | 0x0010);
    }
    public static bool IsTopmostWindow(IntPtr hWnd) {
        long ex;
        if (IntPtr.Size == 8) ex = GetWindowLongPtr64(hWnd, -20).ToInt64();
        else ex = GetWindowLong32(hWnd, -20);
        return (ex & 0x8) != 0;
    }
    public static void ApplyWindowBounds(IntPtr hWnd, int x, int y, int w, int h, bool topmost) {
        SetWindowPos(hWnd, topmost ? HWND_TOPMOST : HWND_NOTOPMOST, x, y, w, h, 0x0010 | 0x0020);
    }
    public static void MoveWindowOnly(IntPtr hWnd, int x, int y) {
        SetWindowPos(hWnd, IntPtr.Zero, x, y, 0, 0, 0x0001 | 0x0004 | 0x0010);
    }
    public static void SetWindowBoundsNoFrame(IntPtr hWnd, int x, int y, int w, int h) {
        SetWindowPos(hWnd, IntPtr.Zero, x, y, w, h, 0x0004 | 0x0010);
    }
    public static uint GetWindowStyle(IntPtr hWnd) {
        if (IntPtr.Size == 8) return unchecked((uint)GetWindowLongPtr64(hWnd, -16).ToInt64());
        return unchecked((uint)GetWindowLong32(hWnd, -16));
    }
    public static void SetWindowStyle(IntPtr hWnd, uint style) {
        if (IntPtr.Size == 8) SetWindowLongPtr64(hWnd, -16, new IntPtr((long)style));
        else SetWindowLong32(hWnd, -16, unchecked((int)style));
    }
    public static uint MakeBorderlessStyle(uint style) {
        uint s = style & ~(0x00C00000u | 0x00040000u | 0x00020000u | 0x00010000u | 0x00080000u | 0x00800000u | 0x00400000u | 0x80000000u | 0x01000000u);
        return s | 0x80000000u;
    }
    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();
    public static uint MakeWindowedStyle(uint style) {
        uint s = style & ~(0x00C00000u | 0x00040000u | 0x00020000u | 0x00010000u | 0x00080000u | 0x00800000u | 0x00400000u | 0x80000000u | 0x01000000u);
        return s | 0x00CF0000u;
    }
}
public sealed class ChooserWakeHost : System.Windows.Forms.NativeWindow, IDisposable {
    private const int WM_HOTKEY = 0x0312;
    private const int WM_APP_WAKE = 0x8001;
    private const int HOTKEY_ID = 1;
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll")]
    private static extern bool PostMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
    private System.Threading.RegisteredWaitHandle _waitReg;
    private bool _hotKeyRegistered;
    private bool _disposed;
    public event EventHandler WakeRequested;
    public event EventHandler HotKeyPressed;
    public ChooserWakeHost() {
        CreateHandle(new System.Windows.Forms.CreateParams());
    }
    public void RegisterWakeEvent(System.Threading.EventWaitHandle ev) {
        if (ev == null || _disposed) return;
        if (_waitReg != null) { try { _waitReg.Unregister(null); } catch {} _waitReg = null; }
        _waitReg = System.Threading.ThreadPool.RegisterWaitForSingleObject(
            ev,
            delegate(object state, bool timedOut) {
                if (!timedOut && !_disposed && this.Handle != IntPtr.Zero) {
                    PostMessage(this.Handle, WM_APP_WAKE, IntPtr.Zero, IntPtr.Zero);
                }
            },
            null,
            System.Threading.Timeout.Infinite,
            false
        );
    }
    public bool RegisterToggleHotKey(uint modifiers, uint vk) {
        if (_disposed || this.Handle == IntPtr.Zero) return false;
        if (_hotKeyRegistered) {
            try { UnregisterHotKey(this.Handle, HOTKEY_ID); } catch {}
            _hotKeyRegistered = false;
        }
        _hotKeyRegistered = RegisterHotKey(this.Handle, HOTKEY_ID, modifiers, vk);
        return _hotKeyRegistered;
    }
    protected override void WndProc(ref System.Windows.Forms.Message m) {
        if (m.Msg == WM_APP_WAKE) {
            EventHandler h = WakeRequested;
            if (h != null) h(this, EventArgs.Empty);
            return;
        }
        if (m.Msg == WM_HOTKEY && m.WParam.ToInt32() == HOTKEY_ID) {
            EventHandler h = HotKeyPressed;
            if (h != null) h(this, EventArgs.Empty);
            return;
        }
        base.WndProc(ref m);
    }
    public void Dispose() {
        if (_disposed) return;
        _disposed = true;
        if (_waitReg != null) { try { _waitReg.Unregister(null); } catch {} _waitReg = null; }
        if (_hotKeyRegistered && this.Handle != IntPtr.Zero) {
            try { UnregisterHotKey(this.Handle, HOTKEY_ID); } catch {}
            _hotKeyRegistered = false;
        }
        if (this.Handle != IntPtr.Zero) {
            try { DestroyHandle(); } catch {}
        }
    }
}
"@
Add-CachedTypeDefinition -Source $uiCoreTypeSource -References @('System.dll', 'System.Core.dll', 'System.Windows.Forms.dll') -CacheTag 'ui-core'
try { [AppIdentity]::SetCurrentProcessExplicitAppUserModelID('ScrcpyLauncher.App') } catch {}
function Initialize-OverlayTypes {
    if ('OverlayBarForm' -as [type]) { return }
    $overlayTypeSource = @"
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;
[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
public static class OverlayDraw {
    [StructLayout(LayoutKind.Sequential)]
    private struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    private struct POINT { public int X; public int Y; }
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] private static extern bool ClientToScreen(IntPtr hWnd, ref POINT lpPoint);
    [DllImport("user32.dll")] private static extern bool PrintWindow(IntPtr hWnd, IntPtr hdcBlt, uint nFlags);
    public static GraphicsPath RoundRect(RectangleF r, float radius) {
        float d = radius * 2f;
        GraphicsPath p = new GraphicsPath();
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }
    public static bool CaptureWindow(IntPtr hWnd, string path, bool toClipboard) {
        RECT wr;
        if (!GetWindowRect(hWnd, out wr)) return false;
        int ww = wr.Right - wr.Left;
        int wh = wr.Bottom - wr.Top;
        if (ww <= 0 || wh <= 0) return false;
        int cw = ww;
        int ch = wh;
        int offX = 0;
        int offY = 0;
        RECT cr;
        if (GetClientRect(hWnd, out cr)) {
            int cw2 = cr.Right - cr.Left;
            int ch2 = cr.Bottom - cr.Top;
            POINT pt = new POINT();
            if (cw2 > 0 && ch2 > 0 && ClientToScreen(hWnd, ref pt)) {
                int dx = pt.X - wr.Left;
                int dy = pt.Y - wr.Top;
                if (dx >= 0 && dy >= 0 && dx + cw2 <= ww && dy + ch2 <= wh) {
                    cw = cw2;
                    ch = ch2;
                    offX = dx;
                    offY = dy;
                }
            }
        }
        bool ok = false;
        using (Bitmap full = new Bitmap(ww, wh, System.Drawing.Imaging.PixelFormat.Format32bppArgb)) {
            using (Graphics g = Graphics.FromImage(full)) {
                IntPtr hdc = g.GetHdc();
                try { ok = PrintWindow(hWnd, hdc, 2); }
                finally { g.ReleaseHdc(hdc); }
            }
            if (!ok) return false;
            if (offX == 0 && offY == 0 && cw == ww && ch == wh) {
                full.Save(path, System.Drawing.Imaging.ImageFormat.Png);
                if (toClipboard) {
                    try { Clipboard.SetImage(full); } catch {}
                }
            } else {
                using (Bitmap crop = full.Clone(new Rectangle(offX, offY, cw, ch), full.PixelFormat)) {
                    crop.Save(path, System.Drawing.Imaging.ImageFormat.Png);
                    if (toClipboard) {
                        try { Clipboard.SetImage(crop); } catch {}
                    }
                }
            }
        }
        return true;
    }
}
public class OverlayIconButton : Control {
    public enum IconType { Pin, Compact, Size, Shot }
    private readonly IconType icon;
    private bool isChecked;
    private bool locked;
    private bool hover;
    public OverlayIconButton(IconType iconType) {
        icon = iconType;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        SetStyle(ControlStyles.Selectable, false);
        TabStop = false;
        Cursor = Cursors.Hand;
        Size = new Size(36, 32);
        BackColor = Color.FromArgb(0x24, 0x1F, 0x1A);
    }
    public bool Checked {
        get { return isChecked; }
        set { if (isChecked != value) { isChecked = value; Invalidate(); } }
    }
    public bool Locked {
        get { return locked; }
        set { if (locked != value) { locked = value; Cursor = locked ? Cursors.Default : Cursors.Hand; Invalidate(); } }
    }
    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs e) {
        if (locked || e.Button != MouseButtons.Left) return;
        base.OnMouseDown(e);
    }
    protected override void OnClick(EventArgs e) {
        if (locked) return;
        base.OnClick(e);
    }
    private Color FillColor() {
        if (isChecked) {
            if (locked) return Color.FromArgb(0xC8, 0x9A, 0x5A);
            return hover ? Color.FromArgb(0xFF, 0xC9, 0x7A) : Color.FromArgb(0xFF, 0xB9, 0x5F);
        }
        return hover ? Color.FromArgb(0x39, 0x34, 0x2E) : Color.FromArgb(0x24, 0x1F, 0x1A);
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
        Color surface = FillColor();
        using (GraphicsPath bgPath = OverlayDraw.RoundRect(new RectangleF(0f, 0f, Width, Height), 16f))
        using (SolidBrush bg = new SolidBrush(surface)) { g.FillPath(bg, bgPath); }
        Color fg = isChecked ? Color.FromArgb(0x4A, 0x28, 0x00) : Color.FromArgb(0xEB, 0xE1, 0xD9);
        using (Pen pen = new Pen(fg, 1.7f))
        using (SolidBrush br = new SolidBrush(fg)) {
            pen.StartCap = LineCap.Round;
            pen.EndCap = LineCap.Round;
            pen.LineJoin = LineJoin.Round;
            if (icon == IconType.Pin) DrawPin(g, pen, br);
            else if (icon == IconType.Compact) DrawCompact(g, pen, br, surface);
            else if (icon == IconType.Size) DrawSize(g, pen, br, surface);
            else DrawShot(g, pen, br, surface);
        }
    }
    private void DrawPin(Graphics g, Pen pen, Brush br) {
        GraphicsState st = g.Save();
        g.TranslateTransform(Width / 2f, Height / 2f);
        g.RotateTransform(-45f);
        using (GraphicsPath cap = OverlayDraw.RoundRect(new RectangleF(-6.4f, -9.2f, 12.8f, 3.4f), 1.7f)) {
            if (isChecked) g.FillPath(br, cap); else g.DrawPath(pen, cap);
        }
        using (GraphicsPath body = new GraphicsPath()) {
            body.AddPolygon(new PointF[] {
                new PointF(-3.9f, -5.8f), new PointF(3.9f, -5.8f),
                new PointF(2.4f, 2.4f), new PointF(-2.4f, 2.4f)
            });
            if (isChecked) g.FillPath(br, body); else g.DrawPath(pen, body);
        }
        g.DrawLine(pen, 0f, 2.4f, 0f, 9.4f);
        g.Restore(st);
    }
    private void DrawCompact(Graphics g, Pen pen, Brush br, Color surface) {
        GraphicsState st = g.Save();
        g.TranslateTransform(Width / 2f, Height / 2f);
        using (GraphicsPath big = OverlayDraw.RoundRect(new RectangleF(-8.6f, -7.4f, 17.2f, 14.8f), 2.6f)) {
            g.DrawPath(pen, big);
        }
        using (GraphicsPath small = OverlayDraw.RoundRect(new RectangleF(0.2f, -0.2f, 8.2f, 6.8f), 1.6f)) {
            if (isChecked) g.FillPath(br, small);
            else {
                using (SolidBrush mask = new SolidBrush(surface)) { g.FillPath(mask, small); }
                g.DrawPath(pen, small);
            }
        }
        g.Restore(st);
    }
    private void DrawSize(Graphics g, Pen pen, Brush br, Color surface) {
        GraphicsState st = g.Save();
        g.TranslateTransform(Width / 2f, Height / 2f);
        g.DrawLines(pen, new PointF[] { new PointF(-8f, -3f), new PointF(-8f, -8f), new PointF(-3f, -8f) });
        g.DrawLines(pen, new PointF[] { new PointF(8f, 3f), new PointF(8f, 8f), new PointF(3f, 8f) });
        g.DrawLine(pen, -2.6f, 2.6f, 3.4f, -3.4f);
        g.DrawLines(pen, new PointF[] { new PointF(0.4f, -3.4f), new PointF(3.4f, -3.4f), new PointF(3.4f, -0.4f) });
        g.Restore(st);
    }
    private void DrawShot(Graphics g, Pen pen, Brush br, Color surface) {
        GraphicsState st = g.Save();
        g.TranslateTransform(Width / 2f, Height / 2f);
        using (GraphicsPath body = OverlayDraw.RoundRect(new RectangleF(-8.6f, -4.8f, 17.2f, 11.4f), 2.6f)) {
            g.DrawPath(pen, body);
        }
        using (GraphicsPath bump = OverlayDraw.RoundRect(new RectangleF(-3.4f, -7.8f, 6.8f, 3.6f), 1.4f)) {
            using (SolidBrush mask = new SolidBrush(surface)) { g.FillPath(mask, bump); }
            g.DrawPath(pen, bump);
        }
        g.DrawEllipse(pen, -3f, -2.1f, 6f, 6f);
        if (isChecked) g.FillEllipse(br, -1.4f, -0.5f, 2.8f, 2.8f);
        g.Restore(st);
    }
}
public class OverlayDragHandle : Control {
    private bool hover;
    public OverlayDragHandle() {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        SetStyle(ControlStyles.Selectable, false);
        TabStop = false;
        Cursor = Cursors.SizeAll;
        Size = new Size(20, 32);
        BackColor = Color.FromArgb(0x24, 0x1F, 0x1A);
    }
    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        Color surface = hover ? Color.FromArgb(0x39, 0x34, 0x2E) : Color.FromArgb(0x24, 0x1F, 0x1A);
        using (GraphicsPath bgPath = OverlayDraw.RoundRect(new RectangleF(0f, 0f, Width, Height), 10f))
        using (SolidBrush bg = new SolidBrush(surface)) { g.FillPath(bg, bgPath); }
        Color dotColor = hover ? Color.FromArgb(0xFF, 0xC9, 0x7A) : Color.FromArgb(0xB8, 0xAC, 0xA2);
        using (SolidBrush br = new SolidBrush(dotColor)) {
            float[] xs = new float[] { 6.2f, 11.4f };
            float[] ys = new float[] { 9.2f, 14.8f, 20.4f };
            foreach (float x in xs) {
                foreach (float y in ys) {
                    g.FillEllipse(br, x, y, 2.4f, 2.4f);
                }
            }
        }
    }
}
public class OverlayBarForm : Form {
    public OverlayDragHandle DragHandle;
    public OverlayIconButton BtnPin;
    public OverlayIconButton BtnCompact;
    public OverlayIconButton BtnSize;
    public OverlayIconButton BtnShot;
    public OverlayBarForm() {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.FromArgb(0x24, 0x1F, 0x1A);
        Opacity = 0.92;
        Size = new Size(194, 40);
        DoubleBuffered = true;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        DragHandle = new OverlayDragHandle();
        DragHandle.Location = new Point(5, 4);
        BtnPin = new OverlayIconButton(OverlayIconButton.IconType.Pin);
        BtnPin.Location = new Point(27, 4);
        BtnCompact = new OverlayIconButton(OverlayIconButton.IconType.Compact);
        BtnCompact.Location = new Point(69, 4);
        BtnSize = new OverlayIconButton(OverlayIconButton.IconType.Size);
        BtnSize.Location = new Point(111, 4);
        BtnShot = new OverlayIconButton(OverlayIconButton.IconType.Shot);
        BtnShot.Location = new Point(153, 4);
        Controls.Add(DragHandle);
        Controls.Add(BtnPin);
        Controls.Add(BtnCompact);
        Controls.Add(BtnSize);
        Controls.Add(BtnShot);
        ApplyRegion();
    }
    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams {
        get {
            CreateParams cp = base.CreateParams;
            cp.ExStyle |= 0x08000000 | 0x00000080;
            return cp;
        }
    }
    protected override void OnResize(EventArgs e) {
        base.OnResize(e);
        ApplyRegion();
    }
    protected override void OnPaint(PaintEventArgs e) {
        base.OnPaint(e);
        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        using (Pen pen = new Pen(Color.FromArgb(0x51, 0x45, 0x3A), 1f))
        using (GraphicsPath path = OverlayDraw.RoundRect(new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f), Height / 2f)) {
            e.Graphics.DrawPath(pen, path);
        }
    }
    private void ApplyRegion() {
        if (Width <= 0 || Height <= 0) return;
        Region old = Region;
        using (GraphicsPath path = OverlayDraw.RoundRect(new RectangleF(0f, 0f, Width, Height), Height / 2f)) {
            Region = new Region(path);
        }
        if (old != null) old.Dispose();
    }
}
public class OverlayResizeForm : Form {
    private bool hover;
    private string corner = "SE";
    public OverlayResizeForm() {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.FromArgb(0x24, 0x1F, 0x1A);
        Opacity = 0.88;
        Size = new Size(22, 22);
        Cursor = Cursors.SizeNWSE;
        DoubleBuffered = true;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        ApplyRegion();
    }
    public string Corner {
        get { return corner; }
        set {
            string v = string.IsNullOrEmpty(value) ? "SE" : value;
            if (corner != v) {
                corner = v;
                Cursor = (corner == "SW" || corner == "NE") ? Cursors.SizeNESW : Cursors.SizeNWSE;
                Invalidate();
            }
        }
    }
    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams {
        get {
            CreateParams cp = base.CreateParams;
            cp.ExStyle |= 0x08000000 | 0x00000080;
            return cp;
        }
    }
    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnResize(EventArgs e) {
        base.OnResize(e);
        ApplyRegion();
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        Color bgColor = hover ? Color.FromArgb(0x39, 0x34, 0x2E) : Color.FromArgb(0x24, 0x1F, 0x1A);
        using (SolidBrush bg = new SolidBrush(bgColor))
        using (GraphicsPath bgPath = OverlayDraw.RoundRect(new RectangleF(0f, 0f, Width, Height), 6f)) {
            g.FillPath(bg, bgPath);
        }
        using (Pen border = new Pen(Color.FromArgb(0x51, 0x45, 0x3A), 1f))
        using (GraphicsPath bPath = OverlayDraw.RoundRect(new RectangleF(0.5f, 0.5f, Width - 1f, Height - 1f), 6f)) {
            g.DrawPath(border, bPath);
        }
        Color fg = hover ? Color.FromArgb(0xFF, 0xC9, 0x7A) : Color.FromArgb(0xEB, 0xE1, 0xD9);
        float angle = 0f;
        if (corner == "SW") angle = 90f;
        else if (corner == "NW") angle = 180f;
        else if (corner == "NE") angle = 270f;
        GraphicsState st = g.Save();
        g.TranslateTransform(Width / 2f, Height / 2f);
        g.RotateTransform(angle);
        g.TranslateTransform(-Width / 2f, -Height / 2f);
        using (Pen pen = new Pen(fg, 1.7f)) {
            pen.StartCap = LineCap.Round;
            pen.EndCap = LineCap.Round;
            g.DrawLine(pen, 7f, 16f, 16f, 7f);
            g.DrawLine(pen, 11.5f, 16f, 16f, 11.5f);
        }
        g.Restore(st);
    }
    private void ApplyRegion() {
        if (Width <= 0 || Height <= 0) return;
        Region old = Region;
        using (GraphicsPath path = OverlayDraw.RoundRect(new RectangleF(0f, 0f, Width, Height), 6f)) {
            Region = new Region(path);
        }
        if (old != null) old.Dispose();
    }
}
"@
    Add-CachedTypeDefinition -Source $overlayTypeSource -References @('System.dll', 'System.Core.dll', 'System.Drawing.dll', 'System.Windows.Forms.dll') -CacheTag 'overlay'
}

$rootDir = Split-Path -Parent $PSScriptRoot
$dataDir = Join-Path $rootDir 'data'
$iconDir = Join-Path $rootDir 'assets\icons'
$scrcpyIconDir = Join-Path $iconDir 'scrcpy'
$cacheFile = Join-Path $dataDir 'apps-cache.json'
$sessionFile = Join-Path $dataDir 'session.json'
$configFile = Join-Path $rootDir 'config.json'
$script:psExePath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$script:notepadExePath = Join-Path $env:SystemRoot 'System32\notepad.exe'
. (Join-Path $PSScriptRoot 'lib\core.ps1')

[void](Initialize-AppLog -LogDir (Join-Path $dataDir 'logs') -Component 'chooser')
$pathDirs = @()
if ($env:PATH) { $pathDirs = @($env:PATH -split ';') }
if (-not (Test-Path -LiteralPath $configFile)) {
    try {
        if (Initialize-AppConfigIfMissing -ConfigFile $configFile -RootDir $rootDir -SearchDirs $pathDirs) {
            Write-AppLog -Component 'config' -Message ("首次运行已自动生成默认配置: " + $configFile)
        }
    } catch {
        Write-AppLog -Level WARN -Component 'config' -Message ("自动生成默认配置失败: " + $_.Exception.Message)
    }
}
$appCfg = Get-AppConfig -Path $configFile
if (-not $appCfg.Loaded) {
    Write-AppLog -Level WARN -Component 'config' -Message ("配置未正常加载，使用默认值: " + $appCfg.Error)
} else {
    Write-AppLog -Component 'config' -Message ("配置已加载: " + $configFile)
}
$resolvedTools = Resolve-ToolPaths -RootDir $rootDir -ConfiguredScrcpy $appCfg.Scrcpy -ConfiguredAdb $appCfg.Adb -SearchDirs $pathDirs
$scrcpy = $resolvedTools.Scrcpy
$adb = $resolvedTools.Adb
$tcpip = $appCfg.Tcpip
$script:pinned = @($appCfg.Pinned)
$script:alwaysOnTop = [bool]$appCfg.AlwaysOnTop
$script:compactMode = [bool]$appCfg.CompactMode
$script:refreshHours = [double]$appCfg.RefreshHours
$script:maxFps = [int]$appCfg.MaxFps
$script:videoCodec = [string]$appCfg.VideoCodec
$script:wifiVideoBuffer = [int]$appCfg.WifiVideoBuffer
$script:screenOffTimeout = [int]$appCfg.ScreenOffTimeout
$script:uiLangSetting = [string]$appCfg.Language
$script:uiLang = Resolve-UiLanguage -ConfiguredLanguage $script:uiLangSetting
function T {
    param([string]$Key, [object[]]$Fmt = @())
    return (Get-UiText -Key $Key -Lang $script:uiLang -FormatArgs $Fmt)
}
$script:activeWifiSerial = ''
$script:lastWifiError = ''
$script:overlayPid = 0
$script:startHidden = [bool]$StartHidden
if ($DryRun -and $RefreshCache) {
    Write-AppLog -Level ERROR -Component 'startup' -Message '参数错误: -DryRun 不能与 -RefreshCache 同时使用 (exit 2)'
    Write-Output 'ERROR: -DryRun cannot be combined with -RefreshCache'
    exit 2
}
if ($DryRun -and -not $AutoPick) {
    Write-AppLog -Level ERROR -Component 'startup' -Message '参数错误: -DryRun 需要配合 -AutoPick <pkg> 使用 (exit 2)'
    Write-Output 'ERROR: -DryRun requires -AutoPick <pkg>'
    exit 2
}
$runMode = if ($OverlayWatch -gt 0) { 'OverlayWatch' } elseif ($RefreshCache) { 'RefreshCache' } elseif ($AutoPick) { if ($DryRun) { 'DryRun' } else { 'AutoPick' } } else { 'GUI' }
Write-AppLog -Component 'startup' -Message ('启动: mode={0} pid={1} scrcpy={2} adb={3} tcpip={4} top={5} compact={6}' -f $runMode, $PID, $scrcpy, $adb, $tcpip, $script:alwaysOnTop, $script:compactMode)

$script:chooserMutex = $null
$script:chooserEvent = $null
if ($runMode -eq 'GUI') {
    # 先创建唤醒事件再抢 Mutex，避免第二实例在「已抢锁但事件尚未创建」的窗口里自建事件导致唤醒丢失
    try {
        $script:chooserEvent = [System.Threading.EventWaitHandle]::new($false, [System.Threading.EventResetMode]::AutoReset, 'scrcpy-launcher-chooser-show')
    } catch {
        Write-AppLog -Level WARN -Component 'startup' -Message ("单实例唤醒事件不可用: " + $_.Exception.Message)
    }
    $created = $false
    try {
        $script:chooserMutex = [System.Threading.Mutex]::new($true, 'scrcpy-launcher-chooser', [ref]$created)
    } catch [System.Threading.AbandonedMutexException] {
        $created = $true
    } catch {
        $created = $true
        Write-AppLog -Level WARN -Component 'startup' -Message ("单实例锁不可用: " + $_.Exception.Message)
    }
    if (-not $created) {
        if (-not $script:startHidden) {
            try {
                if ($script:chooserEvent) {
                    [void]$script:chooserEvent.Set()
                } else {
                    $ev = [System.Threading.EventWaitHandle]::new($false, [System.Threading.EventResetMode]::AutoReset, 'scrcpy-launcher-chooser-show')
                    [void]$ev.Set()
                    $ev.Dispose()
                }
            } catch {}
        }
        if ($script:chooserMutex) {
            try { $script:chooserMutex.Dispose() } catch {}
            $script:chooserMutex = $null
        }
        if ($script:chooserEvent) {
            try { $script:chooserEvent.Dispose() } catch {}
            $script:chooserEvent = $null
        }
        if ($script:startHidden) {
            Write-AppLog -Component 'startup' -Message '已有选择器实例在运行，静默启动跳过唤醒并退出当前进程'
        } else {
            Write-AppLog -Component 'startup' -Message '已有选择器实例在运行，已唤醒并退出当前进程'
        }
        exit 0
    }
}

function Set-ScrcpyWindowIconEnv($psi) {
    if (Test-Path -LiteralPath (Join-Path $scrcpyIconDir 'scrcpy.png')) {
        $psi.EnvironmentVariables['SCRCPY_ICON_DIR'] = $scrcpyIconDir
    }
}

function Save-WindowOptions {
    try {
        Set-WindowOptionsInConfig -ConfigFile $configFile -AlwaysOnTop $script:alwaysOnTop -CompactMode $script:compactMode
        Write-AppLog -Component 'config' -Message ("窗口开关已写回: alwaysOnTop={0} compactMode={1}" -f $script:alwaysOnTop, $script:compactMode)
    } catch {
        Write-AppLog -Level ERROR -Component 'config' -Message ("保存窗口开关失败: " + $_.Exception.Message)
    }
}

function Sync-WindowOptionsFromConfig {
    # 常驻选择器不重启，悬浮顶栏子进程或外部编辑可能已改写 config.json；启动/重连前重读配置
    try {
        $cfg = Get-AppConfig -Path $configFile
        if ($cfg.Loaded) {
            $script:alwaysOnTop = [bool]$cfg.AlwaysOnTop
            $script:compactMode = [bool]$cfg.CompactMode
            $script:tcpip = [string]$cfg.Tcpip
            $script:maxFps = [int]$cfg.MaxFps
            $script:videoCodec = [string]$cfg.VideoCodec
            $script:wifiVideoBuffer = [int]$cfg.WifiVideoBuffer
            $script:screenOffTimeout = [int]$cfg.ScreenOffTimeout
            $newSetting = [string]$cfg.Language
            $newLang = Resolve-UiLanguage -ConfiguredLanguage $newSetting
            $langChanged = ($newSetting -ne $script:uiLangSetting -or $newLang -ne $script:uiLang)
            $script:uiLangSetting = $newSetting
            $script:uiLang = $newLang
            if ($langChanged -and $runMode -eq 'GUI' -and (Get-Command Apply-UiLanguage -ErrorAction SilentlyContinue)) {
                Apply-UiLanguage
            }
        }
    } catch {}
}

function Save-Session($proc, [string]$kind, [string]$pkg, [string]$title, [string]$serial, [bool]$audio = $true) {
    if (-not $proc) { return }
    try {
        $startTicks = 0
        try { $startTicks = $proc.StartTime.ToUniversalTime().Ticks } catch {}
        $rec = [pscustomobject]@{
            pid        = [int]$proc.Id
            startTicks = [int64]$startTicks
            kind       = $kind
            package    = $pkg
            title      = $title
            serial     = $serial
            audio      = [bool]$audio
        }
        Add-SessionRecord -Path $sessionFile -Record $rec
        Write-AppLog -Component 'session' -Message ("记录会话: pid={0} kind={1} pkg={2} title={3} serial={4} audio={5}" -f $proc.Id, $kind, $pkg, $title, $serial, $audio)
    } catch {
        Write-AppLog -Level ERROR -Component 'session' -Message ("写入会话失败: " + $_.Exception.Message)
    }
}

function Get-ActiveSessions {
    param([switch]$NoCleanup)
    try {
        return @(Invoke-WithNamedMutex -Name 'scrcpy-launcher-session' -Body {
            $state = Read-SessionFileEx -Path $sessionFile
            if ($state.Status -eq 'missing') { return @() }
            if ($state.Status -eq 'io') {
                Write-AppLog -Level WARN -Component 'session' -Message ("读取会话文件失败（暂不清理）: " + $state.Error)
                return @()
            }
            if ($state.Status -ne 'ok') {
                if ($NoCleanup) {
                    Write-AppLog -Level WARN -Component 'session' -Message '会话文件为空或无法解析（只读检查，未清理）'
                } else {
                    Write-AppLog -Level WARN -Component 'session' -Message '会话文件为空或无法解析，已清理 session.json'
                    try { Remove-Item -LiteralPath $sessionFile -Force -ErrorAction SilentlyContinue } catch {}
                }
                return @()
            }
            $active = @()
            $dirty = $false
            foreach ($r in @($state.Records)) {
                $check = Test-SessionRecord -Record $r
                if (-not $check.Valid) {
                    if (-not $NoCleanup) {
                        Write-AppLog -Level WARN -Component 'session' -Message ("会话记录无效(" + $check.Reason + ")，已移除")
                    }
                    $dirty = $true
                    continue
                }
                $data = $check.Data
                try {
                    $p = Get-Process -Id $data.ProcessId -ErrorAction Stop
                    if ($p.ProcessName -ne 'scrcpy') { throw 'not scrcpy' }
                    if ($data.StartTicks -gt 0) {
                        $ticks = $p.StartTime.ToUniversalTime().Ticks
                        if ([Math]::Abs($ticks - $data.StartTicks) -gt 20000000) { throw 'mismatch' }
                    }
                    $active += [pscustomobject]@{
                        ProcessId  = $data.ProcessId
                        StartTicks = $data.StartTicks
                        Kind       = $data.Kind
                        Package    = $data.Package
                        Title      = $data.Title
                        Serial     = $data.Serial
                        Audio      = [bool]$data.Audio
                    }
                } catch {
                    if (-not $NoCleanup) {
                        Write-AppLog -Level INFO -Component 'session' -Message ("会话已失效(pid=" + $data.ProcessId + ": " + $_.Exception.Message + ")，已移除")
                    }
                    $dirty = $true
                }
            }
            if ($dirty -and -not $NoCleanup) {
                try {
                    if (@($active).Count -eq 0) {
                        Remove-Item -LiteralPath $sessionFile -Force -ErrorAction SilentlyContinue
                    } else {
                        Write-SessionFile -Path $sessionFile -Records $active
                    }
                } catch {}
            }
            return $active
        })
    } catch {
        Write-AppLog -Level WARN -Component 'session' -Message ("读取会话列表失败: " + $_.Exception.Message)
        return @()
    }
}

function Stop-Session($sess) {
    if (-not $sess) { return $false }
    try {
        $p = Get-Process -Id $sess.ProcessId -ErrorAction Stop
        if ($p.ProcessName -ne 'scrcpy') { throw 'not scrcpy' }
        if ($sess.StartTicks -gt 0) {
            $ticksNow = $p.StartTime.ToUniversalTime().Ticks
            if ([Math]::Abs($ticksNow - [int64]$sess.StartTicks) -gt 20000000) { throw 'startTicks mismatch' }
        }
        $p.Refresh()
        if ($p.MainWindowHandle -ne [IntPtr]::Zero) {
            [void][NativeCue]::PostMessage($p.MainWindowHandle, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
        }
        for ($i = 0; $i -lt 15; $i++) {
            if ($p.HasExited) { break }
            Start-Sleep -Milliseconds 100
        }
        $forced = $false
        if (-not $p.HasExited) {
            $forced = $true
            # 通过已校验身份的 Process 对象强杀，避免再次按 PID 查找期间 PID 复用误杀
            try { $p.Kill() } catch {}
        }
        try { [void]$p.WaitForExit(2000) } catch {}
        $stillAlive = $false
        try { $stillAlive = (-not $p.HasExited) } catch { $stillAlive = $false }
        if ($stillAlive) {
            Write-AppLog -Level WARN -Component 'session' -Message ("关闭会话失败，进程仍在运行，保留会话记录: pid={0} kind={1} pkg={2}" -f $sess.ProcessId, $sess.Kind, $sess.Package)
            return $false
        }
        Write-AppLog -Component 'session' -Message ("关闭会话: pid={0} kind={1} pkg={2} forced={3}" -f $sess.ProcessId, $sess.Kind, $sess.Package, $forced)
    } catch {
        Write-AppLog -Level DEBUG -Component 'session' -Message ("关闭会话跳过: " + $_.Exception.Message)
    }
    try { Remove-SessionRecord -Path $sessionFile -ProcessId ([int]$sess.ProcessId) } catch {}
    return $true
}

function Get-DeviceSerial {
    $serials = @(Get-AdbDevices)
    $usb = $serials | Where-Object { -not (Test-IsWirelessSerial -Serial $_) } | Select-Object -First 1
    if ($usb) { Write-AppLog -Component 'device' -Message ("选择设备: USB " + $usb); return $usb }
    $net = Select-OnlineWirelessSerial -Serials $serials -ConfiguredTcpip $tcpip
    if ($net) {
        $script:activeWifiSerial = $net
        Write-AppLog -Component 'device' -Message ("选择设备: 无线 " + $net)
        return $net
    }
    Write-AppLog -Component 'device' -Message ("未发现在线设备，尝试无线自动连接: tcpip=" + $tcpip)
    $resolved = Resolve-WifiDevice
    if ($resolved) {
        Write-AppLog -Component 'device' -Message ("选择设备: 无线(已连接) " + $resolved)
        return $resolved
    }
    $fallback = @(Get-AdbDevices) | Select-Object -First 1
    if ($fallback) { Write-AppLog -Component 'device' -Message ("选择设备: 兜底 " + $fallback); return $fallback }
    Write-AppLog -Level WARN -Component 'device' -Message ('未找到可用设备' + $(if ($script:lastWifiError) { ': ' + $script:lastWifiError } else { '' }))
    return $null
}

function Load-AppData([string]$serial) {
    $out = & $scrcpy -s $serial --list-apps 2>&1 | Out-String
    $apps = Parse-ListAppsOutput -Output $out
    if ($apps.Count -eq 0) {
        Write-AppLog -Level WARN -Component 'apps' -Message ("--list-apps 未解析到应用 (serial=" + $serial + ")")
    }
    $usage = & $adb -s $serial shell 'dumpsys usagestats' 2>$null | Out-String
    $counts = Get-UsageCounts -UsageStatsText $usage -KnownPackages @($apps.Keys)
    Write-AppLog -Component 'apps' -Message ("读取应用列表: {0} 个，有使用记录 {1} 个 (serial={2})" -f $apps.Count, $counts.Count, $serial)
    return @(ConvertTo-AppList -AppsMap $apps -Counts $counts)
}

function Save-Cache([string]$serial, $apps) {
    try {
        Write-AppCache -Path $cacheFile -Serial $serial -Apps @($apps)
        Write-AppLog -Component 'cache' -Message ("缓存已保存: {0} 个应用 (serial={1})" -f @($apps).Count, $serial)
    } catch {
        Write-AppLog -Level ERROR -Component 'cache' -Message ("写入缓存失败: " + $_.Exception.Message)
    }
}

function Read-Cache {
    return (Read-AppCache -Path $cacheFile)
}

function Get-AdbDevices {
    return @(Parse-AdbDevicesOutput -Output (& $adb devices 2>$null))
}

function Connect-WifiDevice([string]$Target, [int]$MaxWaitMs = 1200, [int]$PollMs = 200) {
    if (-not $Target) { return @(Get-AdbDevices) }
    $connectOut = (& $adb connect $Target 2>&1 | Out-String)
    $devs = @(Get-AdbDevices)
    if ($devs -contains $Target) {
        $script:lastWifiError = ''
        return $devs
    }
    $trimOut = ($connectOut -replace "`r?`n", ' ').Trim()
    if ($trimOut) { $script:lastWifiError = $trimOut }
    if ($connectOut -match 'cannot connect|unable to connect|failed to connect') { return $devs }
    $elapsed = 0
    while ($elapsed -lt $MaxWaitMs) {
        $step = [Math]::Min($PollMs, $MaxWaitMs - $elapsed)
        Start-Sleep -Milliseconds $step
        $elapsed += $step
        $devs = @(Get-AdbDevices)
        if ($devs -contains $Target) {
            $script:lastWifiError = ''
            return $devs
        }
    }
    return $devs
}

function Get-MdnsWirelessCandidates {
    $out = ''
    try { $out = (& $adb mdns services 2>$null | Out-String) } catch {}
    return @(Parse-AdbMdnsServices -Output $out -PreferredTcpip $tcpip)
}

function Resolve-WifiDevice {
    $devs = @(Get-AdbDevices)
    $online = Select-OnlineWirelessSerial -Serials $devs -ConfiguredTcpip $tcpip
    if ($online) {
        $script:activeWifiSerial = $online
        $script:lastWifiError = ''
        return $online
    }
    if ($tcpip) {
        $devs = @(Connect-WifiDevice $tcpip)
        if ($devs -contains $tcpip) {
            $script:activeWifiSerial = $tcpip
            $script:lastWifiError = ''
            return $tcpip
        }
        Write-AppLog -Level DEBUG -Component 'device' -Message ("无线直连失败(" + $tcpip + "): " + $script:lastWifiError)
    }
    $mdnsList = @(Get-MdnsWirelessCandidates)
    foreach ($svc in $mdnsList) {
        if ($svc.Address -eq $tcpip) { continue }
        $devs = @(Connect-WifiDevice $svc.Address)
        if ($devs -contains $svc.Address) {
            $script:activeWifiSerial = $svc.Address
            $script:lastWifiError = ''
            Write-AppLog -Component 'device' -Message ("通过 mDNS 自动发现并连接无线设备: " + $svc.Address + " (" + $svc.ServiceType + ")")
            return $svc.Address
        }
    }
    if ($mdnsList.Count -eq 0) {
        $script:lastWifiError = "5555 未开启且未发现 mDNS 无线调试服务"
    }
    return $null
}

function Cancel-DeferredRefresh {
    if ($script:deferredRefreshTimer) {
        try { $script:deferredRefreshTimer.Stop() } catch {}
        try { $script:deferredRefreshTimer.Dispose() } catch {}
        $script:deferredRefreshTimer = $null
    }
}

function Stop-BackgroundRefresh {
    Cancel-DeferredRefresh
    $had = $false
    $rp = $script:refreshProc
    $rpId = 0
    if ($rp) {
        $had = $true
        $rpId = [int]$rp.Id
        try { if (-not $rp.HasExited) { Stop-Process -Id $rp.Id -Force -ErrorAction SilentlyContinue } } catch {}
        $script:refreshProc = $null
    }
    try {
        $listApps = @(Get-CimInstance Win32_Process -Filter "Name='scrcpy.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match '--list-apps' })
        foreach ($s in $listApps) {
            $owned = ($rpId -gt 0 -and [int]$s.ParentProcessId -eq $rpId)
            if (-not $owned -and $s.ParentProcessId) {
                try {
                    $par = Get-CimInstance Win32_Process -Filter "ProcessId=$($s.ParentProcessId)" -ErrorAction SilentlyContinue
                    if ($par -and $par.CommandLine -match 'app-chooser\.ps1') { $owned = $true }
                } catch {}
            }
            if (-not $owned) { continue }
            $had = $true
            Stop-Process -Id ([int]$s.ProcessId) -Force -ErrorAction SilentlyContinue
            $kids = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($s.ProcessId)" -ErrorAction SilentlyContinue)
            foreach ($k in $kids) { Stop-Process -Id ([int]$k.ProcessId) -Force -ErrorAction SilentlyContinue }
        }
    } catch {}
    $script:refreshing = $false
    $script:refreshUserInitiated = $false
    if ($script:timer) { $script:timer.Stop() }
    if (Get-Command Set-RefreshBusy -ErrorAction SilentlyContinue) { Set-RefreshBusy $false }
    if ($had) {
        Write-AppLog -Component 'refresh' -Message '已结束后台缓存刷新进程'
        Start-Sleep -Milliseconds 200
    }
}

function Apply-LightWindowChrome([IntPtr]$hWnd) {
    if ($hWnd -eq [IntPtr]::Zero) { return }
    try {
        # Win11 22H2+ DWM: 20=沉浸深色模式(0关), 34=边框色, 35=标题栏色, 36=标题文字色
        [void][NativeCue]::TrySetDwmColor($hWnd, 20, 0)
        [void][NativeCue]::TrySetDwmColor($hWnd, 35, 0x00F5F3F3)
        [void][NativeCue]::TrySetDwmColor($hWnd, 36, 0x005B5252)
        [void][NativeCue]::TrySetDwmColor($hWnd, 34, 0x00E7E4E4)
    } catch {}
}

function Get-VideoAspect([IntPtr]$h) {
    if ($h -eq [IntPtr]::Zero) { return 0 }
    # 客户区比例即 scrcpy 视频画面比例（窗口默认锁定视频宽高比），不按物理屏幕比例硬编码
    $ci = [NativeCue]::GetClientInfoArr($h)
    if ($ci -and $ci[0] -gt 0 -and $ci[1] -gt 0) { return ([double]$ci[0] / [double]$ci[1]) }
    $r = [NativeCue]::GetWindowRectArr($h)
    if ($r -and ($r[2] - $r[0]) -gt 0 -and ($r[3] - $r[1]) -gt 0) { return ([double]($r[2] - $r[0]) / [double]($r[3] - $r[1])) }
    return 0
}

function Apply-CompactWindowStyle {
    param(
        [IntPtr]$h,
        [switch]$PreserveCurrent
    )
    if ($h -eq [IntPtr]::Zero) { return }
    $aspect = Get-VideoAspect $h
    $wa = [System.Windows.Forms.Screen]::FromHandle($h).WorkingArea
    $r = [NativeCue]::GetWindowRectArr($h)
    $ci = [NativeCue]::GetClientInfoArr($h)
    $wx = if ($r) { [int]$r[0] } else { [int]$wa.Left }
    $wy = if ($r) { [int]$r[1] } else { [int]$wa.Top }
    $cw = if ($ci -and $ci[0] -gt 0) { [int]$ci[0] } else { 0 }
    $ch = if ($ci -and $ci[1] -gt 0) { [int]$ci[1] } else { 0 }
    $offX = if ($ci) { [int]$ci[2] } else { 0 }
    $offY = if ($ci) { [int]$ci[3] } else { 0 }
    $bounds = Get-CompactWindowBounds `
        -WindowX $wx -WindowY $wy `
        -ClientOffsetX $offX -ClientOffsetY $offY `
        -ClientWidth $cw -ClientHeight $ch `
        -Aspect $aspect `
        -WorkLeft ([int]$wa.Left) -WorkTop ([int]$wa.Top) -WorkRight ([int]$wa.Right) -WorkBottom ([int]$wa.Bottom) `
        -PreserveCurrent:$PreserveCurrent
    $style = [NativeCue]::GetWindowStyle($h)
    [NativeCue]::SetWindowStyle($h, [NativeCue]::MakeBorderlessStyle($style))
    [NativeCue]::ApplyWindowBounds($h, $bounds.X, $bounds.Y, $bounds.Width, $bounds.Height, $true)
    return @($bounds.Width, $bounds.Height)
}

function Set-CompactWindowBorderless([int]$procId) {
    if ($procId -le 0) { return }
    $h = [IntPtr]::Zero
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 4000) {
        $tp = Get-Process -Id $procId -ErrorAction SilentlyContinue
        if (-not $tp) { return }
        try { $tp.Refresh() } catch {}
        if ($tp.MainWindowHandle -ne [IntPtr]::Zero) { $h = $tp.MainWindowHandle; break }
        Start-Sleep -Milliseconds 40
    }
    if ($h -eq [IntPtr]::Zero) {
        Write-AppLog -Level WARN -Component 'launch' -Message ("精简窗口: 未等到 scrcpy 窗口 pid=" + $procId)
        return
    }
    $sz = @(Apply-CompactWindowStyle $h)
    $sw2 = if ($sz.Count -ge 2) { [int]$sz[0] } else { 0 }
    $sh2 = if ($sz.Count -ge 2) { [int]$sz[1] } else { 0 }
    Write-AppLog -Component 'launch' -Message ("精简窗口: 已应用无边框 {0}x{1} pid={2}" -f $sw2, $sh2, $procId)
}

function Start-SingleApp([string]$serial, [string]$pkg, [string]$title) {
    Sync-WindowOptionsFromConfig
    $launched = $false
    try {
        $launched = Invoke-WithNamedMutex -Name 'scrcpy-launcher-launch' -TimeoutMs 15000 -Body {
            $existing = @(Get-ActiveSessions)
            $sameTarget = @($existing | Where-Object { $_.Kind -eq 'single' -and $_.Package -eq $pkg })
            $noAudio = Test-ShouldMuteNewSession -ExistingSessions $existing -TargetKind 'single' -TargetPackage $pkg
            try {
                $argList = @(Build-SingleAppArgs -Serial $serial -Package $pkg -Title $title -AlwaysOnTop $script:alwaysOnTop -CompactMode $script:compactMode -NoAudio:$noAudio -MaxFps $script:maxFps -VideoCodec $script:videoCodec -WifiVideoBuffer $script:wifiVideoBuffer -ScreenOffTimeout $script:screenOffTimeout)
            } catch {
                Write-AppLog -Level ERROR -Component 'launch' -Message ("构建单应用参数失败: " + $_.Exception.Message + " pkg=" + $pkg + " serial=" + $serial)
                return $false
            }
            Stop-BackgroundRefresh
            foreach ($s in $sameTarget) {
                if (-not (Stop-Session $s)) {
                    Write-AppLog -Level ERROR -Component 'launch' -Message ("旧会话未能关闭，取消启动新会话: pid=" + $s.ProcessId + " pkg=" + $pkg)
                    return $false
                }
            }
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $scrcpy
            $psi.Arguments = ($argList -join ' ')
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            Set-ScrcpyWindowIconEnv $psi
            try {
                $proc = [System.Diagnostics.Process]::Start($psi)
            } catch {
                Write-AppLog -Level ERROR -Component 'launch' -Message ("启动单应用失败: " + $_.Exception.Message + " args=" + $psi.Arguments)
                return $false
            }
            if ($proc) {
                Write-AppLog -Component 'launch' -Message ("单应用投屏: pid={0} pkg={1} serial={2} audio={3} args={4}" -f $proc.Id, $pkg, $serial, (-not $noAudio), $psi.Arguments)
                $cleanSessTitle = Get-CleanTitle -Title $title
                if (-not $cleanSessTitle) { $cleanSessTitle = $pkg }
                Save-Session $proc 'single' $pkg $cleanSessTitle $serial (-not $noAudio)
                $script:overlayPid = [int]$proc.Id
                return $true
            }
            return $false
        }
    } catch {
        Write-AppLog -Level ERROR -Component 'launch' -Message ("单应用启动失败: " + $_.Exception.Message + " pkg=" + $pkg)
        if ($runMode -eq 'GUI') { Show-InlineNotice -Kind 'error' -Text (T 'err.launch_busy') }
        return $false
    }
    if (-not $launched) { return $false }
    if ($runMode -eq 'GUI' -or $runMode -eq 'OverlayWatch') { Start-OverlayWatcher ([int]$script:overlayPid) }
    return $true
}

function Start-FullScreen([string]$mode) {
    if (-not (Test-Path -LiteralPath $scrcpy)) {
        Write-AppLog -Level ERROR -Component 'launch' -Message ("未找到 scrcpy: " + $scrcpy)
        if ($runMode -eq 'GUI') { Show-InlineNotice -Kind 'error' -Text (T 'err.no_scrcpy' @($scrcpy)) }
        return $false
    }
    Sync-WindowOptionsFromConfig
    if ($mode -eq 'usb') {
        $serial = @(Get-AdbDevices | Where-Object { -not (Test-IsWirelessSerial -Serial $_) } | Select-Object -First 1)
        if (-not $serial -or $serial.Count -eq 0) {
            Write-AppLog -Level WARN -Component 'launch' -Message 'USB 整屏: 未检测到 USB 设备'
            if ($runMode -eq 'GUI') { Show-InlineNotice -Kind 'error' -Text (T 'err.no_usb') }
            return $false
        }
        $launchSerial = [string]$serial[0]
        $windowTitle = T 'win.usb_title'
        $kind = 'usb-full'
        $buildMode = 'usb'
    } else {
        $wifiTarget = Resolve-WifiDevice
        if (-not $wifiTarget) {
            Write-AppLog -Level WARN -Component 'launch' -Message ("无线整屏: 无法连接无线设备 (tcpip=" + $tcpip + " err=" + $script:lastWifiError + ")")
            if ($runMode -eq 'GUI') { Show-InlineNotice -Kind 'error' -Text (T 'err.no_wifi') }
            return $false
        }
        $launchSerial = $wifiTarget
        $windowTitle = T 'win.wifi_title'
        $kind = 'wifi-full'
        $buildMode = 'wifi'
    }
    $launched = $false
    try {
        $launched = Invoke-WithNamedMutex -Name 'scrcpy-launcher-launch' -TimeoutMs 15000 -Body {
            $existing = @(Get-ActiveSessions)
            $noAudio = Test-ShouldMuteNewSession -ExistingSessions $existing -TargetKind $kind
            try {
                if ($buildMode -eq 'usb') {
                    $argList = @(Build-FullScreenArgs -Mode 'usb' -Serial $launchSerial -AlwaysOnTop $script:alwaysOnTop -CompactMode $script:compactMode -NoAudio:$noAudio -MaxFps $script:maxFps -VideoCodec $script:videoCodec -WifiVideoBuffer $script:wifiVideoBuffer -ScreenOffTimeout $script:screenOffTimeout -WindowTitle $windowTitle)
                } else {
                    $argList = @(Build-FullScreenArgs -Mode 'wifi' -Tcpip $launchSerial -AlwaysOnTop $script:alwaysOnTop -CompactMode $script:compactMode -NoAudio:$noAudio -MaxFps $script:maxFps -VideoCodec $script:videoCodec -WifiVideoBuffer $script:wifiVideoBuffer -ScreenOffTimeout $script:screenOffTimeout -WindowTitle $windowTitle)
                }
            } catch {
                Write-AppLog -Level ERROR -Component 'launch' -Message ("构建整屏参数失败(" + $buildMode + "): " + $_.Exception.Message + " serial=" + $launchSerial)
                if ($runMode -eq 'GUI') { Show-InlineNotice -Kind 'error' -Text (T 'err.build_args' @($_.Exception.Message)) }
                return $false
            }
            Stop-BackgroundRefresh
            foreach ($s in @($existing | Where-Object { $_.Kind -eq $kind })) {
                if (-not (Stop-Session $s)) {
                    Write-AppLog -Level ERROR -Component 'launch' -Message ("旧会话未能关闭，取消启动整屏: pid=" + $s.ProcessId + " kind=" + $kind)
                    if ($runMode -eq 'GUI') { Show-InlineNotice -Kind 'error' -Text (T 'err.old_close_fail') }
                    return $false
                }
            }
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $scrcpy
            $psi.Arguments = ($argList -join ' ')
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            Set-ScrcpyWindowIconEnv $psi
            try {
                $proc = [System.Diagnostics.Process]::Start($psi)
            } catch {
                Write-AppLog -Level ERROR -Component 'launch' -Message ("启动整屏失败: " + $_.Exception.Message + " args=" + $psi.Arguments)
                if ($runMode -eq 'GUI') { Show-InlineNotice -Kind 'error' -Text (T 'err.start_fail_msg' @($_.Exception.Message)) }
                return $false
            }
            if (-not $proc) {
                Write-AppLog -Level ERROR -Component 'launch' -Message ("启动整屏失败: 未返回进程 args=" + $psi.Arguments)
                if ($runMode -eq 'GUI') { Show-InlineNotice -Kind 'error' -Text (T 'err.start_fail') }
                return $false
            }
            Write-AppLog -Component 'launch' -Message ("整屏投屏: pid={0} kind={1} serial={2} audio={3} args={4}" -f $proc.Id, $kind, $launchSerial, (-not $noAudio), $psi.Arguments)
            Save-Session $proc $kind '' $windowTitle $launchSerial (-not $noAudio)
            $script:overlayPid = [int]$proc.Id
            return $true
        }
    } catch {
        Write-AppLog -Level ERROR -Component 'launch' -Message ("整屏启动失败: " + $_.Exception.Message + " mode=" + $mode)
        if ($runMode -eq 'GUI') { Show-InlineNotice -Kind 'error' -Text (T 'err.launch_busy') }
        return $false
    }
    if (-not $launched) { return $false }
    if ($runMode -eq 'GUI') {
        Start-OverlayWatcher ([int]$script:overlayPid)
        $script:footNote = T 'foot.opened' @($windowTitle)
        $script:footError = $false
        $script:sessionSelectedPid = [int]$script:overlayPid
        Update-SessionUi
        Update-StatusText $searchBox.Text
    } elseif ($runMode -eq 'OverlayWatch') {
        Start-OverlayWatcher ([int]$script:overlayPid)
    }
    return $true
}

function New-RoundPath([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = 2 * $r
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}

function Update-OverlayButtons {
    if (-not $script:overlayForm) { return }
    $compactOn = [bool]$script:overlayCompact
    $topOn = [bool]$script:overlayTop -or $compactOn
    $sizeIdx = [int]$script:overlaySizeIndex
    $script:overlayForm.BtnPin.Checked = $topOn
    $script:overlayForm.BtnPin.Locked = $compactOn
    $script:overlayForm.BtnCompact.Checked = $compactOn
    $script:overlayForm.BtnSize.Checked = ($sizeIdx -gt 0)
    $script:overlayForm.BtnSize.Locked = $false
    if ($script:overlayTip) {
        $script:overlayTip.SetToolTip($script:overlayForm.DragHandle, (T 'ov.drag_tip'))
        if ($compactOn) {
            $script:overlayTip.SetToolTip($script:overlayForm.BtnPin, (T 'ov.pin_locked'))
            $script:overlayTip.SetToolTip($script:overlayForm.BtnCompact, (T 'ov.compact_on'))
        } else {
            $pinTip = if ($topOn) { T 'ov.pin_on' } else { T 'ov.pin_off' }
            $script:overlayTip.SetToolTip($script:overlayForm.BtnPin, $pinTip)
            $script:overlayTip.SetToolTip($script:overlayForm.BtnCompact, (T 'ov.compact_off'))
        }
        if ($sizeIdx -eq 0) { $sizeTip = T 'ov.size_0' }
        elseif ($sizeIdx -eq 1) { $sizeTip = T 'ov.size_1' }
        else { $sizeTip = T 'ov.size_2' }
        $script:overlayTip.SetToolTip($script:overlayForm.BtnSize, $sizeTip)
        $script:overlayTip.SetToolTip($script:overlayForm.BtnShot, (T 'ov.shot_tip'))
    }
}

function Restore-OverlayZOrder {
    if ($script:overlayShown -and $script:overlayForm) {
        try { [void][NativeCue]::SetWindowTopmost($script:overlayForm.Handle, $true) } catch {}
    }
    if ($script:overlayResizeShown -and $script:overlayResizeForm) {
        try { [void][NativeCue]::SetWindowTopmost($script:overlayResizeForm.Handle, $true) } catch {}
    }
}

function Stop-OverlayResident {
    if ($script:overlayTimer) { try { $script:overlayTimer.Stop() } catch {} }
    if ($script:overlayForm) { try { $script:overlayForm.Hide() } catch {} }
    if ($script:overlayResizeForm) { try { $script:overlayResizeForm.Hide() } catch {} }
    if ($script:overlayCtx) { try { $script:overlayCtx.ExitThread() } catch {} }
}

function Start-OverlayWatch([int]$targetPid, [int64]$startTicks = 0) {
    if ($targetPid -le 0) { return }
    Write-AppLog -Component 'overlay' -Message ("启动悬浮顶栏: targetPid=" + $targetPid)
    Initialize-OverlayTypes
    $ov = New-Object OverlayBarForm
    $script:overlayForm = $ov
    $rz = New-Object OverlayResizeForm
    $script:overlayResizeForm = $rz
    $tipOv = New-Object System.Windows.Forms.ToolTip
    $tipOv.InitialDelay = 300
    $tipOv.ReshowDelay = 100
    $tipOv.SetToolTip($ov.DragHandle, (T 'ov.drag_tip'))
    $tipOv.SetToolTip($ov.BtnPin, (T 'ov.pin_off'))
    $tipOv.SetToolTip($ov.BtnCompact, (T 'ov.compact_off'))
    $tipOv.SetToolTip($ov.BtnSize, (T 'ov.size_0'))
    $tipOv.SetToolTip($ov.BtnShot, (T 'ov.shot_tip'))
    $tipOv.SetToolTip($rz, (T 'ov.resize_tip'))
    $script:overlayTip = $tipOv

    $script:overlayProcId = $targetPid
    $script:overlayProcStart = [int64]$startTicks
    if ($script:overlayProcStart -le 0) {
        try {
            $tp0 = Get-Process -Id $targetPid -ErrorAction Stop
            $script:overlayProcStart = $tp0.StartTime.ToUniversalTime().Ticks
        } catch {}
    }
    $script:overlayHwnd = [IntPtr]::Zero
    $script:overlayChromeHwnd = [IntPtr]::Zero
    $script:overlayPrevStyle = [uint32]0
    $script:overlayCompactStyled = $false
    $script:overlayOrigRect = $null
    $script:overlaySizeIndex = 0
    $script:overlayCompact = [bool]$script:compactMode
    $script:overlayTop = ([bool]$script:alwaysOnTop) -or $script:overlayCompact
    $script:overlayShown = $false
    $script:overlayHideAt = $null
    $script:overlayResizeShown = $false
    $script:overlayResizeHideAt = $null
    $script:overlayResizeCorner = 'SE'
    $script:overlayDragging = $false
    $script:overlayDragStartMouse = $null
    $script:overlayDragStartWin = $null
    $script:overlayDragBarOffset = $null
    $script:overlayDragResizeOffset = $null
    $script:overlayResizing = $false
    $script:overlayResizeStartMouse = $null
    $script:overlayResizeStartWin = $null
    $script:overlayResizeAspect = 0.0
    $script:overlayHintMarker = Join-Path $dataDir 'overlay-hint.txt'
    $script:overlayHintPending = (-not (Test-Path -LiteralPath $script:overlayHintMarker))
    $script:overlayHintUntil = $null
    $script:overlayCtx = New-Object System.Windows.Forms.ApplicationContext

    $startDragAction = {
        param($sender, $e)
        if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
        $h = $script:overlayHwnd
        if ($h -eq [IntPtr]::Zero) { return }
        $r = [NativeCue]::GetWindowRectArr($h)
        if (-not $r) { return }
        $mp = [System.Windows.Forms.Control]::MousePosition
        $script:overlayDragging = $true
        $script:overlayDragStartMouse = @([int]$mp.X, [int]$mp.Y)
        $script:overlayDragStartWin = @([int]$r[0], [int]$r[1], [int]($r[2] - $r[0]), [int]($r[3] - $r[1]))
        $script:overlayDragLastPos = @([int]$r[0], [int]$r[1])
        $barLoc = $script:overlayForm.Location
        $script:overlayDragBarOffset = @([int]($barLoc.X - $r[0]), [int]($barLoc.Y - $r[1]))
        if ($script:overlayResizeShown -and $script:overlayResizeForm) {
            $rzLoc = $script:overlayResizeForm.Location
            $script:overlayDragResizeOffset = @([int]($rzLoc.X - $r[0]), [int]($rzLoc.Y - $r[1]))
        } else {
            $script:overlayDragResizeOffset = $null
        }
        $sender.Capture = $true
    }
    $moveDragAction = {
        param($sender, $e)
        if (-not $script:overlayDragging) { return }
        $h = $script:overlayHwnd
        if ($h -eq [IntPtr]::Zero) { return }
        $mp = [System.Windows.Forms.Control]::MousePosition
        $dx = [int]$mp.X - [int]$script:overlayDragStartMouse[0]
        $dy = [int]$mp.Y - [int]$script:overlayDragStartMouse[1]
        $nx = [int]$script:overlayDragStartWin[0] + $dx
        $ny = [int]$script:overlayDragStartWin[1] + $dy
        $ww = [int]$script:overlayDragStartWin[2]
        $wh = [int]$script:overlayDragStartWin[3]
        $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
        $clamped = Get-ClampedDragPosition `
            -X $nx -Y $ny -Width $ww -Height $wh `
            -BoundsLeft ([int]$vs.Left) -BoundsTop ([int]$vs.Top) `
            -BoundsRight ([int]$vs.Right) -BoundsBottom ([int]$vs.Bottom)
        $nx = $clamped.X
        $ny = $clamped.Y
        if ($script:overlayDragLastPos -and [int]$script:overlayDragLastPos[0] -eq $nx -and [int]$script:overlayDragLastPos[1] -eq $ny) { return }
        $script:overlayDragLastPos = @($nx, $ny)
        [NativeCue]::MoveWindowOnly($h, $nx, $ny)
        $script:overlayForm.Location = New-Object System.Drawing.Point(($nx + [int]$script:overlayDragBarOffset[0]), ($ny + [int]$script:overlayDragBarOffset[1]))
        if ($script:overlayResizeShown -and $script:overlayResizeForm -and $script:overlayDragResizeOffset) {
            $script:overlayResizeForm.Location = New-Object System.Drawing.Point(($nx + [int]$script:overlayDragResizeOffset[0]), ($ny + [int]$script:overlayDragResizeOffset[1]))
        }
    }
    $endDragAction = {
        param($sender, $e)
        if (-not $script:overlayDragging) { return }
        $script:overlayDragging = $false
        $sender.Capture = $false
        if ($script:overlayHwnd -ne [IntPtr]::Zero) {
            $r = [NativeCue]::GetWindowRectArr($script:overlayHwnd)
            if ($r -and $null -ne $script:overlayOrigRect) {
                $script:overlayOrigRect = @([int]$r[0], [int]$r[1], [int]$script:overlayOrigRect[2], [int]$script:overlayOrigRect[3])
            }
        }
    }
    $ov.DragHandle.Add_MouseDown($startDragAction)
    $ov.DragHandle.Add_MouseMove($moveDragAction)
    $ov.DragHandle.Add_MouseUp($endDragAction)
    $ov.DragHandle.Add_MouseCaptureChanged({ param($s, $e) if (-not $s.Capture) { $script:overlayDragging = $false } })
    $ov.Add_MouseDown($startDragAction)
    $ov.Add_MouseMove($moveDragAction)
    $ov.Add_MouseUp($endDragAction)
    $ov.Add_MouseCaptureChanged({ param($s, $e) if (-not $s.Capture) { $script:overlayDragging = $false } })

    $rz.Add_MouseDown({
        param($sender, $e)
        if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
        $h = $script:overlayHwnd
        if ($h -eq [IntPtr]::Zero -or -not $script:overlayCompact) { return }
        $r = [NativeCue]::GetWindowRectArr($h)
        if (-not $r) { return }
        $sw = [int]($r[2] - $r[0])
        $sh = [int]($r[3] - $r[1])
        if ($sw -le 0 -or $sh -le 0) { return }
        $mp = [System.Windows.Forms.Control]::MousePosition
        $script:overlayResizing = $true
        $script:overlayResizeStartMouse = @([int]$mp.X, [int]$mp.Y)
        $script:overlayResizeStartWin = @([int]$r[0], [int]$r[1], $sw, $sh)
        $script:overlayResizeLastBounds = @([int]$r[0], [int]$r[1], $sw, $sh)
        $asp = Get-VideoAspect $h
        if ($asp -le 0) { $asp = [double]$sw / [double]$sh }
        $script:overlayResizeAspect = [double]$asp
        $sender.Capture = $true
    })
    $rz.Add_MouseMove({
        param($sender, $e)
        if (-not $script:overlayResizing) { return }
        $h = $script:overlayHwnd
        if ($h -eq [IntPtr]::Zero) { return }
        $mp = [System.Windows.Forms.Control]::MousePosition
        $dx = [int]$mp.X - [int]$script:overlayResizeStartMouse[0]
        $dy = [int]$mp.Y - [int]$script:overlayResizeStartMouse[1]
        $wx = [int]$script:overlayResizeStartWin[0]
        $wy = [int]$script:overlayResizeStartWin[1]
        $wa = [System.Windows.Forms.Screen]::FromHandle($h).WorkingArea
        $corner = [string]$script:overlayResizeCorner
        if (-not $corner) { $corner = 'SE' }
        $sz = Get-ProportionalResizeBounds `
            -StartWidth ([int]$script:overlayResizeStartWin[2]) `
            -StartHeight ([int]$script:overlayResizeStartWin[3]) `
            -DeltaX $dx -DeltaY $dy `
            -Aspect $script:overlayResizeAspect `
            -WinX $wx -WinY $wy `
            -WorkLeft ([int]$wa.Left) -WorkTop ([int]$wa.Top) `
            -WorkRight ([int]$wa.Right) -WorkBottom ([int]$wa.Bottom) `
            -Corner $corner
        if ($script:overlayResizeLastBounds -and [int]$script:overlayResizeLastBounds[0] -eq $sz.X -and [int]$script:overlayResizeLastBounds[1] -eq $sz.Y -and [int]$script:overlayResizeLastBounds[2] -eq $sz.Width -and [int]$script:overlayResizeLastBounds[3] -eq $sz.Height) { return }
        $script:overlayResizeLastBounds = @($sz.X, $sz.Y, $sz.Width, $sz.Height)
        [NativeCue]::SetWindowBoundsNoFrame($h, $sz.X, $sz.Y, $sz.Width, $sz.Height)
        $rzW = $script:overlayResizeForm.Width
        $rzH = $script:overlayResizeForm.Height
        $rzX = if ($corner -eq 'NW' -or $corner -eq 'SW') { $sz.X + 4 } else { $sz.X + $sz.Width - $rzW - 4 }
        $rzY = if ($corner -eq 'NW' -or $corner -eq 'NE') { $sz.Y + 4 } else { $sz.Y + $sz.Height - $rzH - 4 }
        $script:overlayResizeForm.Location = New-Object System.Drawing.Point($rzX, $rzY)
        if ($script:overlayShown -and $script:overlayForm) {
            $bx = $sz.X + [int](($sz.Width - $script:overlayForm.Width) / 2)
            if ($bx -lt $sz.X) { $bx = $sz.X }
            $by = [Math]::Max($sz.Y, [int]$wa.Top) + 6
            $script:overlayForm.Location = New-Object System.Drawing.Point($bx, $by)
        }
    })
    $rz.Add_MouseUp({
        param($sender, $e)
        if (-not $script:overlayResizing) { return }
        $script:overlayResizing = $false
        $sender.Capture = $false
        $script:overlaySizeIndex = 0
        if ($script:overlayHwnd -ne [IntPtr]::Zero) {
            $r = [NativeCue]::GetWindowRectArr($script:overlayHwnd)
            if ($r) {
                $script:overlayOrigRect = @([int]$r[0], [int]$r[1], [int]($r[2] - $r[0]), [int]($r[3] - $r[1]))
            }
        }
        Update-OverlayButtons
    })
    $rz.Add_MouseCaptureChanged({ param($s, $e) if (-not $s.Capture) { $script:overlayResizing = $false } })

    $ov.BtnPin.Add_Click({
        $h = $script:overlayHwnd
        if ($script:overlayCompact -or $h -eq [IntPtr]::Zero) { return }
        $want = -not [bool]$script:overlayTop
        [void][NativeCue]::SetWindowTopmost($h, $want)
        if ($want) { Restore-OverlayZOrder }
        $script:overlayTop = $want
        $script:alwaysOnTop = $want
        Write-AppLog -Component 'overlay' -Message ("顶栏切换置顶: alwaysOnTop=" + $want)
        Update-OverlayButtons
        Save-WindowOptions
    })

    $ov.BtnCompact.Add_Click({
        $h = $script:overlayHwnd
        if ($h -eq [IntPtr]::Zero) { return }
        if (-not $script:overlayCompact) {
            $style = [NativeCue]::GetWindowStyle($h)
            if ($style -ne 0) { $script:overlayPrevStyle = $style }
            [void](Apply-CompactWindowStyle -h $h -PreserveCurrent)
            Restore-OverlayZOrder
            $script:overlayCompact = $true
            $script:overlayTop = $true
            $script:compactMode = $true
        } else {
            $baseTop = [bool]$script:alwaysOnTop
            $r = [NativeCue]::GetWindowRectArr($h)
            $ci = [NativeCue]::GetClientInfoArr($h)
            $targetCw = 0
            $targetCh = 0
            if ($ci -and $ci[0] -gt 0 -and $ci[1] -gt 0) { $targetCw = [int]$ci[0]; $targetCh = [int]$ci[1] }
            elseif ($r) { $targetCw = [int]($r[2] - $r[0]); $targetCh = [int]($r[3] - $r[1]) }
            $restoreStyle = if ($script:overlayPrevStyle -ne 0 -and (($script:overlayPrevStyle -band 0x00C00000) -eq 0x00C00000)) {
                [uint32]$script:overlayPrevStyle
            } else {
                [NativeCue]::MakeWindowedStyle([NativeCue]::GetWindowStyle($h))
            }
            [NativeCue]::SetWindowStyle($h, $restoreStyle)
            if ($r -and $targetCw -gt 0 -and $targetCh -gt 0) {
                $ow0 = [int]($r[2] - $r[0])
                $oh0 = [int]($r[3] - $r[1])
                [NativeCue]::ApplyWindowBounds($h, [int]$r[0], [int]$r[1], $ow0, $oh0, $baseTop)
                # 窗口样式恢复后补回标题栏/边框占用的外框，保持视频画面原地与尺寸不变
                $ci2 = [NativeCue]::GetClientInfoArr($h)
                $fw = 0; $fh = 0; $ox = 0; $oy = 0
                if ($ci2 -and $ci2[0] -gt 0 -and $ci2[1] -gt 0) {
                    $fw = $ow0 - [int]$ci2[0]
                    $fh = $oh0 - [int]$ci2[1]
                    $ox = [int]$ci2[2]
                    $oy = [int]$ci2[3]
                }
                $wa = [System.Windows.Forms.Screen]::FromHandle($h).WorkingArea
                $rb = Get-WindowedRestoreBounds `
                    -CompactX ([int]$r[0]) -CompactY ([int]$r[1]) `
                    -ClientWidth $targetCw -ClientHeight $targetCh `
                    -FrameWidth $fw -FrameHeight $fh `
                    -ClientOffsetX $ox -ClientOffsetY $oy `
                    -WorkLeft ([int]$wa.Left) -WorkTop ([int]$wa.Top) -WorkRight ([int]$wa.Right) -WorkBottom ([int]$wa.Bottom)
                [NativeCue]::ApplyWindowBounds($h, $rb.X, $rb.Y, $rb.Width, $rb.Height, $baseTop)
            } else {
                [void][NativeCue]::SetWindowTopmost($h, $baseTop)
            }
            Apply-LightWindowChrome $h
            $script:overlayChromeHwnd = $h
            if ($script:overlayResizeShown -and $script:overlayResizeForm) {
                $script:overlayResizeForm.Hide()
                $script:overlayResizeShown = $false
                $script:overlayResizeHideAt = $null
            }
            if ($baseTop) { Restore-OverlayZOrder }
            $script:overlayCompact = $false
            $script:overlayTop = $baseTop
            $script:compactMode = $false
        }
        $rNow = [NativeCue]::GetWindowRectArr($h)
        if ($rNow) {
            $script:overlayOrigRect = @([int]$rNow[0], [int]$rNow[1], [int]($rNow[2] - $rNow[0]), [int]($rNow[3] - $rNow[1]))
        }
        $script:overlaySizeIndex = 0
        Write-AppLog -Component 'overlay' -Message ("顶栏切换精简: compact=" + $script:overlayCompact)
        Update-OverlayButtons
        Save-WindowOptions
    })

    $ov.BtnSize.Add_Click({
        $h = $script:overlayHwnd
        if ($h -eq [IntPtr]::Zero) { return }
        $r = [NativeCue]::GetWindowRectArr($h)
        if (-not $r) { return }
        $curW = [int]($r[2] - $r[0])
        $curH = [int]($r[3] - $r[1])
        if ($null -eq $script:overlayOrigRect) {
            $script:overlayOrigRect = @([int]$r[0], [int]$r[1], $curW, $curH)
        }
        $aspect = Get-VideoAspect $h
        $fw = 0
        $fh = 0
        $ci = [NativeCue]::GetClientInfoArr($h)
        if ($ci -and $ci[0] -gt 0 -and $ci[1] -gt 0) {
            $fw = [int]($curW - $ci[0])
            $fh = [int]($curH - $ci[1])
            if ($fw -lt 0) { $fw = 0 }
            if ($fh -lt 0) { $fh = 0 }
        }
        $wa = [System.Windows.Forms.Screen]::FromHandle($h).WorkingArea
        $maxCw = [int]($wa.Right - $wa.Left) - $fw
        $maxCh = [int]($wa.Bottom - $wa.Top) - $fh
        if ($maxCw -lt 1) { $maxCw = 1 }
        if ($maxCh -lt 1) { $maxCh = 1 }

        $idx = [int]$script:overlaySizeIndex
        $ox = [int]$r[0]; $oy = [int]$r[1]; $ow = $curW; $oh = $curH
        for ($step = 0; $step -lt 3; $step++) {
            if ($idx -eq 0) { $idx = 1 } elseif ($idx -eq 1) { $idx = 2 } else { $idx = 0 }
            if ($idx -eq 0) {
                $ox = [int]$script:overlayOrigRect[0]
                $oy = [int]$script:overlayOrigRect[1]
                $ow = [int]$script:overlayOrigRect[2]
                $oh = [int]$script:overlayOrigRect[3]
            } else {
                # 预设只固定目标高度，宽度按视频比例（当前客户区比例）推导，避免留黑边
                $ch = if ($idx -eq 1) { 960 } else { 1280 }
                $cw = if ($aspect -gt 0) { [int][Math]::Floor($ch * $aspect) } elseif ($idx -eq 1) { 540 } else { 720 }
                if ($cw -gt $maxCw -or $ch -gt $maxCh) {
                    $scale = [double]$maxCw / [double]$cw
                    $scaleH = [double]$maxCh / [double]$ch
                    if ($scaleH -lt $scale) { $scale = $scaleH }
                    $cw = [int][Math]::Floor($cw * $scale)
                    $ch = [int][Math]::Floor($ch * $scale)
                    if ($cw -lt 1) { $cw = 1 }
                    if ($ch -lt 1) { $ch = 1 }
                }
                $ow = $cw + $fw
                $oh = $ch + $fh
                $ox = [int]$r[0]; $oy = [int]$r[1]
                if ($ox + $ow -gt $wa.Right) { $ox = [int]$wa.Right - $ow }
                if ($oy + $oh -gt $wa.Bottom) { $oy = [int]$wa.Bottom - $oh }
                if ($ox -lt $wa.Left) { $ox = [int]$wa.Left }
                if ($oy -lt $wa.Top) { $oy = [int]$wa.Top }
            }
            # 若目标尺寸与当前窗口几乎一致（如横屏在 960 档已触顶 1920 宽），跳过重复档位避免空点
            if ([Math]::Abs($ow - $curW) -gt 2 -or [Math]::Abs($oh - $curH) -gt 2) { break }
        }
        $topmost = [bool]$script:overlayTop
        [NativeCue]::ApplyWindowBounds($h, $ox, $oy, $ow, $oh, $topmost)
        if ($topmost) { Restore-OverlayZOrder }
        $script:overlaySizeIndex = $idx
        Write-AppLog -Component 'overlay' -Message ("顶栏切换尺寸: index={0} size={1}x{2}" -f $idx, $ow, $oh)
        Update-OverlayButtons
    })
    $rz.Add_MouseCaptureChanged({ param($s, $e) if (-not $s.Capture) { $script:overlayResizing = $false } })

    $ov.BtnShot.Add_Click({
        $h = $script:overlayHwnd
        if ($h -eq [IntPtr]::Zero) { return }
        $shotDir = Join-Path $dataDir 'screenshots'
        try {
            if (-not (Test-Path -LiteralPath $shotDir)) { New-Item -ItemType Directory -Path $shotDir -Force | Out-Null }
        } catch {}
        $shotPath = Join-Path $shotDir ('scrcpy_' + (Get-Date).ToString('yyyyMMdd_HHmmss_fff') + '.png')
        $ok = $false
        try { $ok = [OverlayDraw]::CaptureWindow($h, $shotPath, $true) } catch { $ok = $false }
        if ($ok) {
            Write-AppLog -Component 'overlay' -Message ("截屏已保存: " + $shotPath)
            $ov.BtnShot.Checked = $true
            $script:overlayShotUntil = [datetime]::UtcNow.AddMilliseconds(1200)
            try { if ($script:overlayTip) { $script:overlayTip.Show((T 'ov.shot_ok'), $ov.BtnShot, 0, ($ov.BtnShot.Height + 6), 1500) } } catch {}
        } else {
            Write-AppLog -Level WARN -Component 'overlay' -Message ("截屏失败: hwnd=" + $h)
            try { if ($script:overlayTip) { $script:overlayTip.Show((T 'ov.shot_fail'), $ov.BtnShot, 0, ($ov.BtnShot.Height + 6), 1800) } } catch {}
        }
    })

    # 单托盘策略：悬浮顶栏不再创建重复的系统托盘图标，右键菜单直接挂在顶栏本身
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $miReconnect = $menu.Items.Add((T 'ov.menu_reconn'))
    $miQuality = New-Object System.Windows.Forms.ToolStripMenuItem((T 'ov.menu_quality'))
    [void]$menu.Items.Add($miQuality)
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $miClose = $menu.Items.Add((T 'ov.menu_close'))
    $ov.ContextMenuStrip = $menu
    $ov.DragHandle.ContextMenuStrip = $menu
    $ov.BtnPin.ContextMenuStrip = $menu
    $ov.BtnCompact.ContextMenuStrip = $menu
    $ov.BtnSize.ContextMenuStrip = $menu
    $ov.BtnShot.ContextMenuStrip = $menu
    $script:overlayMenu = $menu
    $script:overlayQualityMenu = $miQuality
    $script:overlayMenuHideAt = $null
    $script:overlayShotUntil = $null

    $script:overlayReconnectAction = {
        param([string]$Reason = '顶栏菜单触发重连')
        $allSess = @(Get-ActiveSessions -NoCleanup)
        $sess = $allSess | Where-Object { [int]$_.ProcessId -eq [int]$script:overlayProcId } | Select-Object -First 1
        if (-not $sess) {
            try { if ($script:overlayTip -and $script:overlayForm) { $script:overlayTip.Show((T 'ov.no_session'), $script:overlayForm, 0, ($script:overlayForm.Height + 6), 2000) } } catch {}
            return $false
        }
        Write-AppLog -Component 'overlay' -Message ("{0}: pid={1} kind={2} pkg={3}" -f $Reason, $sess.ProcessId, $sess.Kind, $sess.Package)
        $ok = $false
        if ($sess.Kind -eq 'single') {
            $serial = $sess.Serial
            $devs = @(Get-AdbDevices)
            if (-not $serial -or $devs -notcontains $serial) { $serial = Get-DeviceSerial }
            if ($serial) { $ok = [bool](Start-SingleApp $serial $sess.Package $sess.Title) }
        } elseif ($sess.Kind -eq 'usb-full') {
            $ok = [bool](Start-FullScreen 'usb')
        } elseif ($sess.Kind -eq 'wifi-full') {
            $ok = [bool](Start-FullScreen 'wifi')
        }
        if (-not $ok) {
            try { if ($script:overlayTip -and $script:overlayForm) { $script:overlayTip.Show((T 'ov.reconn_fail'), $script:overlayForm, 0, ($script:overlayForm.Height + 6), 2200) } } catch {}
        }
        return $ok
    }

    $script:overlayPresetItems = @()
    foreach ($preset in @(Get-StreamPresetList -Lang $script:uiLang)) {
        $pi = New-Object System.Windows.Forms.ToolStripMenuItem($preset.Label)
        $pi.Tag = $preset
        $pi.Add_Click({
            param($sender, $e)
            $p = $sender.Tag
            if (-not $p) { return }
            if ($sender.Checked) { return }
            try {
                Set-StreamOptionsInConfig -ConfigFile $configFile -MaxFps ([int]$p.MaxFps) -VideoCodec ([string]$p.VideoCodec) -WifiVideoBuffer ([int]$p.WifiVideoBuffer)
                $script:maxFps = [int]$p.MaxFps
                $script:videoCodec = [string]$p.VideoCodec
                $script:wifiVideoBuffer = [int]$p.WifiVideoBuffer
                Write-AppLog -Component 'overlay' -Message ("切换画质档位: id={0} maxFps={1} codec={2} wifiBuf={3}" -f $p.Id, $p.MaxFps, $p.VideoCodec, $p.WifiVideoBuffer)
            } catch {
                Write-AppLog -Level ERROR -Component 'config' -Message ("保存画质档位失败: " + $_.Exception.Message)
                try { if ($script:overlayTip -and $script:overlayForm) { $script:overlayTip.Show((T 'ov.quality_fail'), $script:overlayForm, 0, ($script:overlayForm.Height + 6), 2200) } } catch {}
                return
            }
            [void](& $script:overlayReconnectAction ("切换画质档位(" + $p.Id + ")并重连"))
        })
        [void]$miQuality.DropDownItems.Add($pi)
        $script:overlayPresetItems += $pi
    }
    $script:overlayQualityCustom = New-Object System.Windows.Forms.ToolStripMenuItem((T 'ov.custom_label'))
    $script:overlayQualityCustom.Enabled = $false
    $script:overlayQualityCustom.Visible = $false
    [void]$miQuality.DropDownItems.Add($script:overlayQualityCustom)

    $menu.Add_Opening({
        $prevLang = $script:uiLang
        Sync-WindowOptionsFromConfig
        if ($script:uiLang -ne $prevLang) {
            $miReconnect.Text = T 'ov.menu_reconn'
            $miQuality.Text = T 'ov.menu_quality'
            $miClose.Text = T 'ov.menu_close'
            $presetsNow = @(Get-StreamPresetList -Lang $script:uiLang)
            for ($piIdx = 0; $piIdx -lt $script:overlayPresetItems.Count; $piIdx++) {
                $piItem = $script:overlayPresetItems[$piIdx]
                if ($piItem -and $piItem.Tag) {
                    $pMatch = $presetsNow | Where-Object { [string]$_.Id -eq [string]$piItem.Tag.Id } | Select-Object -First 1
                    if ($pMatch) { $piItem.Text = [string]$pMatch.Label }
                }
            }
            if ($script:overlayTip -and $script:overlayForm) {
                $script:overlayTip.SetToolTip($script:overlayForm.DragHandle, (T 'ov.drag_tip'))
            }
            if ($script:overlayTip -and $script:overlayResizeForm) {
                $script:overlayTip.SetToolTip($script:overlayResizeForm, (T 'ov.resize_tip'))
            }
            Update-OverlayButtons
        }
        $activeId = Resolve-StreamPresetId -MaxFps $script:maxFps -VideoCodec $script:videoCodec -WifiVideoBuffer $script:wifiVideoBuffer
        foreach ($pi in @($script:overlayPresetItems)) {
            $pi.Checked = ($pi.Tag -and [string]$pi.Tag.Id -eq $activeId)
        }
        if (-not $activeId) {
            $codecTxt = if ($script:videoCodec) { $script:videoCodec.ToUpper() } else { 'H264' }
            $script:overlayQualityCustom.Text = (T 'ov.custom_fmt' @($script:maxFps, $codecTxt, $script:wifiVideoBuffer))
            $script:overlayQualityCustom.Visible = $true
        } else {
            $script:overlayQualityCustom.Visible = $false
        }
    })

    $miReconnect.Add_Click({
        [void](& $script:overlayReconnectAction '顶栏菜单触发重连')
    })

    $miClose.Add_Click({
        $tp = Get-Process -Id $script:overlayProcId -ErrorAction SilentlyContinue
        if ($tp -and $tp.ProcessName -eq 'scrcpy') {
            try {
                if ($script:overlayProcStart -gt 0 -and [Math]::Abs($tp.StartTime.ToUniversalTime().Ticks - [int64]$script:overlayProcStart) -gt 20000000) { return }
            } catch { return }
            $tp.Refresh()
            if ($tp.MainWindowHandle -ne [IntPtr]::Zero) {
                [void][NativeCue]::PostMessage($tp.MainWindowHandle, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
            }
            for ($i = 0; $i -lt 15; $i++) {
                if ($tp.HasExited) { break }
                Start-Sleep -Milliseconds 100
            }
            if (-not $tp.HasExited) {
                # 通过已校验身份的 Process 对象强杀，避免再次按 PID 查找期间 PID 复用误杀
                try { $tp.Kill() } catch {}
            }
            try { [void]$tp.WaitForExit(2000) } catch {}
        }
    })

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 120
    $timer.Add_Tick({
        $tp = Get-Process -Id $script:overlayProcId -ErrorAction SilentlyContinue
        if (-not $tp -or $tp.ProcessName -ne 'scrcpy') { Stop-OverlayResident; return }
        try {
            if ($script:overlayProcStart -gt 0 -and [Math]::Abs($tp.StartTime.ToUniversalTime().Ticks - [int64]$script:overlayProcStart) -gt 20000000) { Stop-OverlayResident; return }
        } catch { Stop-OverlayResident; return }
        $tp.Refresh()
        $h = $tp.MainWindowHandle
        if ($h -eq [IntPtr]::Zero) {
            if ($script:overlayShown) { $script:overlayForm.Hide(); $script:overlayShown = $false }
            if ($script:overlayResizeShown -and $script:overlayResizeForm) { $script:overlayResizeForm.Hide(); $script:overlayResizeShown = $false }
            return
        }
        if ($script:overlayDragging -or $script:overlayResizing) { return }
        $script:overlayHwnd = $h
        if ($h -ne $script:overlayChromeHwnd) {
            Apply-LightWindowChrome $h
            $script:overlayChromeHwnd = $h
        }
        if ($script:overlayCompact -and -not $script:overlayCompactStyled) {
            $st = [NativeCue]::GetWindowStyle($h)
            if (($st -band 0x00C00000) -eq 0x00C00000) {
                $sz = @(Apply-CompactWindowStyle $h)
                $sw2 = if ($sz.Count -ge 2) { [int]$sz[0] } else { 0 }
                $sh2 = if ($sz.Count -ge 2) { [int]$sz[1] } else { 0 }
                Write-AppLog -Component 'overlay' -Message ("精简窗口: 已应用无边框 {0}x{1} pid={2}" -f $sw2, $sh2, $script:overlayProcId)
            }
            $script:overlayCompactStyled = $true
        }
        if ([NativeCue]::IsWindowMinimized($h) -or -not [NativeCue]::IsWindowShown($h)) {
            if ($script:overlayShown) { $script:overlayForm.Hide(); $script:overlayShown = $false }
            if ($script:overlayResizeShown -and $script:overlayResizeForm) { $script:overlayResizeForm.Hide(); $script:overlayResizeShown = $false }
            return
        }
        $wantTop = [bool]$script:overlayTop -or [bool]$script:overlayCompact
        if ($wantTop -ne [NativeCue]::IsTopmostWindow($h)) {
            [void][NativeCue]::SetWindowTopmost($h, $wantTop)
        }
        $r = [NativeCue]::GetWindowRectArr($h)
        if (-not $r) { return }
        $wl = [int]$r[0]; $wt = [int]$r[1]; $wr = [int]$r[2]; $wb = [int]$r[3]
        # 顶栏贴内容区（客户区）顶部显示，避免压住普通窗口的标题栏；精简无边框时客户区即整个窗口
        $ci = [NativeCue]::GetClientInfoArr($h)
        $cl = $wl; $ct = $wt; $cr = $wr
        if ($ci -and $ci[0] -gt 0 -and $ci[1] -gt 0) {
            $cl = $wl + [int]$ci[2]
            $ct = $wt + [int]$ci[3]
            $cr = $cl + [int]$ci[0]
        }
        $sb = [System.Windows.Forms.Screen]::FromHandle($h).Bounds
        $visTop = [Math]::Max($ct, [int]$sb.Top)
        $visLeft = [Math]::Max($cl, [int]$sb.Left)
        $visRight = [Math]::Min($cr, [int]$sb.Right)
        if ($visLeft -gt $visRight) { return }
        $bw = $script:overlayForm.Width
        $bh = $script:overlayForm.Height
        $bx = $cl + [int](($cr - $cl - $bw) / 2)
        if ($bx -lt $cl) { $bx = $cl }
        if ($bx + $bw -gt [int]$sb.Right) { $bx = [int]$sb.Right - $bw }
        if ($bx -lt [int]$sb.Left) { $bx = [int]$sb.Left }
        $by = $visTop + 6
        $cur = $script:overlayForm.Location
        if ($cur.X -ne $bx -or $cur.Y -ne $by) {
            $script:overlayForm.Location = New-Object System.Drawing.Point($bx, $by)
        }
        if ($script:overlayShown) {
            $barCenterX = $bx + [int]($bw / 2)
            $barCenterY = $by + [int]($bh / 2)
            if (-not [NativeCue]::IsPointOverWindow($script:overlayForm.Handle, $barCenterX, $barCenterY)) {
                [void][NativeCue]::SetWindowTopmost($script:overlayForm.Handle, $true)
            }
        }
        $c = [NativeCue]::GetCursorPosArr()
        if (-not $c) { return }
        $cx = [int]$c[0]; $cy = [int]$c[1]
        $inBar = $script:overlayShown -and $cx -ge $bx -and $cx -le ($bx + $bw) -and $cy -ge $by -and $cy -le ($by + $bh)
        # 顶部感应热区 14px（贴内容区顶部，悬停即显示顶栏；精简模式左右各让出 32px 给左上/右上缩放角标）
        $bandLeft = $visLeft
        $bandRight = $visRight
        if ($script:overlayCompact -and ($visRight - $visLeft) -gt 100) {
            $bandLeft = $visLeft + 32
            $bandRight = $visRight - 32
        }
        $inBand = ($cy -ge $visTop -and $cy -le ($visTop + 14) -and $cx -ge $bandLeft -and $cx -le $bandRight -and [NativeCue]::IsPointOverWindow($h, $cx, $cy))
        $hintAuto = $false
        if ($script:overlayHintPending) {
            $script:overlayHintPending = $false
            $script:overlayHintUntil = [datetime]::UtcNow.AddMilliseconds(2200)
            $hintAuto = $true
            try {
                if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Path $dataDir -Force | Out-Null }
                [System.IO.File]::WriteAllText($script:overlayHintMarker, (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), (New-Object System.Text.UTF8Encoding($false)))
            } catch {}
            Write-AppLog -Component 'overlay' -Message '首次悬浮顶栏提示: 自动展示 2.2 秒'
            try {
                if ($script:overlayTip -and $script:overlayForm) {
                    $script:overlayTip.Show((T 'ov.first_hint'), $script:overlayForm, 0, ($script:overlayForm.Height + 6), 3000)
                }
            } catch {}
        }
        if ($null -ne $script:overlayShotUntil -and [datetime]::UtcNow -ge $script:overlayShotUntil) {
            $script:overlayShotUntil = $null
            if ($script:overlayForm) { $script:overlayForm.BtnShot.Checked = $false }
        }
        $hintHold = ($null -ne $script:overlayHintUntil -and [datetime]::UtcNow -lt $script:overlayHintUntil)
        if ($null -ne $script:overlayHintUntil -and -not $hintHold) { $script:overlayHintUntil = $null }
        $menuOpen = ($null -ne $script:overlayMenu -and $script:overlayMenu.Visible)
        if ($menuOpen) {
            $inMenuArea = $inBar
            if (-not $inMenuArea) {
                $mb = $script:overlayMenu.Bounds
                if ($cx -ge ($mb.Left - 12) -and $cx -le ($mb.Right + 12) -and $cy -ge ($mb.Top - 12) -and $cy -le ($mb.Bottom + 12)) {
                    $inMenuArea = $true
                }
            }
            if (-not $inMenuArea -and $script:overlayQualityMenu -and $script:overlayQualityMenu.HasDropDownItems -and $script:overlayQualityMenu.DropDown.Visible) {
                $db = $script:overlayQualityMenu.DropDown.Bounds
                if ($cx -ge ($db.Left - 12) -and $cx -le ($db.Right + 12) -and $cy -ge ($db.Top - 12) -and $cy -le ($db.Bottom + 12)) {
                    $inMenuArea = $true
                }
            }
            if ($inMenuArea) {
                $script:overlayMenuHideAt = $null
            } else {
                if ($null -eq $script:overlayMenuHideAt) {
                    $script:overlayMenuHideAt = [datetime]::UtcNow.AddMilliseconds(450)
                } elseif ([datetime]::UtcNow -ge $script:overlayMenuHideAt) {
                    try { $script:overlayMenu.Close() } catch {}
                    $script:overlayMenuHideAt = $null
                    $menuOpen = $false
                }
            }
        } else {
            $script:overlayMenuHideAt = $null
        }
        $shotHold = ($null -ne $script:overlayShotUntil)
        if ($inBar -or $inBand -or $hintAuto -or $hintHold -or $menuOpen -or $shotHold) {
            $script:overlayHideAt = $null
            if (-not $script:overlayShown) {
                $script:overlayForm.Location = New-Object System.Drawing.Point($bx, $by)
                $script:overlayForm.Show()
                $script:overlayShown = $true
                try { [void][NativeCue]::SetWindowTopmost($script:overlayForm.Handle, $true) } catch {}
            }
        } elseif ($script:overlayShown) {
            if ($null -eq $script:overlayHideAt) {
                $script:overlayHideAt = [datetime]::UtcNow.AddMilliseconds(350)
            } elseif ([datetime]::UtcNow -ge $script:overlayHideAt) {
                $script:overlayForm.Hide()
                $script:overlayShown = $false
                $script:overlayHideAt = $null
            }
        }
        # 精简模式下四角悬停缩放角标（复用 1 个角标窗体；非精简模式使用系统原生边缘缩放）
        if ($script:overlayCompact -and $script:overlayResizeForm) {
            $rzW = $script:overlayResizeForm.Width
            $rzH = $script:overlayResizeForm.Height
            $hitCorner = ''
            if (-not $inBar -and [NativeCue]::IsPointOverWindow($h, $cx, $cy)) {
                if ($cx -ge ($wr - 52) -and $cx -le $wr -and $cy -ge ($wb - 52) -and $cy -le $wb) { $hitCorner = 'SE' }
                elseif ($cx -ge $wl -and $cx -le ($wl + 52) -and $cy -ge ($wb - 52) -and $cy -le $wb) { $hitCorner = 'SW' }
                elseif ($cx -ge $wl -and $cx -le ($wl + 40) -and $cy -ge $wt -and $cy -le ($wt + 40)) { $hitCorner = 'NW' }
                elseif ($cx -ge ($wr - 40) -and $cx -le $wr -and $cy -ge $wt -and $cy -le ($wt + 40)) { $hitCorner = 'NE' }
            }
            if ($hitCorner) {
                $script:overlayResizeCorner = $hitCorner
                $script:overlayResizeForm.Corner = $hitCorner
            }
            $curCorner = if ($script:overlayResizeCorner) { [string]$script:overlayResizeCorner } else { 'SE' }
            $rzX = if ($curCorner -eq 'NW' -or $curCorner -eq 'SW') { $wl + 4 } else { $wr - $rzW - 4 }
            $rzY = if ($curCorner -eq 'NW' -or $curCorner -eq 'NE') { $wt + 4 } else { $wb - $rzH - 4 }
            if ($rzX -lt $wl) { $rzX = $wl }
            if ($rzY -lt $wt) { $rzY = $wt }
            $rzCur = $script:overlayResizeForm.Location
            if ($rzCur.X -ne $rzX -or $rzCur.Y -ne $rzY) {
                $script:overlayResizeForm.Location = New-Object System.Drawing.Point($rzX, $rzY)
            }
            $inRz = $script:overlayResizeShown -and $cx -ge $rzX -and $cx -le ($rzX + $rzW) -and $cy -ge $rzY -and $cy -le ($rzY + $rzH)
            if ($inRz -or $hitCorner) {
                $script:overlayResizeHideAt = $null
                if (-not $script:overlayResizeShown) {
                    $script:overlayResizeForm.Location = New-Object System.Drawing.Point($rzX, $rzY)
                    $script:overlayResizeForm.Show()
                    $script:overlayResizeShown = $true
                    try { [void][NativeCue]::SetWindowTopmost($script:overlayResizeForm.Handle, $true) } catch {}
                } else {
                    $rzCx = $rzX + [int]($rzW / 2)
                    $rzCy = $rzY + [int]($rzH / 2)
                    if (-not [NativeCue]::IsPointOverWindow($script:overlayResizeForm.Handle, $rzCx, $rzCy)) {
                        try { [void][NativeCue]::SetWindowTopmost($script:overlayResizeForm.Handle, $true) } catch {}
                    }
                }
            } elseif ($script:overlayResizeShown) {
                if ($null -eq $script:overlayResizeHideAt) {
                    $script:overlayResizeHideAt = [datetime]::UtcNow.AddMilliseconds(350)
                } elseif ([datetime]::UtcNow -ge $script:overlayResizeHideAt) {
                    $script:overlayResizeForm.Hide()
                    $script:overlayResizeShown = $false
                    $script:overlayResizeHideAt = $null
                }
            }
        } elseif ($script:overlayResizeShown -and $script:overlayResizeForm) {
            $script:overlayResizeForm.Hide()
            $script:overlayResizeShown = $false
            $script:overlayResizeHideAt = $null
        }
    })
    $script:overlayTimer = $timer

    Update-OverlayButtons
    $timer.Start()
    [System.Windows.Forms.Application]::Run($script:overlayCtx)

    if ($script:overlayTimer) { try { $script:overlayTimer.Dispose() } catch {} }
    if ($script:overlayTip) { try { $script:overlayTip.Dispose() } catch {} }
    if ($script:overlayMenu) { try { $script:overlayMenu.Dispose() } catch {} }
    if ($script:overlayForm) { try { $script:overlayForm.Dispose() } catch {} }
    $script:overlayTimer = $null
    $script:overlayTip = $null
    $script:overlayMenu = $null
    $script:overlayQualityMenu = $null
    $script:overlayMenuHideAt = $null
    $script:overlayPresetItems = @()
    $script:overlayQualityCustom = $null
    $script:overlayReconnectAction = $null
    $script:overlayForm = $null
    $script:overlayCtx = $null
}

function Start-OverlayWatcher([int]$procId) {
    if ($procId -le 0) { return }
    try {
        $ticks = [int64]0
        try {
            $tp = Get-Process -Id $procId -ErrorAction Stop
            if ($tp -and $tp.ProcessName -eq 'scrcpy') { $ticks = $tp.StartTime.ToUniversalTime().Ticks }
        } catch {}
        if ($ticks -le 0) {
            Write-AppLog -Level WARN -Component 'overlay' -Message ("目标进程身份无法确认，跳过派生悬浮顶栏控制器: targetPid=" + $procId)
            return
        }
        $psArgs = @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $PSCommandPath + '"'), '-OverlayWatch', [string]$procId, '-OverlayTicks', [string]$ticks)
        $p = Start-Process -FilePath $script:psExePath -ArgumentList $psArgs -WindowStyle Hidden -PassThru
        if ($p) {
            Write-AppLog -Component 'overlay' -Message ("已派生悬浮顶栏控制器: pid={0} targetPid={1}" -f $p.Id, $procId)
        } else {
            Write-AppLog -Level WARN -Component 'overlay' -Message ("派生悬浮顶栏控制器失败: 未返回进程 targetPid=" + $procId)
        }
    } catch {
        Write-AppLog -Level ERROR -Component 'overlay' -Message ("派生悬浮顶栏控制器异常: " + $_.Exception.Message + " targetPid=" + $procId)
    }
}

if ($OverlayWatch -gt 0) {
    $owTarget = Get-Process -Id $OverlayWatch -ErrorAction SilentlyContinue
    $owValid = ($owTarget -and $owTarget.ProcessName -eq 'scrcpy' -and $OverlayTicks -gt 0)
    if ($owValid) {
        try {
            $owTicks = $owTarget.StartTime.ToUniversalTime().Ticks
            if ([Math]::Abs($owTicks - [int64]$OverlayTicks) -gt 20000000) { $owValid = $false }
        } catch { $owValid = $false }
    }
    if (-not $owValid) {
        Write-AppLog -Level WARN -Component 'overlay' -Message ("OverlayWatch 目标无效: pid=" + $OverlayWatch)
        exit 0
    }
    Start-OverlayWatch $OverlayWatch $OverlayTicks
    exit 0
}

if ($RefreshCache) {
    Write-AppLog -Component 'refresh' -Message 'RefreshCache: 开始刷新缓存'
    $s = Get-DeviceSerial
    if (-not $s) { Write-AppLog -Level WARN -Component 'refresh' -Message 'RefreshCache: 未找到设备 (exit 2)'; exit 2 }
    $apps = @(Load-AppData $s)
    if ($apps.Count -eq 0) { Write-AppLog -Level WARN -Component 'refresh' -Message 'RefreshCache: 未读取到应用 (exit 3)'; exit 3 }
    Save-Cache $s $apps
    Write-AppLog -Component 'refresh' -Message ("RefreshCache: 完成，共 {0} 个应用" -f $apps.Count)
    exit 0
}

if ($AutoPick) {
    if ($DryRun) {
        $devs = @(Get-AdbDevices)
        $usb = @($devs | Where-Object { -not (Test-IsWirelessSerial -Serial $_) } | Select-Object -First 1)
        $serialVal = if ($usb.Count -gt 0) { [string]$usb[0] } elseif ($tcpip) { $tcpip } else { 'DRYRUN_DEVICE' }
        $title = $AutoPick
        $cached = Read-Cache
        if ($cached) {
            $hit = $cached.Apps | Where-Object { $_.Package -eq $AutoPick } | Select-Object -First 1
            if ($hit) { $title = $hit.Label }
        }
        $dryExisting = @(Get-ActiveSessions -NoCleanup)
        $dryNoAudio = Test-ShouldMuteNewSession -ExistingSessions $dryExisting -TargetKind 'single' -TargetPackage $AutoPick
        try {
            $argList = @(Build-SingleAppArgs -Serial $serialVal -Package $AutoPick -Title $title -AlwaysOnTop $script:alwaysOnTop -CompactMode $script:compactMode -NoAudio:$dryNoAudio -MaxFps $script:maxFps -VideoCodec $script:videoCodec -WifiVideoBuffer $script:wifiVideoBuffer -ScreenOffTimeout $script:screenOffTimeout)
        } catch {
            Write-AppLog -Level ERROR -Component 'dryrun' -Message ("AutoPick dry-run 参数无效: " + $_.Exception.Message + " pkg=" + $AutoPick)
            Write-Output ('INVALID_ARGS ' + $_.Exception.Message)
            exit 2
        }
        $out = [pscustomobject]@{
            dryRun    = $true
            file      = $scrcpy
            serial    = $serialVal
            arguments = ($argList -join ' ')
            args      = $argList
        }
        Write-AppLog -Component 'dryrun' -Message ("AutoPick dry-run: pkg={0} serial={1} args={2}" -f $AutoPick, $serialVal, $out.arguments)
        Write-Output ($out | ConvertTo-Json -Depth 4)
        exit 0
    }
    $serial = Get-DeviceSerial
    if (-not $serial) { Write-Output 'NO_DEVICE'; exit 1 }
    $all = Load-AppData $serial
    $pick = $all | Where-Object { $_.Package -eq $AutoPick } | Select-Object -First 1
    $title = if ($pick) { $pick.Label } else { $AutoPick }
    $ok = Start-SingleApp $serial $AutoPick $title
    if ($ok -and $script:compactMode) { Set-CompactWindowBorderless ([int]$script:overlayPid) }
    if (-not $ok) {
        Write-AppLog -Level ERROR -Component 'launch' -Message ("AutoPick 启动失败: {0} | {1} | {2}" -f $AutoPick, $title, $serial)
        Write-Output ('LAUNCH_FAILED ' + $AutoPick)
        exit 2
    }
    Write-AppLog -Component 'launch' -Message ("AutoPick 已启动: {0} | {1} | {2}" -f $AutoPick, $title, $serial)
    Write-Output ('LAUNCHED ' + $AutoPick + ' | ' + $title + ' | ' + $serial)
    exit 0
}

[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

# ---------- light minimal + honey tokens ----------
$clrSurface              = [System.Drawing.Color]::FromArgb(0xFA, 0xFA, 0xFA)
$clrCard                 = [System.Drawing.Color]::FromArgb(0xFF, 0xFF, 0xFF)
$clrContainerLow         = [System.Drawing.Color]::FromArgb(0xF4, 0xF4, 0xF5)
$clrContainerBase        = [System.Drawing.Color]::FromArgb(0xF4, 0xF4, 0xF5)
$clrContainerHigh        = [System.Drawing.Color]::FromArgb(0xE4, 0xE4, 0xE7)
$clrText                 = [System.Drawing.Color]::FromArgb(0x18, 0x18, 0x1B)
$clrMuted                = [System.Drawing.Color]::FromArgb(0x71, 0x71, 0x7A)
$clrSubtle               = [System.Drawing.Color]::FromArgb(0x8A, 0x8A, 0x93)
$clrOutline              = [System.Drawing.Color]::FromArgb(0xA1, 0xA1, 0xAA)
$clrOutlineVariant       = [System.Drawing.Color]::FromArgb(0xE4, 0xE4, 0xE7)
$clrAccent               = [System.Drawing.Color]::FromArgb(0xB4, 0x53, 0x09)
$clrAccentHover          = [System.Drawing.Color]::FromArgb(0x92, 0x40, 0x0E)
$clrAccentPressed        = [System.Drawing.Color]::FromArgb(0x78, 0x35, 0x0F)
$clrOnAccent             = [System.Drawing.Color]::FromArgb(0xFF, 0xFF, 0xFF)
$clrAccentContainer      = [System.Drawing.Color]::FromArgb(0xFF, 0xF4, 0xE5)
$clrAccentContainerHover = [System.Drawing.Color]::FromArgb(0xFF, 0xEB, 0xD1)
$clrAccentContainerPress = [System.Drawing.Color]::FromArgb(0xFF, 0xE0, 0xB8)
$clrOnAccentContainer    = [System.Drawing.Color]::FromArgb(0x7C, 0x3D, 0x0A)
$clrHover                = [System.Drawing.Color]::FromArgb(0xF4, 0xF4, 0xF5)
$clrHoverPressed         = [System.Drawing.Color]::FromArgb(0xE4, 0xE4, 0xE7)
$clrSelected             = [System.Drawing.Color]::FromArgb(0xFF, 0xF7, 0xED)
$clrWarnSoft             = [System.Drawing.Color]::FromArgb(0xFF, 0xFB, 0xEB)
$clrSuccess              = [System.Drawing.Color]::FromArgb(0x16, 0xA3, 0x4A)
$clrWarning              = [System.Drawing.Color]::FromArgb(0xD9, 0x77, 0x06)
$clrError                = [System.Drawing.Color]::FromArgb(0xDC, 0x26, 0x26)
$clrErrorSoft            = [System.Drawing.Color]::FromArgb(0xFE, 0xF2, 0xF2)

# 字体：Segoe UI Variable Text → Microsoft YaHei UI；等宽 Cascadia Mono → Consolas；仅 10 / 9.5 / 9pt 三档
$script:uiFontName = 'Microsoft YaHei UI'
$script:monoFontName = 'Consolas'
try {
    $installedFamilies = (New-Object System.Drawing.Text.InstalledFontCollection).Families
    foreach ($fam in $installedFamilies) {
        if ($fam.Name -eq 'Segoe UI Variable Text') { $script:uiFontName = 'Segoe UI Variable Text' }
        if ($fam.Name -eq 'Cascadia Mono') { $script:monoFontName = 'Cascadia Mono' }
    }
} catch {}

$fontUi     = New-Object System.Drawing.Font($script:uiFontName, 9.5)
$fontUiBold = New-Object System.Drawing.Font($script:uiFontName, 9.5, [System.Drawing.FontStyle]::Bold)
$fontBtn    = New-Object System.Drawing.Font($script:uiFontName, 8.75, [System.Drawing.FontStyle]::Bold)
$fontSub    = New-Object System.Drawing.Font($script:uiFontName, 9)

if (-not ('AppListControl' -as [type])) {
$appListTypeSource = @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;
[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]

public class AppListRow {
    public string Label;
    public string Package;
    public int Count;
    public bool Pinned;
    public bool Running;
    public AppListRow(string label, string package, int count, bool pinned) : this(label, package, count, pinned, false) {}
    public AppListRow(string label, string package, int count, bool pinned, bool running) {
        Label = label;
        Package = package;
        Count = count;
        Pinned = pinned;
        Running = running;
    }
}

public class AppListControl : Control {
    private static readonly Color CardColor = Color.FromArgb(0xFF, 0xFF, 0xFF);
    private static readonly Color TextColor = Color.FromArgb(0x18, 0x18, 0x1B);
    private static readonly Color MutedColor = Color.FromArgb(0x71, 0x71, 0x7A);
    private static readonly Color OutlineColor = Color.FromArgb(0xA1, 0xA1, 0xAA);
    private static readonly Color BorderColor = Color.FromArgb(0xD4, 0xD4, 0xD8);
    private static readonly Color AccentColor = Color.FromArgb(0xB4, 0x53, 0x09);
    private static readonly Color AccentHover = Color.FromArgb(0x92, 0x40, 0x0E);
    private static readonly Color AccentPressed = Color.FromArgb(0x78, 0x35, 0x0F);
    private static readonly Color OnAccent = Color.FromArgb(0xFF, 0xFF, 0xFF);
    private static readonly Color AccentContainer = Color.FromArgb(0xFF, 0xF4, 0xE5);
    private static readonly Color OnAccentContainer = Color.FromArgb(0x7C, 0x3D, 0x0A);
    private static readonly Color HoverColor = Color.FromArgb(0xF4, 0xF4, 0xF5);
    private static readonly Color HoverPressed = Color.FromArgb(0xE4, 0xE4, 0xE7);
    private static readonly Color SelectedColor = Color.FromArgb(0xFF, 0xF7, 0xED);
    private static readonly Color RunningBg = Color.FromArgb(0xDC, 0xFC, 0xE7);
    private static readonly Color RunningDot = Color.FromArgb(0x16, 0xA3, 0x4A);
    private static readonly Color RunningText = Color.FromArgb(0x15, 0x80, 0x3D);
    private static readonly Color ScrollTrack = Color.FromArgb(0xF4, 0xF4, 0xF5);
    private static readonly Color ScrollThumb = Color.FromArgb(0xD4, 0xD4, 0xD8);
    private static readonly Color ScrollThumbHover = Color.FromArgb(0xA1, 0xA1, 0xAA);
    private static readonly Color SkeletonBase = Color.FromArgb(0xED, 0xED, 0xEF);
    private static readonly Color SkeletonHighlight = Color.FromArgb(0xF8, 0xF8, 0xF9);
    private static readonly Color[] AvatarPalette = new Color[] {
        Color.FromArgb(0x9A, 0x4F, 0x3F), Color.FromArgb(0x2F, 0x3B, 0x4C),
        Color.FromArgb(0x3E, 0x6B, 0x5C), Color.FromArgb(0x5A, 0x4E, 0x7A),
        Color.FromArgb(0x7A, 0x43, 0x50), Color.FromArgb(0x4E, 0x6B, 0x3A),
        Color.FromArgb(0x7A, 0x3B, 0x3B), Color.FromArgb(0x3D, 0x5A, 0x80)
    };

    public const int RowHeight = 56;
    public const int HeaderHeight = 22;
    private const int ScrollWidth = 6;
    private const int ScrollGutter = 14;
    private const int ScrollPad = 4;

    private readonly List<AppListRow> rows = new List<AppListRow>();
    private int selectedIndex = -1;
    private int hoverIndex = -1;
    private int scrollOffset = 0;
    private bool draggingThumb = false;
    private int dragOffset = 0;
    private bool thumbHover = false;
    private Rectangle thumbRect = Rectangle.Empty;
    private Rectangle trackRect = Rectangle.Empty;
    private Rectangle emptyActionRect = Rectangle.Empty;
    private bool emptyActionHover = false;
    private bool emptyActionPressed = false;
    private bool loading = false;
    private Timer shimmerTimer = null;
    private int shimmerPhase = 0;
    private int pinnedCount = 0;
    private bool grouped = true;
    private Rectangle openRect = Rectangle.Empty;
    private bool openHover = false;
    private bool openPressed = false;

    private Font labelFont;
    private Font pkgFont;
    private Font countFont;
    private Font avatarFont;
    private Font emptyTitleFont;
    private Font emptyHintFont;
    private Font actionFont;
    private Font sectionFont;
    private Font openFont;
    private Font badgeFont;

    public event EventHandler ItemActivated;
    public event EventHandler SelectionChanged;
    public event EventHandler EmptyActionClicked;

    public string EmptyTitle { get; set; }
    public string EmptyHint { get; set; }
    public string EmptyActionText { get; set; }
    public bool ShowEmptyAction { get; set; }

    public bool Loading {
        get { return loading; }
        set {
            if (loading == value) return;
            loading = value;
            if (loading) {
                if (shimmerTimer == null) {
                    shimmerTimer = new Timer();
                    shimmerTimer.Interval = 90;
                    shimmerTimer.Tick += new EventHandler(OnShimmerTick);
                }
                shimmerTimer.Start();
            } else if (shimmerTimer != null) {
                shimmerTimer.Stop();
            }
            Invalidate();
        }
    }

    private void OnShimmerTick(object sender, EventArgs e) {
        if (!loading) return;
        shimmerPhase = (shimmerPhase + 1) % 24;
        Invalidate();
    }

    public AppListControl() {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.Selectable, true);
        TabStop = true;
        BackColor = CardColor;
        EmptyTitle = "";
        EmptyHint = "";
        EmptyActionText = "";
        labelFont = new Font("Microsoft YaHei UI", 10f, FontStyle.Regular);
        pkgFont = new Font("Consolas", 8f);
        countFont = new Font("Microsoft YaHei UI", 8.5f);
        avatarFont = new Font("Microsoft YaHei UI", 10f, FontStyle.Bold);
        emptyTitleFont = new Font("Microsoft YaHei UI", 10f, FontStyle.Bold);
        emptyHintFont = new Font("Microsoft YaHei UI", 9f);
        actionFont = new Font("Microsoft YaHei UI", 9.5f, FontStyle.Bold);
        sectionFont = new Font("Microsoft YaHei UI", 8f, FontStyle.Bold);
        openFont = new Font("Microsoft YaHei UI", 8.5f, FontStyle.Bold);
        badgeFont = new Font("Microsoft YaHei UI", 7.5f, FontStyle.Bold);
    }

    public void SetFonts(string uiName, string monoName) {
        DisposeFonts();
        labelFont = new Font(uiName, 10f, FontStyle.Regular);
        pkgFont = new Font(monoName, 8f);
        countFont = new Font(uiName, 8.5f);
        avatarFont = new Font(uiName, 10f, FontStyle.Bold);
        emptyTitleFont = new Font(uiName, 10f, FontStyle.Bold);
        emptyHintFont = new Font(uiName, 9f);
        actionFont = new Font(uiName, 9.5f, FontStyle.Bold);
        sectionFont = new Font(uiName, 8f, FontStyle.Bold);
        openFont = new Font(uiName, 8.5f, FontStyle.Bold);
        badgeFont = new Font(uiName, 7.5f, FontStyle.Bold);
        Invalidate();
    }

    private void DisposeFonts() {
        if (labelFont != null) { labelFont.Dispose(); labelFont = null; }
        if (pkgFont != null) { pkgFont.Dispose(); pkgFont = null; }
        if (countFont != null) { countFont.Dispose(); countFont = null; }
        if (avatarFont != null) { avatarFont.Dispose(); avatarFont = null; }
        if (emptyTitleFont != null) { emptyTitleFont.Dispose(); emptyTitleFont = null; }
        if (emptyHintFont != null) { emptyHintFont.Dispose(); emptyHintFont = null; }
        if (actionFont != null) { actionFont.Dispose(); actionFont = null; }
        if (sectionFont != null) { sectionFont.Dispose(); sectionFont = null; }
        if (openFont != null) { openFont.Dispose(); openFont = null; }
        if (badgeFont != null) { badgeFont.Dispose(); badgeFont = null; }
    }

    protected override void Dispose(bool disposing) {
        if (disposing) {
            if (shimmerTimer != null) { shimmerTimer.Stop(); shimmerTimer.Dispose(); shimmerTimer = null; }
            DisposeFonts();
        }
        base.Dispose(disposing);
    }

    public int Count { get { return rows.Count; } }

    public int PinnedCount {
        get { return pinnedCount; }
        set {
            int v = value;
            if (v < 0) v = 0;
            if (v > rows.Count) v = rows.Count;
            if (pinnedCount != v) {
                pinnedCount = v;
                SetScroll(scrollOffset);
                Invalidate();
            }
        }
    }

    public bool Grouped {
        get { return grouped; }
        set {
            if (grouped != value) {
                grouped = value;
                SetScroll(scrollOffset);
                Invalidate();
            }
        }
    }

    public int SelectedIndex {
        get { return selectedIndex; }
        set {
            int v = value;
            if (v < -1) v = -1;
            if (v >= rows.Count) v = rows.Count - 1;
            if (selectedIndex != v) {
                selectedIndex = v;
                Invalidate();
                if (SelectionChanged != null) SelectionChanged(this, EventArgs.Empty);
            }
        }
    }

    public int ScrollOffset {
        get { return scrollOffset; }
        set { SetScroll(value); }
    }

    public string OpenCaption = "打开 \u21B5";
    public string ReconnectCaption = "重连 \u21B5";
    public string CountSuffix = " 次";
    public string RunningBadgeText = "投屏中";
    public string PinnedHeaderText = "置顶";
    public string RecentHeaderText = "最近使用";

    private bool HasPinnedSection { get { return grouped && pinnedCount > 0; } }
    private bool HasRecentSection { get { return grouped && rows.Count > pinnedCount; } }
    private int HeaderCount {
        get {
            int n = 0;
            if (HasPinnedSection) n++;
            if (HasRecentSection) n++;
            return n;
        }
    }
    private int HeadersBefore(int index) {
        int n = 0;
        if (HasPinnedSection) n++;
        if (HasRecentSection && index >= pinnedCount) n++;
        return n;
    }
    private int RowTop(int index) {
        return index * RowHeight + HeadersBefore(index) * HeaderHeight;
    }
    public int IndexAt(int y) {
        int cy = y + scrollOffset;
        for (int i = 0; i < rows.Count; i++) {
            int top = RowTop(i);
            if (cy >= top && cy < top + RowHeight) return i;
            if (cy < top) break;
        }
        return -1;
    }

    private int ContentHeight { get { return rows.Count * RowHeight + HeaderCount * HeaderHeight; } }
    private int MaxScroll {
        get {
            int m = ContentHeight - ClientSize.Height;
            return m < 0 ? 0 : m;
        }
    }
    private bool ScrollNeeded { get { return ContentHeight > ClientSize.Height; } }
    private int RowAreaWidth { get { return ScrollNeeded ? ClientSize.Width - ScrollGutter : ClientSize.Width; } }

    public void SetRows(IEnumerable<AppListRow> items) {
        rows.Clear();
        if (items != null) rows.AddRange(items);
        if (selectedIndex >= rows.Count) selectedIndex = rows.Count - 1;
        hoverIndex = -1;
        draggingThumb = false;
        if (Capture) Capture = false;
        emptyActionHover = false;
        emptyActionPressed = false;
        emptyActionRect = Rectangle.Empty;
        openHover = false;
        openPressed = false;
        openRect = Rectangle.Empty;
        SetScroll(scrollOffset);
        Invalidate();
    }

    public void SelectIndex(int index, bool ensureVisible) {
        SelectedIndex = index;
        if (ensureVisible) EnsureVisible(index);
    }

    public void EnsureVisible(int index) {
        if (index < 0 || index >= rows.Count) return;
        int top = RowTop(index);
        int bottom = top + RowHeight;
        int h = ClientSize.Height;
        if (top < scrollOffset) SetScroll(top);
        else if (bottom > scrollOffset + h) SetScroll(bottom - h);
    }

    private void SetScroll(int value) {
        if (value < 0) value = 0;
        int m = MaxScroll;
        if (value > m) value = m;
        if (scrollOffset != value) {
            scrollOffset = value;
            Invalidate();
        }
    }

    protected override void OnResize(EventArgs e) {
        base.OnResize(e);
        if (scrollOffset > MaxScroll) {
            scrollOffset = MaxScroll;
            Invalidate();
        }
    }

    private static GraphicsPath RoundRect(RectangleF r, float radius) {
        float d = radius * 2f;
        if (d > r.Width) d = r.Width;
        if (d > r.Height) d = r.Height;
        GraphicsPath p = new GraphicsPath();
        if (d <= 0f) {
            p.AddRectangle(r);
            return p;
        }
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    private static GraphicsPath RoundRect(Rectangle r, float radius) {
        return RoundRect(new RectangleF(r.X, r.Y, r.Width, r.Height), radius);
    }

    private static void DrawSolidPin(Graphics g, float x, float y, float size, Color color) {
        GraphicsState state = g.Save();
        g.TranslateTransform(x + size / 2f, y + size / 2f);
        g.RotateTransform(-45f);
        float s = size / 14f;
        using (SolidBrush b = new SolidBrush(color)) {
            using (GraphicsPath cap = RoundRect(new RectangleF(-5.6f * s, -7.4f * s, 11.2f * s, 3.2f * s), 1.4f * s)) {
                g.FillPath(b, cap);
            }
            PointF[] body = new PointF[] {
                new PointF(-3.4f * s, -4.6f * s),
                new PointF(3.4f * s, -4.6f * s),
                new PointF(2.0f * s, 2.0f * s),
                new PointF(-2.0f * s, 2.0f * s)
            };
            g.FillPolygon(b, body);
            using (Pen pen = new Pen(color, 1.3f * s)) {
                pen.StartCap = LineCap.Round;
                pen.EndCap = LineCap.Round;
                g.DrawLine(pen, 0f, 2.0f * s, 0f, 7.4f * s);
            }
        }
        g.Restore(state);
    }

    private static Color AvatarColorFor(string package) {
        if (string.IsNullOrEmpty(package)) return AvatarPalette[0];
        uint h = 5381;
        for (int i = 0; i < package.Length; i++) {
            h = ((h << 5) + h) ^ (uint)package[i];
        }
        return AvatarPalette[(int)(h % (uint)AvatarPalette.Length)];
    }

    private void DrawSection(Graphics g, string text, int y, int rowAreaW) {
        if (y + HeaderHeight < 0 || y > ClientSize.Height) return;
        TextRenderer.DrawText(g, text, sectionFont, new Rectangle(16, y, rowAreaW - 24, HeaderHeight), OutlineColor, TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
    }

    private void DrawOpenButton(Graphics g, bool running) {
        if (openRect.IsEmpty) return;
        Color fill = CardColor;
        Color border = BorderColor;
        Color fg = TextColor;
        if (openPressed) {
            fill = AccentContainer;
            border = AccentColor;
            fg = OnAccentContainer;
        } else if (openHover) {
            fill = AccentContainer;
            border = Color.FromArgb(0xE8, 0xC4, 0x9A);
            fg = OnAccentContainer;
        }
        using (GraphicsPath p = RoundRect(openRect, 8f)) {
            using (SolidBrush b = new SolidBrush(fill)) {
                g.FillPath(b, p);
            }
            using (Pen pen = new Pen(border, 1f)) {
                g.DrawPath(pen, p);
            }
        }
        string caption = running ? ReconnectCaption : OpenCaption;
        TextRenderer.DrawText(g, caption, openFont, openRect, fg, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
    }

    private void UpdateScrollMetrics() {
        thumbRect = Rectangle.Empty;
        trackRect = Rectangle.Empty;
        if (!ScrollNeeded) return;
        int h = ClientSize.Height;
        int x = ClientSize.Width - ScrollPad - ScrollWidth;
        trackRect = new Rectangle(x, ScrollPad, ScrollWidth, h - ScrollPad * 2);
        if (trackRect.Height <= 0) return;
        int thumbH = (int)Math.Round((double)trackRect.Height * h / ContentHeight);
        if (thumbH < 36) thumbH = 36;
        if (thumbH > trackRect.Height) thumbH = trackRect.Height;
        int max = MaxScroll;
        int thumbY = trackRect.Y;
        if (max > 0) thumbY += (int)Math.Round((double)(trackRect.Height - thumbH) * scrollOffset / max);
        thumbRect = new Rectangle(x, thumbY, ScrollWidth, thumbH);
    }

    private void DrawScrollbar(Graphics g) {
        UpdateScrollMetrics();
        if (trackRect.IsEmpty || thumbRect.IsEmpty) return;
        using (GraphicsPath p = RoundRect(trackRect, ScrollWidth / 2f))
        using (SolidBrush b = new SolidBrush(ScrollTrack)) {
            g.FillPath(b, p);
        }
        Color tc = (draggingThumb || thumbHover) ? ScrollThumbHover : ScrollThumb;
        using (GraphicsPath p = RoundRect(thumbRect, ScrollWidth / 2f))
        using (SolidBrush b = new SolidBrush(tc)) {
            g.FillPath(b, p);
        }
    }

    private static Color BlendColor(Color a, Color b, float t) {
        if (t < 0f) t = 0f;
        if (t > 1f) t = 1f;
        return Color.FromArgb(
            (int)Math.Round(a.R + (b.R - a.R) * t),
            (int)Math.Round(a.G + (b.G - a.G) * t),
            (int)Math.Round(a.B + (b.B - a.B) * t));
    }

    private void DrawSkeleton(Graphics g) {
        int w = ClientSize.Width;
        int h = ClientSize.Height;
        int rowsToDraw = (h + RowHeight - 1) / RowHeight;
        if (rowsToDraw < 1) rowsToDraw = 1;
        int maxTextW = w - 64 - 12 - 56 - 16;
        if (maxTextW < 60) maxTextW = 60;
        double phaseRad = shimmerPhase / 24.0 * 2.0 * Math.PI;
        for (int i = 0; i < rowsToDraw; i++) {
            int y = i * RowHeight;
            float wave = (float)((Math.Sin(phaseRad + i * 0.7) + 1.0) / 2.0);
            Color block = BlendColor(SkeletonBase, SkeletonHighlight, wave);
            using (SolidBrush b = new SolidBrush(block)) {
                using (GraphicsPath p = RoundRect(new Rectangle(18, y + 10, 36, 36), 10f)) g.FillPath(b, p);
                int lw = Math.Min(170, Math.Max(60, maxTextW * 45 / 100));
                using (GraphicsPath p = RoundRect(new Rectangle(64, y + 14, lw, 12), 6f)) g.FillPath(b, p);
                int pw = Math.Min(220, Math.Max(80, maxTextW * 62 / 100));
                using (GraphicsPath p = RoundRect(new Rectangle(64, y + 34, pw, 9), 4.5f)) g.FillPath(b, p);
                using (GraphicsPath p = RoundRect(new Rectangle(w - 12 - 40, y + 23, 40, 10), 5f)) g.FillPath(b, p);
            }
        }
    }

    private void DrawEmpty(Graphics g) {
        emptyActionRect = Rectangle.Empty;
        int w = ClientSize.Width;
        int h = ClientSize.Height;
        int centerY = h / 2;
        string title = EmptyTitle != null ? EmptyTitle : "";
        string hint = EmptyHint != null ? EmptyHint : "";
        if (title.Length > 0) {
            int ty = centerY - (ShowEmptyAction ? 44 : (hint.Length > 0 ? 24 : 12));
            TextRenderer.DrawText(g, title, emptyTitleFont, new Rectangle(0, ty, w, 24), TextColor, TextFormatFlags.HorizontalCenter | TextFormatFlags.NoPrefix);
        }
        if (hint.Length > 0) {
            int hy = centerY - (ShowEmptyAction ? 14 : 6);
            TextRenderer.DrawText(g, hint, emptyHintFont, new Rectangle(0, hy, w, 20), MutedColor, TextFormatFlags.HorizontalCenter | TextFormatFlags.NoPrefix);
        }
        if (ShowEmptyAction && !string.IsNullOrEmpty(EmptyActionText)) {
            Size asz = TextRenderer.MeasureText(EmptyActionText, actionFont);
            int bw = asz.Width + 28;
            int bh = 32;
            int bx = (w - bw) / 2;
            int by = centerY + 18;
            emptyActionRect = new Rectangle(bx, by, bw, bh);
            Color fill = emptyActionPressed ? AccentPressed : (emptyActionHover ? AccentHover : AccentColor);
            using (GraphicsPath p = RoundRect(emptyActionRect, bh / 2f))
            using (SolidBrush b = new SolidBrush(fill)) {
                g.FillPath(b, p);
            }
            TextRenderer.DrawText(g, EmptyActionText, actionFont, emptyActionRect, OnAccent, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
        }
    }

    private void DrawRow(Graphics g, int index, int y, int rowAreaW) {
        AppListRow app = rows[index];
        bool isSel = (index == selectedIndex);
        bool isHover = (index == hoverIndex) && !isSel;
        Rectangle rowRect = new Rectangle(2, y + 2, rowAreaW - 4, RowHeight - 4);
        if (isSel) {
            using (GraphicsPath p = RoundRect(rowRect, 12f))
            using (SolidBrush b = new SolidBrush(SelectedColor)) {
                g.FillPath(b, p);
            }
            int barY = rowRect.Y + (rowRect.Height - 20) / 2;
            using (GraphicsPath p = RoundRect(new Rectangle(rowRect.X + 8, barY, 3, 20), 1.5f))
            using (SolidBrush b = new SolidBrush(AccentColor)) {
                g.FillPath(b, p);
            }
        } else if (isHover) {
            using (GraphicsPath p = RoundRect(rowRect, 12f))
            using (SolidBrush b = new SolidBrush(HoverColor)) {
                g.FillPath(b, p);
            }
        }

        int d = 36;
        int ax = rowRect.X + 16;
        int ay = rowRect.Y + (rowRect.Height - d) / 2;
        Color avatarColor = AvatarColorFor(app.Package);
        using (GraphicsPath p = RoundRect(new Rectangle(ax, ay, d, d), 10f))
        using (SolidBrush b = new SolidBrush(avatarColor)) {
            g.FillPath(b, p);
        }
        string firstChar = app.Label.Length > 0 ? app.Label.Substring(0, 1) : "?";
        TextRenderer.DrawText(g, firstChar, avatarFont, new Rectangle(ax, ay, d, d), OnAccent, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);

        int rightEdge = rowRect.Right - 14;
        int openH = 26;
        int px = rightEdge;
        string countText = "";
        if (isSel) {
            string openCap = app.Running ? ReconnectCaption : OpenCaption;
            Size openCapSz = TextRenderer.MeasureText(openCap, openFont);
            int openW = Math.Max(64, openCapSz.Width + 16);
            int openX = rowRect.Right - 12 - openW;
            int openY = rowRect.Y + (rowRect.Height - openH) / 2;
            openRect = new Rectangle(openX, openY, openW, openH);
            px = openRect.X - 10;
        } else if (app.Count > 0) {
            countText = app.Count.ToString() + CountSuffix;
            Size csz = TextRenderer.MeasureText(countText, countFont);
            px = rightEdge - csz.Width;
            int py = rowRect.Y + (rowRect.Height - 20) / 2;
            TextRenderer.DrawText(g, countText, countFont, new Rectangle(px, py, csz.Width, 20), OutlineColor, TextFormatFlags.Right | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
            px -= 10;
        }

        int labelX = rowRect.X + 64;
        int textRight = px;
        int textW = textRight - labelX;
        if (textW < 20) textW = 20;
        int labelY = rowRect.Y + 7;
        int pkgY = rowRect.Y + 29;
        int extraW = 0;
        if (app.Pinned) extraW += 17;
        int badgeW = 0;
        if (app.Running) {
            Size bsz = TextRenderer.MeasureText(RunningBadgeText, badgeFont);
            badgeW = Math.Max(48, bsz.Width + 22);
            extraW += badgeW + 8;
        }
        int labelMaxW = Math.Max(20, textW - extraW);
        TextRenderer.DrawText(g, app.Label, labelFont, new Rectangle(labelX, labelY, labelMaxW, 22), TextColor, TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        Size lsz = TextRenderer.MeasureText(g, app.Label, labelFont, new Size(int.MaxValue, int.MaxValue), TextFormatFlags.NoPrefix);
        int cursorX = labelX + Math.Min(lsz.Width, labelMaxW);
        if (app.Pinned) {
            int pinX = cursorX + 4;
            if (pinX + 12 <= textRight) {
                DrawSolidPin(g, pinX, labelY + 4, 12f, MutedColor);
                cursorX = pinX + 14;
            }
        }
        if (app.Running) {
            int badgeH = 18;
            int badgeX = cursorX + 6;
            int badgeY = labelY + 1;
            if (badgeX + badgeW <= textRight) {
                Rectangle br = new Rectangle(badgeX, badgeY, badgeW, badgeH);
                using (GraphicsPath bp = RoundRect(br, badgeH / 2f))
                using (SolidBrush bb = new SolidBrush(RunningBg)) {
                    g.FillPath(bb, bp);
                }
                using (SolidBrush db = new SolidBrush(RunningDot)) {
                    g.FillEllipse(db, badgeX + 7, badgeY + 6, 5, 5);
                }
                TextRenderer.DrawText(g, RunningBadgeText, badgeFont, new Rectangle(badgeX + 14, badgeY, badgeW - 18, badgeH), RunningText, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
            }
        }
        int pkgW = textRight - (rowRect.X + 64);
        if (pkgW < 20) pkgW = 20;
        Color pkgColor = isSel ? MutedColor : OutlineColor;
        TextRenderer.DrawText(g, app.Package, pkgFont, new Rectangle(rowRect.X + 64, pkgY, pkgW, 16), pkgColor, TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        if (isSel) DrawOpenButton(g, app.Running);
    }

    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.Clear(BackColor);
        openRect = Rectangle.Empty;
        if (rows.Count == 0) {
            if (loading) DrawSkeleton(g);
            else DrawEmpty(g);
            return;
        }
        int rowAreaW = RowAreaWidth;
        if (rowAreaW < 40) rowAreaW = 40;
        if (HasPinnedSection) {
            DrawSection(g, PinnedHeaderText, -scrollOffset, rowAreaW);
        }
        if (HasRecentSection) {
            int recentY = RowTop(pinnedCount) - HeaderHeight - scrollOffset;
            DrawSection(g, RecentHeaderText, recentY, rowAreaW);
        }
        for (int i = 0; i < rows.Count; i++) {
            int y = RowTop(i) - scrollOffset;
            if (y + RowHeight < 0) continue;
            if (y > ClientSize.Height) break;
            DrawRow(g, i, y, rowAreaW);
        }
        DrawScrollbar(g);
    }

    private bool InScrollArea(Point p) {
        if (!ScrollNeeded) return false;
        return p.X >= ClientSize.Width - ScrollGutter;
    }

    protected override void OnMouseMove(MouseEventArgs e) {
        base.OnMouseMove(e);
        if (draggingThumb) {
            UpdateScrollMetrics();
            if (!thumbRect.IsEmpty && MaxScroll > 0) {
                int movable = trackRect.Height - thumbRect.Height;
                if (movable > 0) {
                    int rel = e.Y - dragOffset - trackRect.Y;
                    if (rel < 0) rel = 0;
                    if (rel > movable) rel = movable;
                    SetScroll((int)Math.Round((double)rel * MaxScroll / movable));
                }
            }
            return;
        }
        bool changed = false;
        if (rows.Count == 0) {
            bool hoverAction = ShowEmptyAction && emptyActionRect.Contains(e.Location);
            if (hoverAction != emptyActionHover) {
                emptyActionHover = hoverAction;
                changed = true;
            }
            Cursor = hoverAction ? Cursors.Hand : Cursors.Default;
            if (changed) Invalidate();
            return;
        }
        UpdateScrollMetrics();
        bool overTrack = InScrollArea(e.Location);
        bool overThumb = !thumbRect.IsEmpty && thumbRect.Contains(e.Location);
        if (overThumb != thumbHover) {
            thumbHover = overThumb;
            changed = true;
        }
        int idx = -1;
        if (!overTrack) {
            idx = IndexAt(e.Y);
        }
        bool oh = (idx >= 0 && idx == selectedIndex && !openRect.IsEmpty && openRect.Contains(e.Location));
        Cursor = (overThumb || idx >= 0) ? Cursors.Hand : Cursors.Default;
        if (idx != hoverIndex) {
            hoverIndex = idx;
            changed = true;
        }
        if (oh != openHover) {
            openHover = oh;
            changed = true;
        }
        if (changed) Invalidate();
    }

    protected override void OnMouseLeave(EventArgs e) {
        base.OnMouseLeave(e);
        if (hoverIndex != -1 || thumbHover || emptyActionHover || emptyActionPressed || openHover || openPressed) {
            hoverIndex = -1;
            thumbHover = false;
            emptyActionHover = false;
            emptyActionPressed = false;
            openHover = false;
            openPressed = false;
            Cursor = Cursors.Default;
            Invalidate();
        }
    }

    protected override void OnMouseCaptureChanged(EventArgs e) {
        base.OnMouseCaptureChanged(e);
        if (draggingThumb && !Capture) {
            draggingThumb = false;
            Invalidate();
        }
    }

    protected override void OnMouseDown(MouseEventArgs e) {
        base.OnMouseDown(e);
        if (e.Button != MouseButtons.Left) return;
        Focus();
        if (rows.Count == 0) {
            if (ShowEmptyAction && emptyActionRect.Contains(e.Location)) {
                emptyActionPressed = true;
                Invalidate();
            }
            return;
        }
        UpdateScrollMetrics();
        if (InScrollArea(e.Location)) {
            if (!thumbRect.IsEmpty && thumbRect.Contains(e.Location)) {
                draggingThumb = true;
                dragOffset = e.Y - thumbRect.Y;
                Capture = true;
                Invalidate();
            } else if (!trackRect.IsEmpty && !thumbRect.IsEmpty) {
                int page = ClientSize.Height - RowHeight;
                if (page < RowHeight) page = RowHeight;
                if (e.Y < thumbRect.Y) SetScroll(scrollOffset - page);
                else if (e.Y > thumbRect.Bottom) SetScroll(scrollOffset + page);
            }
            return;
        }
        int idx = IndexAt(e.Y);
        if (idx >= 0 && idx < rows.Count) {
            bool wasSel = (idx == selectedIndex);
            bool hitOpen = wasSel && !openRect.IsEmpty && openRect.Contains(e.Location);
            SelectedIndex = idx;
            if (hitOpen) {
                openPressed = true;
                Invalidate();
                if (ItemActivated != null) ItemActivated(this, EventArgs.Empty);
                return;
            }
            if (e.Clicks >= 2) {
                if (ItemActivated != null) ItemActivated(this, EventArgs.Empty);
            }
        }
    }

    protected override void OnMouseUp(MouseEventArgs e) {
        base.OnMouseUp(e);
        if (draggingThumb) {
            draggingThumb = false;
            Invalidate();
        }
        if (Capture) Capture = false;
        if (openPressed) {
            openPressed = false;
            Invalidate();
        }
        if (emptyActionPressed) {
            emptyActionPressed = false;
            if (ShowEmptyAction && emptyActionRect.Contains(e.Location)) {
                if (EmptyActionClicked != null) EmptyActionClicked(this, EventArgs.Empty);
            }
            Invalidate();
        }
    }

    protected override void OnMouseWheel(MouseEventArgs e) {
        base.OnMouseWheel(e);
        if (!ScrollNeeded) return;
        int steps = e.Delta / 120;
        if (steps == 0) steps = e.Delta > 0 ? 1 : -1;
        SetScroll(scrollOffset - steps * RowHeight * 2);
        hoverIndex = IndexAt(e.Y);
        Invalidate();
    }

    protected override bool IsInputKey(Keys keyData) {
        Keys k = keyData & Keys.KeyCode;
        if (k == Keys.Up || k == Keys.Down || k == Keys.Left || k == Keys.Right || k == Keys.Home || k == Keys.End || k == Keys.PageUp || k == Keys.PageDown) return true;
        return base.IsInputKey(keyData);
    }

    protected override void OnKeyDown(KeyEventArgs e) {
        base.OnKeyDown(e);
        if (rows.Count == 0) {
            if (e.KeyCode == Keys.Enter && ShowEmptyAction) {
                if (EmptyActionClicked != null) EmptyActionClicked(this, EventArgs.Empty);
                e.Handled = true;
                e.SuppressKeyPress = true;
            }
            return;
        }
        int idx = selectedIndex;
        int pageRows = ClientSize.Height / RowHeight - 1;
        if (pageRows < 1) pageRows = 1;
        bool handled = true;
        if (e.KeyCode == Keys.Down) idx++;
        else if (e.KeyCode == Keys.Up) idx--;
        else if (e.KeyCode == Keys.Home) idx = 0;
        else if (e.KeyCode == Keys.End) idx = rows.Count - 1;
        else if (e.KeyCode == Keys.PageDown) idx += pageRows;
        else if (e.KeyCode == Keys.PageUp) idx -= pageRows;
        else if (e.KeyCode == Keys.Enter) {
            if (ItemActivated != null) ItemActivated(this, EventArgs.Empty);
            e.Handled = true;
            e.SuppressKeyPress = true;
            return;
        } else {
            handled = false;
        }
        if (!handled) return;
        if (idx < 0) idx = 0;
        if (idx >= rows.Count) idx = rows.Count - 1;
        if (idx != selectedIndex) SelectedIndex = idx;
        EnsureVisible(idx);
        e.Handled = true;
        e.SuppressKeyPress = true;
    }
}
'@
Add-CachedTypeDefinition -Source $appListTypeSource -References @('System.dll', 'System.Core.dll', 'System.Drawing.dll', 'System.Windows.Forms.dll') -CacheTag 'app-list'
}

function Enable-DoubleBuffer($ctrl) {
    if (-not $ctrl) { return }
    try {
        $prop = [System.Windows.Forms.Control].GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic')
        if ($prop) { $prop.SetValue($ctrl, $true, $null) }
    } catch {}
}

function New-PillButton {
    param(
        [string]$Text,
        [int]$Width,
        [int]$Height,
        [int]$Radius,
        [string]$Variant = 'Ghost',
        [System.Drawing.Color]$BgColor = $clrSurface
    )
    $btn = New-Object System.Windows.Forms.Panel
    Enable-DoubleBuffer $btn
    $btn.Size = New-Object System.Drawing.Size($Width, $Height)
    $btn.BackColor = $BgColor
    $btn.Cursor = [System.Windows.Forms.Cursors]::Hand
    $btn.TabStop = $false
    $btn.Tag = @{ Text = $Text; Variant = $Variant; Hover = $false; Pressed = $false; Radius = $Radius; BgColor = $BgColor; Font = $fontBtn; Disabled = $false; Busy = $false; SpinAngle = 0 }
    $btn.Add_MouseEnter({
        param($s, $e)
        if ($s.Tag.Disabled -or $s.Tag.Busy) { return }
        $s.Tag.Hover = $true
        $s.Invalidate()
    })
    $btn.Add_MouseLeave({
        param($s, $e)
        $s.Tag.Hover = $false
        $s.Tag.Pressed = $false
        $s.Invalidate()
    })
    $btn.Add_MouseDown({
        param($s, $e)
        if ($s.Tag.Disabled -or $s.Tag.Busy) { return }
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            $s.Tag.Pressed = $true
            $s.Invalidate()
        }
    })
    $btn.Add_MouseUp({
        param($s, $e)
        if ($s.Tag.Pressed) {
            $s.Tag.Pressed = $false
            $s.Invalidate()
        }
    })
    $btn.Add_Paint({
        param($s, $e)
        $st = $s.Tag
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $fill = $st.BgColor
        $fg = $clrAccent
        $border = $null
        if ($st.Disabled) {
            if ($st.Variant -eq 'Primary' -or $st.Variant -eq 'Secondary') { $fill = $clrContainerLow; $fg = $clrOutline; $border = $clrOutlineVariant }
            elseif ($st.Variant -eq 'Danger') { $fill = $clrErrorSoft; $fg = $clrOutline; $border = $clrOutlineVariant }
            else { $fill = $st.BgColor; $fg = $clrOutline }
        } elseif ($st.Variant -eq 'Primary') {
            if ($st.Pressed) { $fill = $clrAccentPressed } elseif ($st.Hover) { $fill = $clrAccentHover } else { $fill = $clrAccent }
            $fg = $clrOnAccent
        } elseif ($st.Variant -eq 'Tonal') {
            if ($st.Pressed) { $fill = $clrAccentContainerPress } elseif ($st.Hover) { $fill = $clrAccentContainerHover } else { $fill = $clrAccentContainer }
            $fg = $clrOnAccentContainer
        } elseif ($st.Variant -eq 'Secondary') {
            if ($st.Pressed) { $fill = $clrHoverPressed } elseif ($st.Hover) { $fill = $clrHover } else { $fill = $clrCard }
            $fg = $clrText
            $border = [System.Drawing.Color]::FromArgb(0xD4, 0xD4, 0xD8)
        } elseif ($st.Variant -eq 'Danger') {
            if ($st.Pressed) {
                $fill = [System.Drawing.Color]::FromArgb(0xFE, 0xCA, 0xCA)
                $fg = $clrError
                $border = [System.Drawing.Color]::FromArgb(0xFE, 0xCA, 0xCA)
            } elseif ($st.Hover) {
                $fill = [System.Drawing.Color]::FromArgb(0xFE, 0xE2, 0xE2)
                $fg = $clrError
                $border = [System.Drawing.Color]::FromArgb(0xFE, 0xCA, 0xCA)
            } else {
                $fill = $clrCard
                $fg = $clrText
                $border = [System.Drawing.Color]::FromArgb(0xD4, 0xD4, 0xD8)
            }
        } else {
            if ($st.Pressed) { $fill = $clrHoverPressed } elseif ($st.Hover) { $fill = $clrHover }
            $fg = if ($st.Hover -or $st.Pressed) { $clrText } else { $clrMuted }
        }
        $path = New-RoundPath 0.5 0.5 ($s.Width - 1) ($s.Height - 1) $st.Radius
        $br = New-Object System.Drawing.SolidBrush($fill)
        $g.FillPath($br, $path)
        $br.Dispose()
        if ($null -ne $border) {
            $bpen = New-Object System.Drawing.Pen($border, 1)
            $g.DrawPath($bpen, $path)
            $bpen.Dispose()
        }
        $path.Dispose()
        if ($st.Busy) {
            $spinPen = New-Object System.Drawing.Pen($clrAccent, 2)
            $spinPen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
            $spinPen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
            $spinSize = 14
            $sx = [int](($s.Width - $spinSize) / 2)
            $sy = [int](($s.Height - $spinSize) / 2)
            $g.DrawArc($spinPen, $sx, $sy, $spinSize, $spinSize, [int]$st.SpinAngle, 250)
            $spinPen.Dispose()
        } else {
            [System.Windows.Forms.TextRenderer]::DrawText($g, $st.Text, $st.Font, (New-Object System.Drawing.Rectangle(0, 0, $s.Width, $s.Height)), $fg, ([System.Windows.Forms.TextFormatFlags]::HorizontalCenter -bor [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix))
        }
    })
    return $btn
}

$fontCaption = New-Object System.Drawing.Font($script:uiFontName, 8.25, [System.Drawing.FontStyle]::Bold)
$fontMini    = New-Object System.Drawing.Font($script:uiFontName, 8)
$fontMonoSub = New-Object System.Drawing.Font($script:monoFontName, 8)
$fontKey      = New-Object System.Drawing.Font($script:monoFontName, 7.5)
$clrBorder    = [System.Drawing.Color]::FromArgb(0xE2, 0xE2, 0xE6)
$clrDivider   = [System.Drawing.Color]::FromArgb(0xF1, 0xF1, 0xF3)

$form = New-Object System.Windows.Forms.Form
$form.Text = 'scrcpy-launcher'
$form.ClientSize = New-Object System.Drawing.Size(960, 528)
$form.StartPosition = 'CenterScreen'
$form.TopMost = $true
$form.BackColor = $clrSurface
$form.Font = $fontUi
$form.MinimumSize = New-Object System.Drawing.Size(820, 520)
$form.KeyPreview = $true
$form.Opacity = 0
# 静默常驻启动时先不占任务栏，避免 Show 到 Hide 之间闪现任务栏按钮；首次唤醒时再恢复
if ($script:startHidden) { $form.ShowInTaskbar = $false }
try { $form.Icon = New-Object System.Drawing.Icon((Join-Path $iconDir 'launcher.ico')) } catch {}

function Set-WindowChromeLight {
    try {
        Apply-LightWindowChrome $form.Handle
    } catch {}
}

function New-DeviceRow([string]$Name) {
    $p = New-Object System.Windows.Forms.Panel
    Enable-DoubleBuffer $p
    $p.BackColor = $clrCard
    $p.Size = New-Object System.Drawing.Size(212, 40)
    $p.Tag = @{ Name = $Name; Sub = ''; Online = $false; ActionText = ''; ActionAccent = $false; Hover = $false }
    $p.Add_MouseEnter({
        param($s, $e)
        if ($s.Tag.ActionText) { $s.Tag.Hover = $true; $s.Invalidate() }
    })
    $p.Add_MouseLeave({
        param($s, $e)
        if ($s.Tag.Hover) { $s.Tag.Hover = $false; $s.Invalidate() }
    })
    $p.Add_Paint({
        param($s, $e)
        $st = $s.Tag
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $dotColor = $clrOutline
        if ($st.Online) { $dotColor = $clrSuccess }
        $db = New-Object System.Drawing.SolidBrush($dotColor)
        $g.FillEllipse($db, 2, 10, 7, 7)
        $db.Dispose()
        $nameColor = $clrMuted
        if ($st.Online) { $nameColor = $clrText }
        $hasAct = (-not $st.Online) -and ([string]$st.ActionText).Length -gt 0
        $pillW = 0
        if ($hasAct) {
            $actText = [string]$st.ActionText
            $actSz = [System.Windows.Forms.TextRenderer]::MeasureText($actText, $fontMini)
            $pillW = [Math]::Max(46, [Math]::Min(108, $actSz.Width + 14))
        }
        $rightReserve = if ($hasAct) { $pillW + 6 } else { 62 }
        $nameRect = New-Object System.Drawing.Rectangle(17, 3, ($s.Width - 17 - $rightReserve), 18)
        [System.Windows.Forms.TextRenderer]::DrawText($g, $st.Name, $fontSub, $nameRect, $nameColor, ([System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix))
        $subRect = New-Object System.Drawing.Rectangle(17, 21, ($s.Width - 20), 16)
        [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$st.Sub, $fontMonoSub, $subRect, $clrOutline, ([System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix))
        if ($hasAct) {
            $actText = [string]$st.ActionText
            $pillX = $s.Width - $pillW
            $pillY = 2
            $pillH = 20
            $pp = New-RoundPath ($pillX + 0.5) ($pillY + 0.5) ($pillW - 1) ($pillH - 1) 10
            if ($st.ActionAccent) {
                $bgCol = if ($st.Hover) { [System.Drawing.Color]::FromArgb(0xF5, 0xDF, 0xBE) } else { $clrAccentContainer }
                $fgCol = $clrAccent
                $bdCol = [System.Drawing.Color]::FromArgb(0xE8, 0xC6, 0x98)
            } else {
                $bgCol = if ($st.Hover) { $clrHover } else { [System.Drawing.Color]::FromArgb(0xF5, 0xF4, 0xF3) }
                $fgCol = $clrMuted
                $bdCol = $clrBorder
            }
            $pbr = New-Object System.Drawing.SolidBrush($bgCol)
            $g.FillPath($pbr, $pp)
            $pbr.Dispose()
            $ppen = New-Object System.Drawing.Pen($bdCol, 1)
            $g.DrawPath($ppen, $pp)
            $ppen.Dispose()
            $pp.Dispose()
            $arect = New-Object System.Drawing.Rectangle($pillX, $pillY, $pillW, $pillH)
            [System.Windows.Forms.TextRenderer]::DrawText($g, $actText, $fontMini, $arect, $fgCol, ([System.Windows.Forms.TextFormatFlags]::HorizontalCenter -bor [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix))
        } else {
            $stateText = T 'dev.disconnected'
            $stateColor = $clrOutline
            if ($st.Online) { $stateText = T 'dev.connected'; $stateColor = $clrSuccess }
            $srect = New-Object System.Drawing.Rectangle(($s.Width - 62), 3, 62, 18)
            [System.Windows.Forms.TextRenderer]::DrawText($g, $stateText, $fontMini, $srect, $stateColor, ([System.Windows.Forms.TextFormatFlags]::Right -bor [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix))
        }
    })
    return $p
}

function New-SideActionButton([string]$Text, [string]$Kind) {
    $b = New-Object System.Windows.Forms.Panel
    Enable-DoubleBuffer $b
    $b.BackColor = $clrCard
    $b.Size = New-Object System.Drawing.Size(212, 36)
    $b.Cursor = [System.Windows.Forms.Cursors]::Default
    $b.TabStop = $false
    $b.Tag = @{ Text = $Text; Kind = $Kind; Disabled = $true; Hover = $false; Pressed = $false; State = (T 'dev.disconnected'); StateOk = $false }
    $b.Add_MouseEnter({
        param($s, $e)
        if ($s.Tag.Disabled) { return }
        $s.Tag.Hover = $true
        $s.Invalidate()
    })
    $b.Add_MouseLeave({
        param($s, $e)
        $s.Tag.Hover = $false
        $s.Tag.Pressed = $false
        $s.Invalidate()
    })
    $b.Add_MouseDown({
        param($s, $e)
        if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
        if ($s.Tag.Disabled) { return }
        $s.Tag.Pressed = $true
        $s.Invalidate()
    })
    $b.Add_MouseUp({
        param($s, $e)
        if ($s.Tag.Pressed) { $s.Tag.Pressed = $false; $s.Invalidate() }
    })
    $b.Add_Paint({
        param($s, $e)
        $st = $s.Tag
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $fill = $clrCard
        $fg = $clrText
        $bcol = $clrBorder
        if ($st.Disabled) {
            $fill = [System.Drawing.Color]::FromArgb(0xF7, 0xF7, 0xF8)
            $fg = $clrOutline
            $bcol = $null
        } elseif ($st.Pressed) {
            $fill = $clrHoverPressed
        } elseif ($st.Hover) {
            $fill = $clrHover
        }
        $path = New-RoundPath 0.5 0.5 ($s.Width - 1) ($s.Height - 1) 9
        $br = New-Object System.Drawing.SolidBrush($fill)
        $g.FillPath($br, $path)
        $br.Dispose()
        if ($null -ne $bcol) {
            $bpen = New-Object System.Drawing.Pen($bcol, 1)
            $g.DrawPath($bpen, $path)
            $bpen.Dispose()
        }
        $path.Dispose()
        $ipen = New-Object System.Drawing.Pen($fg, 1.4)
        $ipen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $ipen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $iconCy = [int]($s.Height / 2)
        if ($st.Kind -eq 'usb') {
            $phone = New-RoundPath 11 ($iconCy - 7) 9 14 2
            $g.DrawPath($ipen, $phone)
            $phone.Dispose()
            $g.DrawLine($ipen, 14, ($iconCy + 4), 17, ($iconCy + 4))
        } else {
            $g.DrawArc($ipen, 8, ($iconCy - 6), 15, 15, 215, 110)
            $g.DrawArc($ipen, 11.5, ($iconCy - 2.5), 8, 8, 215, 110)
            $ib = New-Object System.Drawing.SolidBrush($fg)
            $g.FillEllipse($ib, 14.5, ($iconCy + 4), 2.5, 2.5)
            $ib.Dispose()
        }
        $ipen.Dispose()
        $textRect = New-Object System.Drawing.Rectangle(31, 0, ($s.Width - 31 - 24), $s.Height)
        [System.Windows.Forms.TextRenderer]::DrawText($g, $st.Text, $fontSub, $textRect, $fg, ([System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix))
        $chevColor = $clrOutline
        if (-not $st.Disabled) {
            if ($st.Hover -or $st.Pressed) { $chevColor = $clrAccent } else { $chevColor = $clrMuted }
        }
        $cpen = New-Object System.Drawing.Pen($chevColor, 1.5)
        $cpen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $cpen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $cpen.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
        $cx = $s.Width - 16
        $cy = [int]($s.Height / 2)
        $g.DrawLine($cpen, $cx, ($cy - 4), ($cx + 4), $cy)
        $g.DrawLine($cpen, ($cx + 4), $cy, $cx, ($cy + 4))
        $cpen.Dispose()
    })
    return $b
}

# ---------- left side card: devices / session / full screen ----------
$sideCard = New-Object System.Windows.Forms.Panel
$sideCard.BackColor = $clrCard
$sideCard.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $path = New-RoundPath 0.5 0.5 ($s.Width - 1) ($s.Height - 1) 14
    $br = New-Object System.Drawing.SolidBrush($clrCard)
    $g.FillPath($br, $path)
    $br.Dispose()
    $pen = New-Object System.Drawing.Pen($clrOutlineVariant, 1)
    $g.DrawPath($pen, $path)
    $pen.Dispose()
    $path.Dispose()
})
$form.Controls.Add($sideCard)

$sideTitleDevices = New-Object System.Windows.Forms.Label
$sideTitleDevices.Text = T 'sec.devices'
$sideTitleDevices.Font = $fontCaption
$sideTitleDevices.ForeColor = $clrSubtle
$sideTitleDevices.BackColor = $clrCard
$sideTitleDevices.AutoSize = $false
$sideCard.Controls.Add($sideTitleDevices)

$btnRefresh = New-Object System.Windows.Forms.Panel
$btnRefresh.Size = New-Object System.Drawing.Size(28, 28)
$btnRefresh.BackColor = $clrCard
$btnRefresh.Cursor = [System.Windows.Forms.Cursors]::Hand
$btnRefresh.TabStop = $false
$btnRefresh.Tag = @{ Busy = $false; Disabled = $false; Hover = $false; Pressed = $false; SpinAngle = 0 }
$btnRefresh.Add_MouseEnter({
    param($s, $e)
    if ($s.Tag.Disabled -or $s.Tag.Busy) { return }
    $s.Tag.Hover = $true
    $s.Invalidate()
})
$btnRefresh.Add_MouseLeave({
    param($s, $e)
    $s.Tag.Hover = $false
    $s.Tag.Pressed = $false
    $s.Invalidate()
})
$btnRefresh.Add_MouseDown({
    param($s, $e)
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
    if ($s.Tag.Disabled -or $s.Tag.Busy) { return }
    $s.Tag.Pressed = $true
    $s.Invalidate()
})
$btnRefresh.Add_MouseUp({
    param($s, $e)
    if ($s.Tag.Pressed) { $s.Tag.Pressed = $false; $s.Invalidate() }
})
$btnRefresh.Add_Paint({
    param($s, $e)
    $st = $s.Tag
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    if ($st.Hover -and -not $st.Disabled) {
        $bg = New-Object System.Drawing.SolidBrush($clrHover)
        $g.FillEllipse($bg, 0, 0, ($s.Width - 1), ($s.Height - 1))
        $bg.Dispose()
    }
    if ($st.Busy) {
        $pen = New-Object System.Drawing.Pen($clrAccent, 1.5)
        $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $g.DrawArc($pen, 7.5, 7.5, 13, 13, [int]$st.SpinAngle, 260)
        $pen.Dispose()
    } else {
        $col = $clrMuted
        if ($st.Disabled) { $col = $clrOutline }
        elseif ($searchCard -and $searchCard.Tag -and [bool]$searchCard.Tag.Focused) { $col = $clrAccent }
        elseif ($st.Pressed) { $col = $clrText }
        $pen = New-Object System.Drawing.Pen($col, 1.5)
        $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $g.DrawArc($pen, 7.5, 7.5, 13, 13, 35, 275)
        $g.DrawLine($pen, 17.03, 6.37, 18.51, 10.71)
        $g.DrawLine($pen, 18.51, 10.71, 14.17, 10.88)
        $pen.Dispose()
    }
})

$devWifiRow = New-DeviceRow (T 'dev.wifi')
$devWifiRow.Cursor = [System.Windows.Forms.Cursors]::Hand
$devUsbRow = New-DeviceRow 'USB'
$sideCard.Controls.Add($devWifiRow)
$sideCard.Controls.Add($devUsbRow)

$sideSep1 = New-Object System.Windows.Forms.Panel
$sideSep1.BackColor = $clrDivider
$sideCard.Controls.Add($sideSep1)

$sideTitleSession = New-Object System.Windows.Forms.Label
$sideTitleSession.Text = T 'sec.sessions' @(0)
$sideTitleSession.Font = $fontCaption
$sideTitleSession.ForeColor = $clrSubtle
$sideTitleSession.BackColor = $clrCard
$sideTitleSession.AutoSize = $false
$sideCard.Controls.Add($sideTitleSession)

$sessionCard = New-Object System.Windows.Forms.Panel
$sessionCard.BackColor = $clrCard
$sessionCard.Visible = $false
$sessionList = New-Object System.Windows.Forms.ListBox
$sessionList.BackColor = $clrCard
$sessionList.ForeColor = $clrText
$sessionList.BorderStyle = [System.Windows.Forms.BorderStyle]::None
$sessionList.Font = $fontSub
$sessionList.IntegralHeight = $false
$sessionList.ItemHeight = 30
$sessionList.DrawMode = [System.Windows.Forms.DrawMode]::OwnerDrawFixed
$sessionList.Add_DrawItem({
    param($s, $e)
    if ($e.Index -lt 0 -or $e.Index -ge $s.Items.Count) { return }
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $baseBr = New-Object System.Drawing.SolidBrush($clrCard)
    $g.FillRectangle($baseBr, $e.Bounds)
    $baseBr.Dispose()
    $selected = (($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -ne 0)
    $pillBg = [System.Drawing.Color]::FromArgb(0xF8, 0xF8, 0xF9)
    $pillBorder = $null
    if ($selected) {
        $pillBg = $clrSelected
        $pillBorder = [System.Drawing.Color]::FromArgb(0xF3, 0xE2, 0xCC)
    }
    $pillPath = New-RoundPath ($e.Bounds.X + 0.5) ($e.Bounds.Y + 1.5) ($e.Bounds.Width - 1) ($e.Bounds.Height - 3) 8
    $pbr = New-Object System.Drawing.SolidBrush($pillBg)
    $g.FillPath($pbr, $pillPath)
    $pbr.Dispose()
    if ($null -ne $pillBorder) {
        $ppen = New-Object System.Drawing.Pen($pillBorder, 1)
        $g.DrawPath($ppen, $pillPath)
        $ppen.Dispose()
    }
    $pillPath.Dispose()
    $dotBr = New-Object System.Drawing.SolidBrush($clrSuccess)
    $g.FillEllipse($dotBr, ($e.Bounds.X + 9), ($e.Bounds.Y + [int](($e.Bounds.Height - 6) / 2)), 6, 6)
    $dotBr.Dispose()
    $rawText = [string]$s.Items[$e.Index]
    $mainText = $rawText
    $tagText = ''
    $sepIdx = $rawText.LastIndexOf(' · ')
    if ($sepIdx -gt 0) {
        $mainText = $rawText.Substring(0, $sepIdx)
        $tagText = $rawText.Substring($sepIdx + 3)
    }
    $tagW = 0
    if ($tagText.Length -gt 0) {
        $tagW = [System.Windows.Forms.TextRenderer]::MeasureText($tagText, $fontMini).Width + 4
        $tagRect = New-Object System.Drawing.Rectangle(($e.Bounds.Right - $tagW - 6), $e.Bounds.Y, $tagW, $e.Bounds.Height)
        [System.Windows.Forms.TextRenderer]::DrawText($g, $tagText, $fontMini, $tagRect, $clrSubtle, ([System.Windows.Forms.TextFormatFlags]::Right -bor [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix))
    }
    $rect = New-Object System.Drawing.Rectangle(($e.Bounds.X + 21), $e.Bounds.Y, [Math]::Max(10, $e.Bounds.Width - 27 - $tagW), $e.Bounds.Height)
    $flags = [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix
    [System.Windows.Forms.TextRenderer]::DrawText($g, $mainText, $s.Font, $rect, $clrText, $flags)
})
$sessionCard.Controls.Add($sessionList)

$btnReconnect = New-PillButton -Text (T 'btn.reconnect') -Width 102 -Height 28 -Radius 8 -Variant 'Primary' -BgColor $clrCard
$btnDisconnect = New-PillButton -Text (T 'btn.close') -Width 102 -Height 28 -Radius 8 -Variant 'Danger' -BgColor $clrCard
$sessionCard.Controls.Add($btnReconnect)
$sessionCard.Controls.Add($btnDisconnect)
$sideCard.Controls.Add($sessionCard)

$sessionEmpty = New-Object System.Windows.Forms.Label
$sessionEmpty.Text = T 'sess.empty'
$sessionEmpty.Font = $fontSub
$sessionEmpty.ForeColor = $clrOutline
$sessionEmpty.BackColor = $clrCard
$sessionEmpty.AutoSize = $false
$sessionEmpty.TextAlign = 'MiddleLeft'
$sideCard.Controls.Add($sessionEmpty)

$sideSep2 = New-Object System.Windows.Forms.Panel
$sideSep2.BackColor = $clrDivider
$sideCard.Controls.Add($sideSep2)

$sideTitleFull = New-Object System.Windows.Forms.Label
$sideTitleFull.Text = T 'sec.fullscreen'
$sideTitleFull.Font = $fontCaption
$sideTitleFull.ForeColor = $clrSubtle
$sideTitleFull.BackColor = $clrCard
$sideTitleFull.AutoSize = $false
$sideCard.Controls.Add($sideTitleFull)

$btnFullUsb = New-SideActionButton (T 'btn.full_usb') 'usb'
$btnFullWifi = New-SideActionButton (T 'btn.full_wifi') 'wifi'
$sideCard.Controls.Add($btnFullUsb)
$sideCard.Controls.Add($btnFullWifi)

$sideVersion = $null
try {
    $versionPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'VERSION'
    if (Test-Path -LiteralPath $versionPath) {
        $sideVersion = New-Object System.Windows.Forms.Label
        $sideVersion.Text = 'v' + ((Get-Content -LiteralPath $versionPath -Raw).Trim())
        $sideVersion.Font = $fontSub
        $sideVersion.ForeColor = $clrOutline
        $sideVersion.BackColor = $clrCard
        $sideVersion.AutoSize = $false
        $sideCard.Controls.Add($sideVersion)
    }
} catch {}

# ---------- search row (40) ----------
$searchCard = New-Object System.Windows.Forms.Panel
$searchCard.BackColor = $clrSurface
$searchCard.Tag = @{ Focused = $false }
$searchCard.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $focused = $false
    if ($s.Tag) { $focused = [bool]$s.Tag.Focused }
    $path = New-RoundPath 0.5 0.5 ($s.Width - 1) ($s.Height - 1) 12
    $br = New-Object System.Drawing.SolidBrush($clrCard)
    $g.FillPath($br, $path)
    $br.Dispose()
    if ($focused) {
        $bpath = New-RoundPath 1 1 ($s.Width - 2) ($s.Height - 2) 11
        $pen = New-Object System.Drawing.Pen($clrAccent, 1.5)
        $g.DrawPath($pen, $bpath)
        $pen.Dispose()
        $bpath.Dispose()
    } else {
        $pen = New-Object System.Drawing.Pen($clrOutlineVariant, 1)
        $g.DrawPath($pen, $path)
        $pen.Dispose()
    }
    $path.Dispose()
    $iconColor = $clrMuted
    if ($focused) { $iconColor = $clrAccent }
    $ipen = New-Object System.Drawing.Pen($iconColor, 1.5)
    $ipen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $ipen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $g.DrawEllipse($ipen, 14, 13, 10, 10)
    $g.DrawLine($ipen, 22, 21, 27, 26)
    $ipen.Dispose()
})

$searchBox = New-Object System.Windows.Forms.TextBox
$searchBox.BorderStyle = 'None'
$searchBox.BackColor = $clrCard
$searchBox.ForeColor = $clrText
$searchBox.Font = $fontSub
$searchBox.Location = New-Object System.Drawing.Point(40, 10)
$searchBox.Size = New-Object System.Drawing.Size(408, 18)
$searchBox.Add_GotFocus({
    $searchCard.Tag.Focused = $true
    $searchCard.Invalidate()
    $btnRefresh.Invalidate()
})
$searchBox.Add_LostFocus({
    $searchCard.Tag.Focused = $false
    $searchCard.Invalidate()
    $btnRefresh.Invalidate()
})
$searchBox.Add_HandleCreated({
    param($s, $e)
    try { [void][NativeCue]::SendMessage($s.Handle, 0x1501, [IntPtr]1, (T 'search.placeholder')) } catch {}
})

$btnClearSearch = New-Object System.Windows.Forms.Panel
$btnClearSearch.Size = New-Object System.Drawing.Size(24, 24)
$btnClearSearch.BackColor = $clrCard
$btnClearSearch.Cursor = [System.Windows.Forms.Cursors]::Hand
$btnClearSearch.TabStop = $false
$btnClearSearch.Visible = $false
$btnClearSearch.Tag = @{ Hover = $false }
$btnClearSearch.Add_MouseEnter({ param($s, $e) $s.Tag.Hover = $true; $s.Invalidate() })
$btnClearSearch.Add_MouseLeave({ param($s, $e) $s.Tag.Hover = $false; $s.Invalidate() })
$btnClearSearch.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $color = $clrMuted
    if ($s.Tag -and $s.Tag.Hover) { $color = $clrText }
    $pen = New-Object System.Drawing.Pen($color, 1.5)
    $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $g.DrawLine($pen, 7, 7, 17, 17)
    $g.DrawLine($pen, 17, 7, 7, 17)
    $pen.Dispose()
})
$btnClearSearch.Add_MouseDown({
    param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        $searchBox.Text = ''
        $searchBox.Focus()
    }
})
$searchCard.Controls.Add($searchBox)
$searchCard.Controls.Add($btnClearSearch)
$searchCard.Controls.Add($btnRefresh)
$searchCard.Add_MouseDown({
    param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { $searchBox.Focus() }
})
$form.Controls.Add($searchCard)

# ---------- inline notice banner (离线/操作错误等非阻塞内联提示) ----------
$offlineBanner = New-Object System.Windows.Forms.Panel
$offlineBanner.BackColor = $clrSurface
$offlineBanner.Visible = $false
$offlineBanner.Tag = @{ Kind = 'warning' }
$offlineBanner.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $kind = 'warning'
    if ($s.Tag) { $kind = [string]$s.Tag.Kind }
    $bg = $clrWarnSoft
    $dot = $clrWarning
    if ($kind -eq 'error') { $bg = $clrErrorSoft; $dot = $clrError }
    elseif ($kind -eq 'info') { $bg = $clrAccentContainer; $dot = $clrAccent }
    $path = New-RoundPath 0.5 0.5 ($s.Width - 1) ($s.Height - 1) 10
    $br = New-Object System.Drawing.SolidBrush($bg)
    $g.FillPath($br, $path)
    $br.Dispose()
    $path.Dispose()
    $dotBrush = New-Object System.Drawing.SolidBrush($dot)
    $g.FillEllipse($dotBrush, 14, [int](($s.Height - 8) / 2), 8, 8)
    $dotBrush.Dispose()
})

$offlineLabel = New-Object System.Windows.Forms.Label
$offlineLabel.Text = ''
$offlineLabel.Font = $fontSub
$offlineLabel.ForeColor = $clrText
$offlineLabel.BackColor = $clrWarnSoft
$offlineLabel.AutoSize = $false
$offlineLabel.AutoEllipsis = $true
$offlineLabel.TextAlign = 'MiddleLeft'
$offlineLabel.Size = New-Object System.Drawing.Size(300, 20)
$offlineBanner.Controls.Add($offlineLabel)
$form.Controls.Add($offlineBanner)

$tip = New-Object System.Windows.Forms.ToolTip
$tip.SetToolTip($btnReconnect, (T 'tip.reconn_default'))
$tip.SetToolTip($btnRefresh, (T 'tip.refresh_idle'))
$tip.SetToolTip($btnClearSearch, (T 'search.clear_tip'))
$tip.SetToolTip($devWifiRow, (T 'tip.wifi_default'))

# ---------- list card ----------
$listCard = New-Object System.Windows.Forms.Panel
$listCard.BackColor = $clrSurface
$listCard.Padding = New-Object System.Windows.Forms.Padding(4)
$listCard.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $path = New-RoundPath 0.5 0.5 ($s.Width - 1) ($s.Height - 1) 14
    $br = New-Object System.Drawing.SolidBrush($clrCard)
    $g.FillPath($br, $path)
    $br.Dispose()
    $pen = New-Object System.Drawing.Pen($clrOutlineVariant, 1)
    $g.DrawPath($pen, $path)
    $pen.Dispose()
    $path.Dispose()
})

$listBox = New-Object AppListControl
$listBox.Dock = 'Fill'
$listBox.BackColor = $clrCard
$listBox.OpenCaption = T 'btn.open_row'
$listBox.ReconnectCaption = T 'btn.reconnect_row'
$listBox.CountSuffix = T 'count.suffix'
$listBox.RunningBadgeText = T 'badge.running'
$listBox.PinnedHeaderText = T 'sec.pinned'
$listBox.RecentHeaderText = T 'sec.recent'
$listBox.SetFonts($script:uiFontName, $script:monoFontName)
$listCard.Controls.Add($listBox)
$form.Controls.Add($listCard)

# ---------- footer hint bar (40, no primary button) ----------
$footer = New-Object System.Windows.Forms.Panel
$footer.BackColor = $clrSurface

$footerHints = New-Object System.Windows.Forms.Panel
$footerHints.BackColor = $clrSurface
$footerHints.Visible = $true
$footerHints.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $keys = @('↑↓', '↵', 'Esc')
    $x = 0
    foreach ($k in $keys) {
        $kw = [System.Windows.Forms.TextRenderer]::MeasureText($k, $fontKey).Width
        $w = [Math]::Max(20, ($kw + 10))
        $r = New-Object System.Drawing.Rectangle($x, 5, $w, 18)
        $p = New-RoundPath ($r.X + 0.5) ($r.Y + 0.5) ($r.Width - 1) ($r.Height - 1) 4
        $b = New-Object System.Drawing.SolidBrush($clrCard)
        $g.FillPath($b, $p)
        $b.Dispose()
        $pen = New-Object System.Drawing.Pen($clrBorder, 1)
        $g.DrawPath($pen, $p)
        $pen.Dispose()
        $p.Dispose()
        [System.Windows.Forms.TextRenderer]::DrawText($g, $k, $fontKey, $r, $clrMuted, ([System.Windows.Forms.TextFormatFlags]::HorizontalCenter -bor [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix))
        $x += $w + 5
    }
})
$footer.Controls.Add($footerHints)

$footerInfo = New-Object System.Windows.Forms.Label
$footerInfo.Text = T 'foot.total' @(0)
$footerInfo.Font = $fontSub
$footerInfo.ForeColor = $clrMuted
$footerInfo.BackColor = $clrSurface
$footerInfo.AutoSize = $false
$footerInfo.AutoEllipsis = $true
$footerInfo.TextAlign = 'MiddleLeft'
$footerInfo.Size = New-Object System.Drawing.Size(300, 28)
$footer.Controls.Add($footerInfo)
$form.Controls.Add($footer)

$script:allApps = @()
$script:filtered = @()
$script:listSignature = $null
$script:lastListKeyword = $null
$script:serial = $null
$script:cacheTime = ''
$script:cacheStamp = $null
$script:footNote = ''
$script:footError = $false
$script:refreshing = $false
$script:refreshProc = $null
$script:reconnecting = $false
$script:enablingWifi = $false
$script:sessionVisible = $false
$script:sessions = @()
$script:sessionSelectedPid = 0
$script:suppressSessionSelect = $false
$script:sessionListSig = ''
$script:runningPackages = @()
$script:runningPackagesSig = ''
$script:offlineVisible = $false
$script:noticeKind = ''
$script:rowMenu = $null
$script:wifiMenu = $null
$script:hasUsb = $false
$script:hasNet = $false
$script:usbSerial = ''
$script:cacheSerial = ''

function Update-Layout {
    $w = $form.ClientSize.Width
    $h = $form.ClientSize.Height
    $margin = 16
    $gap = 12
    $sideW = 236
    $sideH = $h - 2 * $margin
    if ($sideH -lt 300) { $sideH = 300 }
    $sideCard.Location = New-Object System.Drawing.Point($margin, $margin)
    $sideCard.Size = New-Object System.Drawing.Size($sideW, $sideH)
    $sideTitleDevices.Location = New-Object System.Drawing.Point(14, 14)
    $sideTitleDevices.Size = New-Object System.Drawing.Size(($sideW - 28), 18)
    $devWifiRow.Location = New-Object System.Drawing.Point(14, 38)
    $devWifiRow.Size = New-Object System.Drawing.Size(($sideW - 28), 40)
    $devUsbRow.Location = New-Object System.Drawing.Point(14, 80)
    $devUsbRow.Size = New-Object System.Drawing.Size(($sideW - 28), 40)
    $sideSep1.Location = New-Object System.Drawing.Point(14, 128)
    $sideSep1.Size = New-Object System.Drawing.Size(($sideW - 28), 1)
    $sideTitleSession.Location = New-Object System.Drawing.Point(14, 140)
    $sideTitleSession.Size = New-Object System.Drawing.Size(208, 18)
    $sessCount = 0
    if ($null -ne $sessionList) { $sessCount = $sessionList.Items.Count }
    $sessRows = $sessCount
    if ($sessRows -lt 1) { $sessRows = 1 }
    if ($sessRows -gt 3) { $sessRows = 3 }
    $sessListH = $sessRows * 30
    $sessBtnsY = $sessListH + 8
    $sessCardH = $sessBtnsY + 28
    $innerW = $sideW - 28
    $btnHalfW = [int][Math]::Floor(($innerW - 8) / 2)
    $sessionCard.Location = New-Object System.Drawing.Point(14, 162)
    $sessionCard.Size = New-Object System.Drawing.Size($innerW, $sessCardH)
    $sessionList.Location = New-Object System.Drawing.Point(0, 0)
    $sessionList.Size = New-Object System.Drawing.Size($innerW, $sessListH)
    $btnReconnect.Size = New-Object System.Drawing.Size($btnHalfW, 28)
    $btnReconnect.Location = New-Object System.Drawing.Point(0, $sessBtnsY)
    $btnDisconnect.Size = New-Object System.Drawing.Size(($innerW - 8 - $btnHalfW), 28)
    $btnDisconnect.Location = New-Object System.Drawing.Point(($btnHalfW + 8), $sessBtnsY)
    $sessionEmpty.Location = New-Object System.Drawing.Point(14, 164)
    $sessionEmpty.Size = New-Object System.Drawing.Size($innerW, 28)
    $cardBottomY = 162 + $sessCardH
    $pinnedSep2Y = $sideH - 146
    $sep2Y = [Math]::Max(($cardBottomY + 14), $pinnedSep2Y)
    $sideSep2.Location = New-Object System.Drawing.Point(14, $sep2Y)
    $sideSep2.Size = New-Object System.Drawing.Size($innerW, 1)
    $titleFullY = $sep2Y + 12
    $sideTitleFull.Location = New-Object System.Drawing.Point(14, $titleFullY)
    $sideTitleFull.Size = New-Object System.Drawing.Size(($sideW - 28), 18)
    $btnFullUsb.Location = New-Object System.Drawing.Point(14, ($titleFullY + 22))
    $btnFullUsb.Size = New-Object System.Drawing.Size($innerW, 34)
    $btnFullWifi.Location = New-Object System.Drawing.Point(14, ($titleFullY + 22 + 42))
    $btnFullWifi.Size = New-Object System.Drawing.Size($innerW, 34)
    if ($null -ne $sideVersion) {
        $sideVersion.Location = New-Object System.Drawing.Point(14, ($sideH - 26))
        $sideVersion.Size = New-Object System.Drawing.Size($innerW, 16)
    }
    $rightX = $margin + $sideW + $gap
    $rightW = $w - $rightX - $margin
    if ($rightW -lt 260) { $rightW = 260 }
    $searchCard.Location = New-Object System.Drawing.Point($rightX, $margin)
    $searchCard.Size = New-Object System.Drawing.Size($rightW, 38)
    $searchBox.Location = New-Object System.Drawing.Point(40, 10)
    $searchBox.Size = New-Object System.Drawing.Size([Math]::Max(40, $rightW - 108), 18)
    $btnClearSearch.Location = New-Object System.Drawing.Point(($rightW - 64), 7)
    $btnRefresh.Location = New-Object System.Drawing.Point(($rightW - 8 - $btnRefresh.Width), 5)
    $footerH = 36
    $footer.Location = New-Object System.Drawing.Point($rightX, ($h - $margin - $footerH))
    $footer.Size = New-Object System.Drawing.Size($rightW, $footerH)
    $footerHints.Location = New-Object System.Drawing.Point(4, 4)
    $footerHints.Size = New-Object System.Drawing.Size(96, 28)
    $footerInfo.Location = New-Object System.Drawing.Point(108, 4)
    $footerInfo.Size = New-Object System.Drawing.Size([Math]::Max(60, $rightW - 108), 28)
    $singleLineH = 20
    try { $singleLineH = [System.Windows.Forms.TextRenderer]::MeasureText('测Ag', $fontSub).Height } catch {}
    $bannerH = [Math]::Max(32, ($singleLineH + 12))
    if ($script:offlineVisible -and $offlineLabel.Text) {
        $labelW = [Math]::Max(40, $rightW - 44)
        $measureH = $singleLineH
        try {
            $measured = [System.Windows.Forms.TextRenderer]::MeasureText($offlineLabel.Text, $fontSub, (New-Object System.Drawing.Size($labelW, 400)), [System.Windows.Forms.TextFormatFlags]::WordBreak)
            $measureH = $measured.Height
        } catch {}
        # 超过单行时扩展为两行高度，超长文本由省略号与 tooltip 兜底
        if ($measureH -gt ($singleLineH + 4)) { $bannerH = [Math]::Max(50, ($singleLineH * 2) + 14) }
    }
    $bannerY = $margin + 38 + $gap
    $offlineBanner.Location = New-Object System.Drawing.Point($rightX, $bannerY)
    $offlineBanner.Size = New-Object System.Drawing.Size($rightW, $bannerH)
    $offlineLabel.Location = New-Object System.Drawing.Point(32, 6)
    $offlineLabel.Size = New-Object System.Drawing.Size([Math]::Max(40, $rightW - 44), ($bannerH - 12))
    $listTop = $bannerY
    if ($script:offlineVisible) { $listTop = $bannerY + $bannerH + 8 }
    $listBottom = $h - $margin - $footerH - $gap
    $listH = $listBottom - $listTop
    if ($listH -lt 80) { $listH = 80 }
    $listCard.Location = New-Object System.Drawing.Point($rightX, $listTop)
    $listCard.Size = New-Object System.Drawing.Size($rightW, $listH)
    # 自绘圆角边框的 Panel 在放大时只会重绘新增区域，旧边框会残留在内部；尺寸变化后整体重绘
    $sideCard.Invalidate()
    $searchCard.Invalidate()
    $listCard.Invalidate()
    $offlineBanner.Invalidate()
}

function Get-FullScreenHint([string]$Kind) {
    if ($Kind -eq 'usb') {
        if ($script:hasUsb) { return (T 'tip.full_usb_ok') }
        return (T 'tip.full_usb_no')
    }
    $wifiDisp = if ($script:activeWifiSerial) { $script:activeWifiSerial } else { $tcpip }
    if ($script:hasNet) { return (T 'tip.full_wifi_ok' @($wifiDisp)) }
    return (T 'tip.full_wifi_no')
}

function Update-DeviceUi {
    $usbSub = T 'dev.usb_none'
    if ($script:hasUsb) {
        if ($script:usbSerial) { $usbSub = $script:usbSerial } else { $usbSub = T 'dev.connected' }
    }
    $devUsbRow.Tag.Online = [bool]$script:hasUsb
    $devUsbRow.Tag.Sub = $usbSub
    $devUsbRow.Invalidate()
    $devWifiRow.Tag.Online = [bool]$script:hasNet
    $wifiDisp = if ($script:hasNet -and $script:activeWifiSerial) { $script:activeWifiSerial } else { $tcpip }
    $devWifiRow.Tag.Sub = $wifiDisp
    if ($script:hasNet) {
        $devWifiRow.Tag.ActionText = ''
        $devWifiRow.Tag.ActionAccent = $false
        $devWifiRow.Cursor = [System.Windows.Forms.Cursors]::Default
        $tip.SetToolTip($devWifiRow, (T 'tip.wifi_online' @($wifiDisp)))
    } elseif ($script:hasUsb) {
        $devWifiRow.Tag.ActionText = T 'dev.enable_wifi'
        $devWifiRow.Tag.ActionAccent = $true
        $devWifiRow.Cursor = [System.Windows.Forms.Cursors]::Hand
        $tip.SetToolTip($devWifiRow, (T 'tip.wifi_enable'))
    } else {
        $devWifiRow.Tag.ActionText = T 'dev.reconnect'
        $devWifiRow.Tag.ActionAccent = $false
        $devWifiRow.Cursor = [System.Windows.Forms.Cursors]::Hand
        $tip.SetToolTip($devWifiRow, (T 'tip.wifi_retry'))
    }
    $devWifiRow.Invalidate()
    $btnFullUsb.Tag.Disabled = (-not $script:hasUsb)
    $btnFullUsb.Tag.StateOk = [bool]$script:hasUsb
    if ($script:hasUsb) { $btnFullUsb.Cursor = [System.Windows.Forms.Cursors]::Hand } else { $btnFullUsb.Cursor = [System.Windows.Forms.Cursors]::Default }
    if ($script:hasUsb) { $btnFullUsb.Tag.State = T 'dev.connected' } else { $btnFullUsb.Tag.State = T 'dev.disconnected' }
    $btnFullUsb.Invalidate()
    $btnFullWifi.Tag.Disabled = (-not $script:hasNet)
    $btnFullWifi.Tag.StateOk = [bool]$script:hasNet
    if ($script:hasNet) { $btnFullWifi.Cursor = [System.Windows.Forms.Cursors]::Hand } else { $btnFullWifi.Cursor = [System.Windows.Forms.Cursors]::Default }
    if ($script:hasNet) { $btnFullWifi.Tag.State = T 'dev.connected' } else { $btnFullWifi.Tag.State = T 'dev.disconnected' }
    $btnFullWifi.Invalidate()
    $tip.SetToolTip($btnFullUsb, (Get-FullScreenHint 'usb'))
    $tip.SetToolTip($btnFullWifi, (Get-FullScreenHint 'wifi'))
}

function Set-DeviceStatus {
    param([string]$Serial, [bool]$Online)
    if ($Online -and $Serial) { $script:cacheSerial = $Serial } else { $script:cacheSerial = '' }
    Update-DeviceUi
}

function Get-SerialsFromAdbOutput([string]$Text) {
    return @(Parse-AdbDevicesOutput -Output $Text)
}

function Start-AdbAsync([string]$Arguments) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $adb
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.CreateNoWindow = $true
    return [System.Diagnostics.Process]::Start($psi)
}

function Start-ProbeAdb([string]$Stage, [string]$Arguments) {
    $p = Start-AdbAsync $Arguments
    $script:probeStage = $Stage
    $script:probeProc = $p
    $script:probeOutTask = $p.StandardOutput.ReadToEndAsync()
    $script:probeStartedAt = [datetime]::UtcNow
}

function Stop-DeviceProbe {
    $wasFullProbe = [bool]($script:probeStage -and -not $script:probeDevicesOnly)
    if ($script:probeProc) {
        try { if (-not $script:probeProc.HasExited) { $script:probeProc.Kill() } } catch {}
        try { $script:probeProc.Dispose() } catch {}
        $script:probeProc = $null
    }
    $script:probeOutTask = $null
    $script:probeTargetTcpip = ''
    $script:probeStage = ''
    $script:probeMdnsCandidate = ''
    $script:probeMdnsQueue = @()
    $script:probeNotifyOnFinish = $false
    $script:probeDevicesOnly = $false
    if ($wasFullProbe) { $script:lastWifiAutoRetryAt = [datetime]::UtcNow }
    if ($script:probeTimer) { $script:probeTimer.Stop() }
}

function Get-DeviceAvailabilitySig {
    param([bool]$Usb, [bool]$Wifi)
    $usbSig = if ($Usb) { [string]$script:usbSerial } else { '' }
    $wifiSig = if ($Wifi) { [string]$script:activeWifiSerial } else { '' }
    return ('{0}|{1}|{2}|{3}' -f $Usb, $Wifi, $usbSig, $wifiSig)
}

function Set-FullScreenAvailability {
    param([bool]$Usb, [bool]$Wifi)
    $script:hasUsb = $Usb
    $script:hasNet = $Wifi
    $script:lastDeviceStateSig = Get-DeviceAvailabilitySig -Usb $Usb -Wifi $Wifi
    Update-DeviceUi
}

function Start-DeviceProbe {
    param([switch]$DevicesOnly)
    if ($script:probeStage) { return }
    $now = [datetime]::UtcNow
    if (($now - $script:lastProbeAt).TotalMilliseconds -lt 1500) { return }
    $script:lastProbeAt = $now
    try {
        $script:probeDevicesOnly = [bool]$DevicesOnly
        $script:probeTargetTcpip = $tcpip
        Start-ProbeAdb 'devices' 'devices'
        $script:probeTimer.Start()
    } catch {
        Write-AppLog -Level DEBUG -Component 'device' -Message ("设备可用性探测失败: " + $_.Exception.Message)
        $notifyFail = [bool]$script:probeNotifyOnFinish
        Stop-DeviceProbe
        if (-not $DevicesOnly) { $script:lastWifiAutoRetryAt = [datetime]::UtcNow }
        if ($notifyFail) {
            Show-InlineNotice -Kind 'error' -Text (T 'err.wifi_no_plain')
        }
    }
}

function Update-OptionUi {
    Update-SessionUi
}

function Format-SessionTitle($sess) {
    $title = [string]$sess.Title
    if ($sess.Kind -eq 'usb-full') { $title = T 'sess.usb_title' }
    elseif ($sess.Kind -eq 'wifi-full') { $title = T 'sess.wifi_title' }
    elseif (-not $title) { $title = [string]$sess.Package }
    if (-not $title) { $title = T 'sess.default_title' }
    return $title
}

function Format-SessionDisplay($sess) {
    $title = Format-SessionTitle $sess
    $audioText = T 'sess.audio_muted'
    if ($sess.Audio) { $audioText = T 'sess.audio_on' }
    return ($title + ' · ' + $audioText)
}

function Get-SelectedSession {
    $idx = $sessionList.SelectedIndex
    if ($idx -ge 0 -and $idx -lt @($script:sessions).Count) { return $script:sessions[$idx] }
    return $null
}

function Update-SessionButtons {
    $sess = Get-SelectedSession
    $has = [bool]$sess
    $disabled = (-not $has)
    $reChanged = ([bool]$btnReconnect.Tag.Disabled -ne $disabled)
    $diChanged = ([bool]$btnDisconnect.Tag.Disabled -ne $disabled)
    $btnReconnect.Tag.Disabled = $disabled
    $btnDisconnect.Tag.Disabled = $disabled
    if ($has) {
        $title = Format-SessionTitle $sess
        $modeText = T 'mode.normal'
        if ($script:compactMode) { $modeText = T 'mode.compact' } elseif ($script:alwaysOnTop) { $modeText = T 'mode.top' }
        $reTip = T 'tip.reconn_sel' @($title, $modeText)
        $diTip = T 'tip.close_sel' @($title)
    } else {
        $reTip = T 'tip.reconn_default'
        $diTip = T 'tip.close_default'
    }
    if ($tip.GetToolTip($btnReconnect) -ne $reTip) { $tip.SetToolTip($btnReconnect, $reTip) }
    if ($tip.GetToolTip($btnDisconnect) -ne $diTip) { $tip.SetToolTip($btnDisconnect, $diTip) }
    $cur = if ($has) { [System.Windows.Forms.Cursors]::Hand } else { [System.Windows.Forms.Cursors]::Default }
    if ($btnReconnect.Cursor -ne $cur) { $btnReconnect.Cursor = $cur }
    if ($btnDisconnect.Cursor -ne $cur) { $btnDisconnect.Cursor = $cur }
    if ($reChanged) { $btnReconnect.Invalidate() }
    if ($diChanged) { $btnDisconnect.Invalidate() }
}

function Update-SessionUi {
    $list = @(Get-ActiveSessions)
    $script:sessions = $list
    $script:sessionVisible = ($list.Count -gt 0)
    $selPid = [int]$script:sessionSelectedPid
    $sigParts = @()
    foreach ($it in $list) {
        $sigParts += ("{0}|{1}|{2}|{3}|{4}" -f $it.ProcessId, $it.Kind, $it.Package, $it.Title, ([int][bool]$it.Audio))
    }
    $sig = ($sigParts -join "`n")
    $listChanged = ($sig -ne $script:sessionListSig)
    if ($listChanged) {
        $script:sessionListSig = $sig
        $script:suppressSessionSelect = $true
        try {
            $sessionList.BeginUpdate()
            try {
                $sessionList.Items.Clear()
                foreach ($it in $list) {
                    $text = Format-SessionDisplay $it
                    [void]$sessionList.Items.Add($text)
                }
            } finally {
                $sessionList.EndUpdate()
            }
        } finally {
            $script:suppressSessionSelect = $false
        }
    }
    $selIdx = -1
    for ($i = 0; $i -lt $list.Count; $i++) {
        if ([int]$list[$i].ProcessId -eq $selPid) { $selIdx = $i; break }
    }
    if ($selIdx -lt 0 -and $list.Count -gt 0) { $selIdx = 0 }
    $selectionChanged = ($sessionList.SelectedIndex -ne $selIdx)
    if ($selectionChanged) { $sessionList.SelectedIndex = $selIdx }
    if ($selIdx -ge 0) {
        $script:sessionSelectedPid = [int]$list[$selIdx].ProcessId
        # 仅在选择变化（含列表重建）时滚动到选中项，避免 1.5 秒刷新打断用户手动滚动
        if ($selectionChanged) { $sessionList.TopIndex = $selIdx }
    } else {
        $script:sessionSelectedPid = 0
    }
    $runPkgs = @($list | Where-Object { $_.Kind -eq 'single' -and $_.Package } | ForEach-Object { [string]$_.Package } | Sort-Object -Unique)
    $runSig = ($runPkgs -join ',')
    $runChanged = ($runSig -ne $script:runningPackagesSig)
    if ($runChanged) {
        $script:runningPackages = $runPkgs
        $script:runningPackagesSig = $runSig
    }
    $newTitle = T 'sec.sessions' @($list.Count)
    if ($sideTitleSession.Text -ne $newTitle) { $sideTitleSession.Text = $newTitle }
    $visChanged = ($sessionCard.Visible -ne $script:sessionVisible)
    if ($visChanged) {
        $sessionCard.Visible = $script:sessionVisible
        $sessionEmpty.Visible = (-not $script:sessionVisible)
    }
    Update-SessionButtons
    if ($listChanged -or $visChanged) { Update-Layout }
    Update-ChooserTrayText $list.Count
    if ($runChanged) { Update-List $searchBox.Text }
}

function Update-ChooserTrayText([int]$SessionCount) {
    if (-not $script:chooserTray) { return }
    try {
        if ($SessionCount -gt 0) {
            $script:chooserTray.Text = T 'tray.active' @($SessionCount)
        } else {
            $script:chooserTray.Text = T 'tray.idle'
        }
    } catch {}
}

function Focus-SessionWindow($sess) {
    if (-not $sess) { return }
    try {
        $p = Get-Process -Id ([int]$sess.ProcessId) -ErrorAction Stop
        if (-not $p -or $p.ProcessName -ne 'scrcpy') { return }
        if ($sess.StartTicks -gt 0) {
            if ([Math]::Abs($p.StartTime.ToUniversalTime().Ticks - [int64]$sess.StartTicks) -gt 20000000) { return }
        }
        $p.Refresh()
        if ($p.MainWindowHandle -ne [IntPtr]::Zero) {
            [NativeCue]::ShowAndActivate($p.MainWindowHandle)
        }
    } catch {}
}

function Invoke-Disconnect {
    $sess = Get-SelectedSession
    if (-not $sess) { Update-SessionUi; return }
    Write-AppLog -Component 'session' -Message ("主动关闭选中会话: pid={0} kind={1} pkg={2} title={3}" -f $sess.ProcessId, $sess.Kind, $sess.Package, $sess.Title)
    if (Stop-Session $sess) {
        $script:sessionSelectedPid = 0
        $script:footNote = T 'foot.closed_sess'
        $script:footError = $false
    } else {
        $script:footNote = T 'foot.close_fail'
        $script:footError = $true
    }
    Update-SessionUi
    Update-StatusText $searchBox.Text
}

function Invoke-Reconnect($TargetSession = $null) {
    if ($script:reconnecting) { return }
    $script:reconnecting = $true
    try {
        Sync-WindowOptionsFromConfig
        $sess = if ($TargetSession) { $TargetSession } else { Get-SelectedSession }
        if (-not $sess) { Update-SessionUi; return }
        Write-AppLog -Component 'reconnect' -Message ("重连选中会话: pid={0} kind={1} pkg={2} serial={3}" -f $sess.ProcessId, $sess.Kind, $sess.Package, $sess.Serial)
        if ($sess.Kind -eq 'single') {
            if (-not $sess.Package) { return }
            $serial = $sess.Serial
            $devs = @(Get-AdbDevices)
            if (-not $serial -or $devs -notcontains $serial) { $serial = Get-DeviceSerial }
            if (-not $serial) {
                Show-InlineNotice -Kind 'error' -Text (T 'err.no_phone_reconn')
                return
            }
            $ok = Start-SingleApp $serial $sess.Package $sess.Title
            if ($ok) {
                $title = Format-SessionTitle $sess
                $script:footNote = T 'foot.reconnected' @($title)
                $script:footError = $false
                $script:sessionSelectedPid = [int]$script:overlayPid
                Update-SessionUi
                Update-StatusText $searchBox.Text
            } else {
                Show-InlineNotice -Kind 'error' -Text (T 'err.reconn_fail')
            }
            return
        }
        if ($sess.Kind -eq 'usb-full') {
            $usb = @(Get-AdbDevices | Where-Object { -not (Test-IsWirelessSerial -Serial $_) } | Select-Object -First 1)
            if (-not $usb -or $usb.Count -eq 0) {
                Show-InlineNotice -Kind 'error' -Text (T 'err.no_usb_reconn')
                return
            }
            [void](Start-FullScreen 'usb')
            return
        }
        if ($sess.Kind -eq 'wifi-full') {
            $wifiTarget = Resolve-WifiDevice
            if (-not $wifiTarget) {
                Show-InlineNotice -Kind 'error' -Text (T 'err.no_wifi_reconn')
                return
            }
            [void](Start-FullScreen 'wifi')
        }
    } finally {
        $script:reconnecting = $false
    }
}

function Set-NoticeStyle([string]$Kind) {
    $bg = $clrWarnSoft
    if ($Kind -eq 'error') { $bg = $clrErrorSoft } elseif ($Kind -eq 'info') { $bg = $clrAccentContainer }
    $offlineBanner.Tag.Kind = $Kind
    $offlineBanner.BackColor = $bg
    $offlineLabel.BackColor = $bg
    $offlineBanner.Invalidate()
}

function Show-InlineNotice {
    param([string]$Text, [string]$Kind = 'warning')
    if (-not $Text) { return }
    Set-NoticeStyle $Kind
    $oldText = [string]$offlineLabel.Text
    $offlineLabel.Text = $Text
    if ($tip) {
        $tip.SetToolTip($offlineLabel, $Text)
        $tip.SetToolTip($offlineBanner, $Text)
    }
    $changed = (-not $script:offlineVisible) -or ($oldText -ne $Text)
    $script:offlineVisible = $true
    $script:noticeKind = $Kind
    $offlineBanner.Visible = $true
    if ($changed) { Update-Layout }
    if ($Kind -eq 'error' -and -not $form.Visible -and $script:chooserTray) {
        try { $script:chooserTray.ShowBalloonTip(2500, 'scrcpy-launcher', $Text, [System.Windows.Forms.ToolTipIcon]::Warning) } catch {}
    }
}

function Clear-InlineNotice {
    $changed = [bool]$script:offlineVisible
    $script:offlineVisible = $false
    $offlineBanner.Visible = $false
    $script:noticeKind = ''
    if ($changed) { Update-Layout }
}

function Set-OfflineBanner {
    param([bool]$Show, [string]$Text = '')
    if ($Show) { Show-InlineNotice -Text $Text -Kind 'warning' } else { Clear-InlineNotice }
}

function Update-StatusText([string]$keyword) {
    $k = $keyword.Trim()
    $summary = T 'foot.total' @($script:allApps.Count)
    if ($k -or $script:filtered.Count -ne $script:allApps.Count) { $summary += ' · ' + (T 'foot.shown' @($script:filtered.Count)) }
    $t = Format-CacheTime
    if ($t) { $summary += ' · ' + (T 'foot.cache' @($t)) }
    $line = $summary
    if ($script:footNote) { $line += ' · ' + $script:footNote }
    $footerInfo.Text = $line
    if ($script:footError) {
        $footerInfo.ForeColor = $clrError
    } else {
        $footerInfo.ForeColor = $clrMuted
    }
}

function Set-AppPinned([string]$Package, [bool]$Pin) {
    if (-not $Package) { return }
    $new = @(Set-PackagePinned -Pinned @($script:pinned) -Package $Package -Pin $Pin)
    $script:pinned = $new
    try {
        Set-PinnedInConfig -ConfigFile $configFile -Pinned $new
        Write-AppLog -Component 'config' -Message ("置顶已写回: package={0} pin={1} pinned={2}" -f $Package, $Pin, ($new -join ','))
    } catch {
        Write-AppLog -Level ERROR -Component 'config' -Message ("保存置顶失败: " + $_.Exception.Message)
        Show-InlineNotice -Kind 'error' -Text (T 'err.save_pin' @($_.Exception.Message))
    }
    $script:allApps = @(Sort-AppList -Apps $script:allApps -Pinned $script:pinned)
    Update-List $searchBox.Text
}

function Update-List([string]$keyword) {
    $prevPkg = ''
    if ($listBox.SelectedIndex -ge 0 -and $listBox.SelectedIndex -lt $script:filtered.Count) {
        $prevPkg = $script:filtered[$listBox.SelectedIndex].Package
    }
    $prevScroll = $listBox.ScrollOffset
    $k = $keyword.Trim()
    $sameKeyword = ($k -eq $script:lastListKeyword)
    $script:lastListKeyword = $k
    $newFiltered = @(Filter-AppList -Apps $script:allApps -Keyword $k)
    $script:filtered = $newFiltered
    $pinnedCount = 0
    foreach ($a in $script:filtered) {
        if ($script:pinned -contains [string]$a.Package) { $pinnedCount++ } else { break }
    }
    $sig = ($newFiltered | ForEach-Object { "$($_.Package)|$($_.Label)|$($_.Count)|$([int]($script:pinned -contains [string]$_.Package))|$([int]($script:runningPackages -contains [string]$_.Package))" }) -join "`n"
    if ($sig -ne $script:listSignature) {
        $script:listSignature = $sig
        $rows = New-Object 'System.Collections.Generic.List[AppListRow]'
        foreach ($a in $script:filtered) {
            $isPinned = $script:pinned -contains [string]$a.Package
            $isRunning = $script:runningPackages -contains [string]$a.Package
            $row = New-Object AppListRow -ArgumentList @([string]$a.Label, [string]$a.Package, [int]$a.Count, [bool]$isPinned, [bool]$isRunning)
            $rows.Add($row)
        }
        $listBox.SetRows($rows)
        $sel = 0
        if ($prevPkg) {
            for ($i = 0; $i -lt $script:filtered.Count; $i++) {
                if ($script:filtered[$i].Package -eq $prevPkg) { $sel = $i; break }
            }
        }
        if ($script:filtered.Count -gt 0) {
            $listBox.SelectedIndex = $sel
            if ($sameKeyword) { $listBox.ScrollOffset = $prevScroll }
        }
    }
    $listBox.PinnedCount = $pinnedCount
    $listBox.Grouped = ($k.Length -eq 0)
    if ($script:filtered.Count -eq 0) {
        $listBox.Loading = $false
        if ($script:allApps.Count -eq 0 -and $script:refreshing) {
            $listBox.Loading = $true
            $listBox.EmptyTitle = ''
            $listBox.EmptyHint = ''
            $listBox.EmptyActionText = ''
            $listBox.ShowEmptyAction = $false
        } elseif ($k) {
            $listBox.EmptyTitle = T 'empty.no_match_title'
            $listBox.EmptyHint = T 'empty.no_match_hint'
            $listBox.EmptyActionText = T 'empty.clear_action'
            $listBox.ShowEmptyAction = $true
        } else {
            $listBox.EmptyTitle = T 'empty.no_apps_title'
            $listBox.EmptyHint = T 'empty.no_apps_hint'
            $listBox.EmptyActionText = ''
            $listBox.ShowEmptyAction = $false
        }
    } else {
        $listBox.Loading = $false
        $listBox.EmptyTitle = ''
        $listBox.EmptyHint = ''
        $listBox.EmptyActionText = ''
        $listBox.ShowEmptyAction = $false
    }
    $listBox.Invalidate()
    Update-StatusText $keyword
}

function Apply-Cache {
    $c = Read-Cache
    if (-not $c) { return $false }
    $script:cacheStamp = $c.Stamp
    $script:cacheTime = $c.FetchedAt
    if ($c.Serial) { $script:serial = $c.Serial }
    $script:allApps = @(Sort-AppList -Apps $c.Apps -Pinned $script:pinned)
    if ($script:serial) { Set-DeviceStatus $script:serial $true } else { Set-DeviceStatus '' $false }
    return $true
}

function Format-CacheTime {
    return (Format-CacheTimeText -FetchedAt $script:cacheTime)
}

function Test-CacheFresh {
    return (Test-CacheFreshness -CacheStamp $script:cacheStamp -AppCount $script:allApps.Count -RefreshHours $script:refreshHours)
}

function Set-RefreshBusy([bool]$Busy) {
    if (-not $btnRefresh -or -not $btnRefresh.Tag) { return }
    $btnRefresh.Tag.Busy = $Busy
    $btnRefresh.Tag.Disabled = $Busy
    $btnRefresh.Tag.Hover = $false
    $btnRefresh.Tag.Pressed = $false
    if ($Busy) {
        $btnRefresh.Cursor = [System.Windows.Forms.Cursors]::Default
        $tip.SetToolTip($btnRefresh, (T 'tip.refresh_busy'))
        if ($script:spinTimer) { $script:spinTimer.Start() }
    } else {
        $btnRefresh.Tag.SpinAngle = 0
        $btnRefresh.Cursor = [System.Windows.Forms.Cursors]::Hand
        $tip.SetToolTip($btnRefresh, (T 'tip.refresh_idle'))
        if ($script:spinTimer) { $script:spinTimer.Stop() }
    }
    $btnRefresh.Invalidate()
}

$script:refreshUserInitiated = $false

function Start-BackgroundRefresh {
    param([switch]$UserInitiated)
    Cancel-DeferredRefresh
    if ($script:refreshing) { return }
    if ($script:offlineVisible -and $script:noticeKind -eq 'error') { Clear-InlineNotice }
    $script:refreshing = $true
    $script:refreshUserInitiated = [bool]$UserInitiated
    $script:footNote = T 'foot.refreshing'
    $script:footError = $false
    Write-AppLog -Component 'refresh' -Message '开始后台刷新缓存'
    Update-List $searchBox.Text
    $psArgs = @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $PSCommandPath + '"'), '-RefreshCache')
    $script:refreshProc = Start-Process -FilePath $script:psExePath -ArgumentList $psArgs -WindowStyle Hidden -PassThru
    if (-not $script:refreshProc) {
        $script:refreshing = $false
        $script:refreshUserInitiated = $false
        $script:footNote = T 'foot.refresh_fail'
        $script:footError = $true
        Write-AppLog -Level ERROR -Component 'refresh' -Message '后台刷新进程启动失败'
        Update-List $searchBox.Text
        return
    }
    Set-RefreshBusy $true
    $script:timer.Start()
}

function Resolve-LiveDeviceSerial {
    # 每次打开单应用时实时探测在线设备（USB 优先，其次无线），避免拔线/插线后命中过期缓存状态
    $live = Get-DeviceSerial
    if ($live) {
        if (Test-IsWirelessSerial -Serial $live) {
            $script:hasUsb = $false
            $script:usbSerial = ''
            $script:hasNet = $true
            $script:activeWifiSerial = [string]$live
        } else {
            $script:hasUsb = $true
            $script:usbSerial = [string]$live
        }
        Update-DeviceUi
    } else {
        $script:hasUsb = $false
        $script:usbSerial = ''
        $script:hasNet = $false
        $script:activeWifiSerial = ''
        Update-DeviceUi
    }
    return $live
}

function Enable-WirelessFromUsb {
    if ($script:enablingWifi) { return }
    if (-not $script:hasUsb -or -not $script:usbSerial) {
        Show-InlineNotice -Kind 'error' -Text (T 'err.no_usb_enable')
        return
    }
    $script:enablingWifi = $true
    try {
        Stop-DeviceProbe
        $usb = [string]$script:usbSerial
        $activeSessions = @(Get-ActiveSessions)
        $usbSessions = @($activeSessions | Where-Object { $_.Kind -eq 'usb-full' -or ($_.Kind -eq 'single' -and $_.Serial -eq $usb) })
        if ($usbSessions.Count -gt 0) {
            $ans = [System.Windows.Forms.MessageBox]::Show(
                $form,
                (T 'dlg.enable_wifi_confirm'),
                'scrcpy-launcher',
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Question
            )
            if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
            Stop-DeviceProbe
        }
        Write-AppLog -Component 'device' -Message ("尝试从 USB 开启无线 5555: usb=" + $usb)
        Show-InlineNotice -Kind 'info' -Text (T 'info.enabling_wifi')
        $form.Refresh()
        $ip = $null
        foreach ($iface in @('wlan0', 'wlan1')) {
            $addrOut = ''
            try { $addrOut = (& $adb -s $usb shell ("ip -f inet addr show " + $iface) 2>$null | Out-String) } catch {}
            $ip = Parse-WlanIpFromAddrOutput -Output $addrOut
            if ($ip) { break }
        }
        if (-not $ip) {
            Write-AppLog -Level WARN -Component 'device' -Message ("未从 wlan0/wlan1 获取到手机 IP: usb=" + $usb)
            Show-InlineNotice -Kind 'error' -Text (T 'err.no_wifi_ip')
            return
        }
        $target = $ip + ':5555'
        try { & $adb -s $usb tcpip 5555 2>$null | Out-Null } catch {}
        Start-Sleep -Milliseconds 1000
        $devs = @(Connect-WifiDevice $target 3000 250)
        if ($devs -notcontains $target) {
            Write-AppLog -Level WARN -Component 'device' -Message ("USB 开启无线后连接失败: target=" + $target)
            Show-InlineNotice -Kind 'error' -Text (T 'err.tcpip_conn_fail' @($target))
            return
        }
        $script:tcpip = $target
        $script:activeWifiSerial = $target
        $script:lastWifiError = ''
        try {
            Set-TcpipInConfig -ConfigFile $configFile -Tcpip $target
            Write-AppLog -Component 'config' -Message ("无线地址已自动写回 config.json: tcpip=" + $target)
        } catch {
            Write-AppLog -Level WARN -Component 'config' -Message ("写回 tcpip 失败: " + $_.Exception.Message)
        }
        $script:wifiManualDisconnect = $false
        Set-FullScreenAvailability -Usb $script:hasUsb -Wifi $true
        Show-InlineNotice -Kind 'info' -Text (T 'info.wifi_enabled' @($target))
        $script:lastProbeAt = [datetime]::MinValue
        Start-DeviceProbe
    } finally {
        $script:enablingWifi = $false
    }
}

function Focus-SessionWindow($sess) {
    if (-not $sess) { return }
    try {
        $p = Get-Process -Id $sess.ProcessId -ErrorAction Stop
        if ($p.ProcessName -ne 'scrcpy') { return }
        if ($sess.StartTicks -gt 0) {
            $ticksNow = $p.StartTime.ToUniversalTime().Ticks
            if ([Math]::Abs($ticksNow - [int64]$sess.StartTicks) -gt 20000000) { return }
        }
        $p.Refresh()
        if ($p.MainWindowHandle -ne [IntPtr]::Zero) {
            [NativeCue]::ShowAndActivate($p.MainWindowHandle)
        }
    } catch {}
}

function Open-Selected {
    $idx = $listBox.SelectedIndex
    if ($idx -lt 0 -or $idx -ge $script:filtered.Count) { return }
    $liveSerial = Resolve-LiveDeviceSerial
    if (-not $liveSerial) {
        Show-InlineNotice -Kind 'error' -Text (T 'err.no_phone_launch')
        return
    }
    $script:serial = $liveSerial
    $app = $script:filtered[$idx]
    Write-AppLog -Component 'ui' -Message ("打开投屏: {0} | {1} | serial={2}" -f $app.Package, $app.Label, $liveSerial)
    $ok = Start-SingleApp $liveSerial $app.Package $app.Label
    if ($ok) {
        $script:footNote = T 'foot.opened' @([string]$app.Label)
        $script:footError = $false
        $script:sessionSelectedPid = [int]$script:overlayPid
        Update-SessionUi
        Update-StatusText $searchBox.Text
    } else {
        Show-InlineNotice -Kind 'error' -Text (T 'err.start_fail')
    }
}

function Show-ChooserWindow {
    try {
        $script:startHidden = $false
        Sync-WindowOptionsFromConfig
        if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) {
            $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
        }
        $needTaskbar = (-not $form.ShowInTaskbar)
        if ($needTaskbar) { $form.ShowInTaskbar = $true }
        if (-not $form.Visible) { $form.Show() }
        if ($needTaskbar) { Set-WindowChromeLight }
        $form.Activate()
        try { [NativeCue]::ShowAndActivate($form.Handle) } catch {}
        if ($form.Visible) { Update-SessionUi }
        try { [void]$searchBox.Focus(); $searchBox.SelectAll() } catch {}
    } catch {
        Write-AppLog -Level WARN -Component 'ui' -Message ("显示选择器窗口失败: " + $_.Exception.Message)
    }
}

$script:timer = New-Object System.Windows.Forms.Timer
$script:timer.Interval = 400
$script:timer.Add_Tick({
    if (-not $script:refreshProc) {
        $script:timer.Stop()
        $script:refreshing = $false
        Set-RefreshBusy $false
        $script:footNote = T 'foot.refresh_abort'
        $script:footError = $true
        Update-List $searchBox.Text
        return
    }
    if (-not $script:refreshProc.HasExited) { return }
    $script:timer.Stop()
    $exitCode = $script:refreshProc.ExitCode
    $script:refreshProc = $null
    $script:refreshing = $false
    Set-RefreshBusy $false
    Write-AppLog -Component 'refresh' -Message ("后台刷新结束: exitCode={0}" -f $exitCode)
    $c = Read-Cache
    if ($c -and ($null -eq $script:cacheStamp -or $c.Stamp -gt $script:cacheStamp)) {
        $script:cacheStamp = $c.Stamp
        $script:cacheTime = $c.FetchedAt
        if ($c.Serial) { $script:serial = $c.Serial }
        $script:allApps = @(Sort-AppList -Apps $c.Apps -Pinned $script:pinned)
        $script:footNote = T 'foot.updated'
        $script:footError = $false
        Set-OfflineBanner $false
        if ($script:serial) { Set-DeviceStatus $script:serial $true } else { Set-DeviceStatus '' $false }
        Update-List $searchBox.Text
    } elseif ($exitCode -eq 0) {
        $script:footError = $false
        Set-OfflineBanner $false
        if ($script:serial) { Set-DeviceStatus $script:serial $true }
        if ($script:allApps.Count -gt 0) {
            $script:footNote = T 'foot.uptodate'
        } else {
            $script:footNote = T 'foot.updated'
        }
        Update-List $searchBox.Text
    } elseif ($exitCode -eq 3) {
        $script:footNote = T 'foot.no_app_list'
        $script:footError = $true
        Set-OfflineBanner $false
        Update-List $searchBox.Text
    } elseif ($script:allApps.Count -gt 0) {
        $script:footNote = ''
        $script:footError = $false
        Set-OfflineBanner $true (T 'banner.offline_cache')
        Set-DeviceStatus '' $false
        Update-List $searchBox.Text
    } else {
        $script:footNote = T 'foot.offline'
        $script:footError = $true
        Set-OfflineBanner $false
        Set-DeviceStatus '' $false
        Update-List $searchBox.Text
    }
    $wasManualRefresh = [bool]$script:refreshUserInitiated
    $script:refreshUserInitiated = $false
    if ($wasManualRefresh) { $script:wifiManualDisconnect = $false }
    if ($script:wifiManualDisconnect) {
        Start-DeviceProbe -DevicesOnly
    } else {
        Start-DeviceProbe
    }
})

$script:spinTimer = New-Object System.Windows.Forms.Timer
$script:spinTimer.Interval = 80
$script:spinTimer.Add_Tick({
    $btnRefresh.Tag.SpinAngle = ($btnRefresh.Tag.SpinAngle + 30) % 360
    $btnRefresh.Invalidate()
})

$script:sessionTimer = New-Object System.Windows.Forms.Timer
$script:sessionTimer.Interval = 1500
$script:trayTickCount = 0
$script:sessionTimer.Add_Tick({
    if (-not $form.Visible) {
        if (-not (Test-Path -LiteralPath $sessionFile)) {
            Update-ChooserTrayText 0
            return
        }
        $script:trayTickCount = ($script:trayTickCount + 1) % 3
        if ($script:trayTickCount -eq 0) {
            Update-ChooserTrayText (@(Get-ActiveSessions -NoCleanup).Count)
        }
        return
    }
    Update-SessionUi
})

$script:devicePollTimer = New-Object System.Windows.Forms.Timer
$script:devicePollTimer.Interval = 2000
$script:devicePollTimer.Add_Tick({
    if ($script:enablingWifi) { return }
    if (-not $form.Visible) { return }
    if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) { return }
    if (-not $script:hasNet -and -not $script:wifiManualDisconnect -and -not $script:probeStage) {
        $now = [datetime]::UtcNow
        $retryDue = (($now - $script:lastWifiAutoRetryAt).TotalSeconds -ge 5)
        $canProbe = (($now - $script:lastProbeAt).TotalMilliseconds -ge 1500)
        if ($retryDue -and $canProbe) {
            Start-DeviceProbe
            return
        }
    }
    Start-DeviceProbe -DevicesOnly
})

$script:activationTimer = New-Object System.Windows.Forms.Timer
$script:activationTimer.Interval = 50
$script:activationTimer.Add_Tick({
    if (-not $script:chooserEvent) { return }
    try {
        if ($script:chooserEvent.WaitOne(0)) { Show-ChooserWindow }
    } catch {}
})

$script:wakeHost = $null
$script:useEventWake = $false
try {
    $script:wakeHost = New-Object ChooserWakeHost
    $script:wakeHost.add_WakeRequested({ Show-ChooserWindow })
    $script:wakeHost.add_HotKeyPressed({
        $isFront = $false
        try { $isFront = ($form.Visible -and $form.Handle -ne [IntPtr]::Zero -and ([NativeCue]::GetForegroundWindow() -eq $form.Handle)) } catch {}
        if ($isFront) {
            try { $form.Hide() } catch {}
        } else {
            Show-ChooserWindow
        }
    })
    if ($script:chooserEvent) {
        $script:wakeHost.RegisterWakeEvent($script:chooserEvent)
        $script:useEventWake = $true
    }
    # 全局热键 Ctrl+Alt+L（MOD_ALT=1 | MOD_CONTROL=2 | MOD_NOREPEAT=0x4000, VK_L=0x4C）
    $hkOk = $script:wakeHost.RegisterToggleHotKey(0x4003, 0x4C)
    if ($hkOk) {
        Write-AppLog -Component 'ui' -Message '全局热键已注册: Ctrl+Alt+L'
    } else {
        Write-AppLog -Level WARN -Component 'ui' -Message '全局热键 Ctrl+Alt+L 注册失败（可能被其他程序占用）'
    }
} catch {
    Write-AppLog -Level WARN -Component 'ui' -Message ("事件唤醒/热键宿主初始化失败，回退定时轮询: " + $_.Exception.Message)
}

$script:probeProc = $null
$script:probeOutTask = $null
$script:probeTargetTcpip = ''
$script:probeStage = ''
$script:probeStartedAt = [datetime]::MinValue
$script:lastProbeAt = [datetime]::MinValue
$script:probeMdnsCandidate = ''
$script:probeMdnsQueue = @()
$script:probeNotifyOnFinish = $false
$script:probeDevicesOnly = $false
$script:lastDeviceStateSig = ''
$script:loggedProbeTimeoutKeys = @{}
$script:wifiManualDisconnect = $false
$script:lastWifiAutoRetryAt = [datetime]::MinValue
$script:probeTimer = New-Object System.Windows.Forms.Timer
$script:probeTimer.Interval = 120
$script:probeTimer.Add_Tick({
    $proc = $script:probeProc
    if ($proc) {
        if (-not $proc.HasExited) {
            if (([datetime]::UtcNow - $script:probeStartedAt).TotalSeconds -gt 6) {
                $timedStage = $script:probeStage
                $timeoutKey = ('{0}|{1}|{2}' -f $timedStage, $tcpip, $script:probeMdnsCandidate)
                if (-not $script:loggedProbeTimeoutKeys.ContainsKey($timeoutKey) -or $script:probeNotifyOnFinish) {
                    $script:loggedProbeTimeoutKeys[$timeoutKey] = $true
                    Write-AppLog -Level WARN -Component 'device' -Message ("设备可用性探测超时: stage=" + $timedStage)
                }
                if ($timedStage -eq 'connect' -and -not $script:wifiManualDisconnect) {
                    try { $proc.Kill() } catch {}
                    try { $proc.Dispose() } catch {}
                    $script:probeProc = $null
                    $script:probeOutTask = $null
                    try {
                        Start-ProbeAdb 'mdns' 'mdns services'
                        return
                    } catch {}
                }
                if ($timedStage -eq 'connect-mdns' -and -not $script:wifiManualDisconnect -and $script:probeMdnsQueue -and @($script:probeMdnsQueue).Count -gt 0) {
                    try { $proc.Kill() } catch {}
                    try { $proc.Dispose() } catch {}
                    $script:probeProc = $null
                    $script:probeOutTask = $null
                    $q = @($script:probeMdnsQueue)
                    $nextCand = [string]$q[0]
                    $script:probeMdnsCandidate = $nextCand
                    $script:probeMdnsQueue = if ($q.Count -gt 1) { @($q[1..($q.Count - 1)]) } else { @() }
                    try {
                        Start-ProbeAdb 'connect-mdns' ('connect ' + $nextCand)
                        return
                    } catch {}
                }
                $notifyFail = [bool]$script:probeNotifyOnFinish
                $prevStateSig = $script:lastDeviceStateSig
                Stop-DeviceProbe
                $script:activeWifiSerial = ''
                $newSig = Get-DeviceAvailabilitySig -Usb $script:hasUsb -Wifi $false
                if ($script:hasNet -or $newSig -ne $prevStateSig) {
                    Set-FullScreenAvailability -Usb $script:hasUsb -Wifi $false
                }
                if ($notifyFail) {
                    Show-InlineNotice -Kind 'error' -Text (T 'err.wifi_timeout')
                }
            }
            return
        }
    }
    $out = ''
    if ($proc) {
        if ($script:probeOutTask) {
            try {
                if ($script:probeOutTask.Wait(250)) { $out = [string]$script:probeOutTask.Result }
            } catch {}
            $script:probeOutTask = $null
        }
        try { $proc.Dispose() } catch {}
        $script:probeProc = $null
    }
    $stage = $script:probeStage
    if ($stage -eq 'connect') {
        $trimOut = ($out -replace "`r?`n", ' ').Trim()
        if ($trimOut -match 'cannot connect|unable to connect|failed to connect') {
            if ($trimOut -ne $script:lastWifiError) {
                Write-AppLog -Level DEBUG -Component 'device' -Message ("探测无线直连失败(" + $tcpip + "): " + $trimOut)
            }
            $script:lastWifiError = $trimOut
        }
        try {
            Start-ProbeAdb 'devices2' 'devices'
        } catch {
            $notifyFail = [bool]$script:probeNotifyOnFinish
            $prevStateSig = $script:lastDeviceStateSig
            Stop-DeviceProbe
            $newSig = Get-DeviceAvailabilitySig -Usb $script:hasUsb -Wifi $false
            if ($script:hasNet -or $newSig -ne $prevStateSig) {
                Set-FullScreenAvailability -Usb $script:hasUsb -Wifi $false
            }
            if ($notifyFail) { Show-InlineNotice -Kind 'error' -Text (T 'err.wifi_no_plain') }
        }
        return
    }
    if ($stage -eq 'mdns') {
        if (-not $script:wifiManualDisconnect) {
            $cands = @(Parse-AdbMdnsServices -Output $out -PreferredTcpip $tcpip | Where-Object { $_.Address -ne $tcpip } | Select-Object -First 3)
            if ($cands.Count -gt 0) {
                $script:probeMdnsCandidate = [string]$cands[0].Address
                $script:probeMdnsQueue = @()
                if ($cands.Count -gt 1) {
                    $script:probeMdnsQueue = @($cands[1..($cands.Count - 1)] | ForEach-Object { [string]$_.Address })
                }
                try {
                    Start-ProbeAdb 'connect-mdns' ('connect ' + $script:probeMdnsCandidate)
                    return
                } catch {}
            }
        }
        $notifyFail = [bool]$script:probeNotifyOnFinish
        $script:activeWifiSerial = ''
        $prevStateSig = $script:lastDeviceStateSig
        Stop-DeviceProbe
        $newSig = Get-DeviceAvailabilitySig -Usb $script:hasUsb -Wifi $false
        if ($script:hasNet -or $newSig -ne $prevStateSig) {
            Set-FullScreenAvailability -Usb $script:hasUsb -Wifi $false
            Write-AppLog -Level DEBUG -Component 'device' -Message ("设备可用性探测: usb={0} wifi=False mdns=0" -f $script:hasUsb)
        }
        if ($notifyFail) {
            if ($script:hasUsb) {
                Show-InlineNotice -Kind 'warning' -Text (T 'err.wifi_no_with_usb')
            } else {
                Show-InlineNotice -Kind 'error' -Text (T 'err.wifi_no_plain')
            }
        }
        return
    }
    if ($stage -eq 'connect-mdns') {
        try {
            Start-ProbeAdb 'devices3' 'devices'
        } catch {
            $notifyFail = [bool]$script:probeNotifyOnFinish
            $prevStateSig = $script:lastDeviceStateSig
            Stop-DeviceProbe
            $newSig = Get-DeviceAvailabilitySig -Usb $script:hasUsb -Wifi $false
            if ($script:hasNet -or $newSig -ne $prevStateSig) {
                Set-FullScreenAvailability -Usb $script:hasUsb -Wifi $false
            }
            if ($notifyFail) { Show-InlineNotice -Kind 'error' -Text (T 'err.wifi_no_plain') }
        }
        return
    }
    $serials = @(Get-SerialsFromAdbOutput $out)
    $usbList = @($serials | Where-Object { -not (Test-IsWirelessSerial -Serial $_) })
    $hasUsb = ($usbList.Count -gt 0)
    $newUsbSerial = if ($hasUsb) { [string]$usbList[0] } else { '' }
    $wifiOnline = Select-OnlineWirelessSerial -Serials $serials -ConfiguredTcpip $tcpip
    $hasNet = [bool](-not [string]::IsNullOrEmpty($wifiOnline))
    if ($stage -in @('devices', 'devices2', 'devices3') -and -not $hasNet) {
        if ($hasUsb -ne $script:hasUsb -or $newUsbSerial -ne $script:usbSerial) {
            $script:hasUsb = $hasUsb
            $script:usbSerial = $newUsbSerial
            $script:lastDeviceStateSig = Get-DeviceAvailabilitySig -Usb $script:hasUsb -Wifi $script:hasNet
            Update-DeviceUi
        }
    }
    if ($stage -eq 'devices' -and -not $hasNet -and -not $script:probeDevicesOnly -and -not $script:wifiManualDisconnect) {
        try {
            if ($tcpip) {
                $script:probeTargetTcpip = $tcpip
                Start-ProbeAdb 'connect' ('connect ' + $tcpip)
            } else {
                Start-ProbeAdb 'mdns' 'mdns services'
            }
        } catch {
            $notifyFail = [bool]$script:probeNotifyOnFinish
            Stop-DeviceProbe
            Set-FullScreenAvailability -Usb $hasUsb -Wifi $false
            if ($notifyFail) { Show-InlineNotice -Kind 'error' -Text (T 'err.wifi_no_plain') }
        }
        return
    }
    if ($stage -eq 'devices2' -and -not $hasNet -and -not $script:wifiManualDisconnect) {
        try {
            Start-ProbeAdb 'mdns' 'mdns services'
        } catch {
            $notifyFail = [bool]$script:probeNotifyOnFinish
            Stop-DeviceProbe
            Set-FullScreenAvailability -Usb $hasUsb -Wifi $false
            if ($notifyFail) { Show-InlineNotice -Kind 'error' -Text (T 'err.wifi_no_plain') }
        }
        return
    }
    if ($stage -eq 'devices3' -and -not $hasNet -and -not $script:wifiManualDisconnect -and $script:probeMdnsQueue.Count -gt 0) {
        $nextCand = [string]$script:probeMdnsQueue[0]
        if ($script:probeMdnsQueue.Count -gt 1) {
            $script:probeMdnsQueue = @($script:probeMdnsQueue[1..($script:probeMdnsQueue.Count - 1)])
        } else {
            $script:probeMdnsQueue = @()
        }
        $script:probeMdnsCandidate = $nextCand
        try {
            Start-ProbeAdb 'connect-mdns' ('connect ' + $nextCand)
            return
        } catch {}
    }
    $script:usbSerial = $newUsbSerial
    $notifyDone = [bool]$script:probeNotifyOnFinish
    if ($hasNet) {
        $script:activeWifiSerial = $wifiOnline
        $script:lastWifiError = ''
        $script:loggedProbeTimeoutKeys = @{}
        if ($stage -eq 'devices3' -and $wifiOnline -eq $script:probeMdnsCandidate) {
            Write-AppLog -Component 'device' -Message ("后台探测通过 mDNS 自动发现并连接无线设备: " + $wifiOnline)
        }
    } else {
        $script:activeWifiSerial = ''
    }
    $probeLogSig = Get-DeviceAvailabilitySig -Usb $hasUsb -Wifi $hasNet
    $stateChanged = ($hasUsb -ne $script:hasUsb) -or ($hasNet -ne $script:hasNet) -or ($probeLogSig -ne $script:lastDeviceStateSig)
    Stop-DeviceProbe
    if ($stateChanged) {
        Set-FullScreenAvailability -Usb $hasUsb -Wifi $hasNet
        Write-AppLog -Level DEBUG -Component 'device' -Message ("设备可用性探测: usb={0} wifi={1} activeWifi={2} serials={3}" -f $hasUsb, $hasNet, $script:activeWifiSerial, ($serials -join ','))
    }
    if ($notifyDone) {
        if ($hasNet) {
            Show-InlineNotice -Kind 'info' -Text (T 'info.wifi_connected' @($script:activeWifiSerial))
        } elseif ($hasUsb) {
            Show-InlineNotice -Kind 'warning' -Text (T 'err.wifi_no_with_usb')
        } else {
            Show-InlineNotice -Kind 'error' -Text (T 'err.wifi_no_plain')
        }
    }
})

$searchBox.Add_TextChanged({
    $btnClearSearch.Visible = ($searchBox.Text.Length -gt 0)
    Update-List $searchBox.Text
})
$listBox.Add_ItemActivated({
    param($s, $e)
    Open-Selected
})
$listBox.Add_MouseDown({
    param($s, $e)
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Right) { return }
    if ($e.Y -lt 0 -or $script:filtered.Count -eq 0) { return }
    $idx = $listBox.IndexAt($e.Y)
    if ($idx -lt 0 -or $idx -ge $script:filtered.Count) { return }
    $listBox.SelectedIndex = $idx
    $a = $script:filtered[$idx]
    $pkg = [string]$a.Package
    $label = [string]$a.Label
    $isPinned = ($script:pinned -contains $pkg)
    if ($script:rowMenu) {
        try { $script:rowMenu.Dispose() } catch {}
    }
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $menu.Font = $fontUi
    $pinText = T 'menu.pin' @($label)
    if ($isPinned) { $pinText = T 'menu.unpin' @($label) }
    $miPin = $menu.Items.Add($pinText)
    $miPin.Tag = @{ Package = $pkg; Pin = (-not $isPinned) }
    $miPin.Add_Click({
        param($s, $clickArgs)
        Set-AppPinned -Package ([string]$s.Tag.Package) -Pin ([bool]$s.Tag.Pin)
    })
    $miCopy = $menu.Items.Add((T 'menu.copy_pkg'))
    $miCopy.Tag = $pkg
    $miCopy.Add_Click({
        param($s, $clickArgs)
        try {
            [System.Windows.Forms.Clipboard]::SetText([string]$s.Tag)
            Write-AppLog -Component 'ui' -Message ("已复制包名: " + $s.Tag)
        } catch {
            Write-AppLog -Level WARN -Component 'ui' -Message ("复制包名失败: " + $_.Exception.Message)
        }
    })
    $script:rowMenu = $menu
    $menu.Show([System.Windows.Forms.Cursor]::Position)
})
$listBox.Add_EmptyActionClicked({
    param($s, $e)
    $searchBox.Text = ''
    $searchBox.Focus()
})
$btnRefresh.Add_MouseDown({
    param($s, $e)
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
    if ($s.Tag.Disabled -or $s.Tag.Busy) { return }
    Start-BackgroundRefresh -UserInitiated
})
$sessionList.Add_SelectedIndexChanged({
    if ($script:suppressSessionSelect) { return }
    $sess = Get-SelectedSession
    if ($sess) { $script:sessionSelectedPid = [int]$sess.ProcessId } else { $script:sessionSelectedPid = 0 }
    Update-SessionButtons
})
$sessionList.Add_DoubleClick({
    $sess = Get-SelectedSession
    if ($sess) { Focus-SessionWindow $sess }
})
$devWifiRow.Add_MouseDown({
    param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        if (-not $script:hasNet) {
            if ($script:hasUsb -and $script:usbSerial) {
                Enable-WirelessFromUsb
            } else {
                Sync-WindowOptionsFromConfig
                $script:wifiManualDisconnect = $false
                $script:loggedProbeTimeoutKeys = @{}
                $script:probeNotifyOnFinish = $true
                Show-InlineNotice -Kind 'info' -Text (T 'info.wifi_retrying')
                if ($script:probeStage -in @('devices', 'connect') -and -not $script:probeDevicesOnly -and $script:probeTargetTcpip -eq $tcpip) { return }
                Stop-DeviceProbe
                $script:probeNotifyOnFinish = $true
                $script:lastProbeAt = [datetime]::MinValue
                Start-DeviceProbe
            }
        }
        return
    }
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Right) { return }
    if ($script:wifiMenu) { try { $script:wifiMenu.Dispose() } catch {} }
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $menu.Font = $fontUi
    $miUsbToWifi = $menu.Items.Add((T 'menu.usb_to_wifi'))
    $miUsbToWifi.Enabled = [bool]($script:hasUsb -and $script:usbSerial)
    $miUsbToWifi.Add_Click({ Enable-WirelessFromUsb })
    $miRetryWifi = $menu.Items.Add((T 'menu.retry_wifi'))
    $miRetryWifi.Add_Click({
        Sync-WindowOptionsFromConfig
        $script:wifiManualDisconnect = $false
        $script:loggedProbeTimeoutKeys = @{}
        $script:probeNotifyOnFinish = $true
        Show-InlineNotice -Kind 'info' -Text (T 'info.wifi_retrying')
        if ($script:probeStage -in @('devices', 'connect') -and -not $script:probeDevicesOnly -and $script:probeTargetTcpip -eq $tcpip) { return }
        Stop-DeviceProbe
        $script:probeNotifyOnFinish = $true
        $script:lastProbeAt = [datetime]::MinValue
        Start-DeviceProbe
    })
    $discTarget = if ($script:activeWifiSerial) { $script:activeWifiSerial } else { $tcpip }
    $miDiscWifi = $menu.Items.Add((T 'menu.disc_wifi' @($discTarget)))
    $miDiscWifi.Enabled = [bool]$script:hasNet
    $miDiscWifi.Add_Click({
        $script:wifiManualDisconnect = $true
        Stop-DeviceProbe
        $targetToDisc = if ($script:activeWifiSerial) { $script:activeWifiSerial } else { $tcpip }
        try { & $adb disconnect $targetToDisc 2>$null | Out-Null } catch {}
        Write-AppLog -Component 'device' -Message ("已断开无线设备: " + $targetToDisc)
        $script:activeWifiSerial = ''
        $script:lastWifiError = ''
        Set-FullScreenAvailability -Usb $script:hasUsb -Wifi $false
    })
    $script:wifiMenu = $menu
    $menu.Show([System.Windows.Forms.Cursor]::Position)
})
$btnReconnect.Add_MouseDown({
    param($s, $e)
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
    if ($s.Tag.Disabled) { return }
    Invoke-Reconnect
})
$btnDisconnect.Add_MouseDown({
    param($s, $e)
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
    if ($s.Tag.Disabled) { return }
    Invoke-Disconnect
})
$btnFullUsb.Add_MouseDown({
    param($s, $e)
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
    if ($s.Tag.Disabled) { return }
    Start-FullScreen 'usb'
})
$btnFullWifi.Add_MouseDown({
    param($s, $e)
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
    if ($s.Tag.Disabled) { return }
    Start-FullScreen 'wifi'
})
$searchBox.Add_KeyDown({
    if ($_.KeyCode -eq 'Down') {
        $_.SuppressKeyPress = $true
        $listBox.Focus()
    } elseif ($_.KeyCode -eq 'Enter') {
        $_.SuppressKeyPress = $true
        Open-Selected
    }
})
$form.Add_KeyDown({
    if ($_.KeyCode -eq 'Escape') {
        $_.SuppressKeyPress = $true
        if ($searchBox.Text.Length -gt 0) {
            $searchBox.Text = ''
            $searchBox.Focus()
        } else {
            $form.Close()
        }
    }
})
$form.Add_HandleCreated({ Set-WindowChromeLight })
$form.Add_Resize({ Update-Layout })
$form.Add_Activated({
    if ($script:wifiManualDisconnect) {
        Start-DeviceProbe -DevicesOnly
    } else {
        Start-DeviceProbe
    }
    if ($form.Visible) { Update-SessionUi }
})

$form.Add_Shown({
    Set-WindowChromeLight
    if ($script:startHidden) {
        Write-AppLog -Component 'ui' -Message '选择器已静默启动到托盘'
    } else {
        Write-AppLog -Component 'ui' -Message ("选择器窗口已打开: pinned={0} top={1} compact={2}" -f $script:pinned.Count, $script:alwaysOnTop, $script:compactMode)
    }
    [void][NativeCue]::SendMessage($searchBox.Handle, 0x1501, [IntPtr]1, (T 'search.placeholder'))
    Update-Layout
    Set-DeviceStatus '' $false
    Update-OptionUi
    [void](Apply-Cache)
    Update-List ''
    $searchBox.Focus()
    if (Test-CacheFresh) {
        $script:footNote = ''
        $script:footError = $false
        Update-StatusText $searchBox.Text
    } elseif ($script:allApps.Count -eq 0) {
        if (-not $script:startHidden) { Start-BackgroundRefresh }
    } elseif (-not $script:startHidden) {
        # 已有可用缓存仅超过刷新周期时，延迟 6 秒再后台刷新，避免刚打开选择器秒点投屏立刻杀掉刷新进程
        $script:deferredRefreshTimer = New-Object System.Windows.Forms.Timer
        $script:deferredRefreshTimer.Interval = 6000
        $script:deferredRefreshTimer.Add_Tick({
            Cancel-DeferredRefresh
            if (-not $script:refreshing -and -not (Test-CacheFresh) -and (-not $script:wifiManualDisconnect -or $script:hasUsb)) {
                Start-BackgroundRefresh
            }
        })
        $script:deferredRefreshTimer.Start()
    }
    $script:wifiManualDisconnect = $false
    Start-DeviceProbe
    $script:sessionTimer.Start()
    $script:devicePollTimer.Start()
    if (-not $script:useEventWake) { $script:activationTimer.Start() }
    if ($script:startHidden) {
        $form.Opacity = 1
        $form.Hide()
    } else {
        $script:fadeTimer = New-Object System.Windows.Forms.Timer
        $script:fadeTimer.Interval = 15
        $script:fadeTimer.Add_Tick({
            $next = $form.Opacity + 0.14
            if ($next -ge 1) {
                $form.Opacity = 1
                $script:fadeTimer.Stop()
            } else {
                $form.Opacity = $next
            }
        })
        $script:fadeTimer.Start()
    }
})

function Apply-UiLanguage {
    if (-not $sideTitleDevices) { return }
    $sideTitleDevices.Text = T 'sec.devices'
    if ($devWifiRow -and $devWifiRow.Tag) { $devWifiRow.Tag.Name = T 'dev.wifi' }
    $sideTitleSession.Text = T 'sec.sessions' @(@($script:sessions).Count)
    $sessionEmpty.Text = T 'sess.empty'
    if ($btnReconnect -and $btnReconnect.Tag) {
        $btnReconnect.Tag.Text = T 'btn.reconnect'
        $btnReconnect.Invalidate()
    }
    if ($btnDisconnect -and $btnDisconnect.Tag) {
        $btnDisconnect.Tag.Text = T 'btn.close'
        $btnDisconnect.Invalidate()
    }
    $sideTitleFull.Text = T 'sec.fullscreen'
    if ($btnFullUsb -and $btnFullUsb.Tag) {
        $btnFullUsb.Tag.Text = T 'btn.full_usb'
        $btnFullUsb.Invalidate()
    }
    if ($btnFullWifi -and $btnFullWifi.Tag) {
        $btnFullWifi.Tag.Text = T 'btn.full_wifi'
        $btnFullWifi.Invalidate()
    }
    if ($searchBox -and $searchBox.IsHandleCreated) {
        try { [void][NativeCue]::SendMessage($searchBox.Handle, 0x1501, [IntPtr]1, (T 'search.placeholder')) } catch {}
    }
    if ($tip) {
        $tip.SetToolTip($btnClearSearch, (T 'search.clear_tip'))
        $refreshTip = if ($script:refreshing) { T 'tip.refresh_busy' } else { T 'tip.refresh_idle' }
        $tip.SetToolTip($btnRefresh, $refreshTip)
    }
    if ($listBox) {
        $listBox.OpenCaption = T 'btn.open_row'
        $listBox.ReconnectCaption = T 'btn.reconnect_row'
        $listBox.CountSuffix = T 'count.suffix'
        $listBox.RunningBadgeText = T 'badge.running'
        $listBox.PinnedHeaderText = T 'sec.pinned'
        $listBox.RecentHeaderText = T 'sec.recent'
    }
    if ($miChooserShow) { $miChooserShow.Text = T 'tray.show' }
    if ($miOpenConfig) { $miOpenConfig.Text = T 'tray.open_config' }
    if ($miOpenShots) { $miOpenShots.Text = T 'tray.open_shots' }
    if ($miOpenLog) { $miOpenLog.Text = T 'tray.open_log' }
    if ($miLang) { $miLang.Text = T 'tray.language' }
    if ($miLangAuto) {
        $miLangAuto.Text = T 'tray.lang_auto'
        $miLangAuto.Checked = ($script:uiLangSetting -eq 'auto')
    }
    if ($miLangZh) {
        $miLangZh.Text = T 'tray.lang_zh'
        $miLangZh.Checked = ($script:uiLangSetting -eq 'zh')
    }
    if ($miLangEn) {
        $miLangEn.Text = T 'tray.lang_en'
        $miLangEn.Checked = ($script:uiLangSetting -eq 'en')
    }
    if ($miChooserExit) { $miChooserExit.Text = T 'tray.exit' }
    $script:footNote = ''
    $script:footError = $false
    $script:sessionListSig = ''
    Clear-InlineNotice
    Update-DeviceUi
    Update-SessionUi
    Update-List $searchBox.Text
}

function Set-UiLanguage([string]$Language) {
    $lg = if ($Language) { $Language.Trim().ToLower() } else { 'auto' }
    if ($lg -notin @('auto', 'zh', 'en')) { return }
    if ($lg -eq $script:uiLangSetting) { return }
    $saveErr = ''
    try {
        Set-LanguageInConfig -ConfigFile $configFile -Language $lg
        Write-AppLog -Component 'config' -Message ("界面语言已写回 config.json: language=" + $lg)
    } catch {
        $saveErr = $_.Exception.Message
        Write-AppLog -Level ERROR -Component 'config' -Message ("保存语言设置失败: " + $saveErr)
    }
    $script:uiLangSetting = $lg
    $script:uiLang = Resolve-UiLanguage -ConfiguredLanguage $lg
    Apply-UiLanguage
    if ($saveErr) {
        Show-InlineNotice -Kind 'error' -Text (T 'err.save_lang' @($saveErr))
    }
}

$script:exiting = $false
$script:chooserTray = New-Object System.Windows.Forms.NotifyIcon
$script:chooserIcon = $null
try {
    $trayIconPath = Join-Path $iconDir 'launcher.ico'
    if (Test-Path -LiteralPath $trayIconPath) { $script:chooserIcon = New-Object System.Drawing.Icon($trayIconPath) }
} catch {}
if ($script:chooserIcon) { $script:chooserTray.Icon = $script:chooserIcon } else { $script:chooserTray.Icon = [System.Drawing.SystemIcons]::Application }
$script:chooserTray.Text = T 'tray.idle'
$script:chooserMenu = New-Object System.Windows.Forms.ContextMenuStrip
$miChooserShow = $script:chooserMenu.Items.Add((T 'tray.show'))
[void]$script:chooserMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$miOpenConfig = $script:chooserMenu.Items.Add((T 'tray.open_config'))
$miOpenShots = $script:chooserMenu.Items.Add((T 'tray.open_shots'))
$miOpenLog = $script:chooserMenu.Items.Add((T 'tray.open_log'))
$miLang = New-Object System.Windows.Forms.ToolStripMenuItem((T 'tray.language'))
$miLangAuto = New-Object System.Windows.Forms.ToolStripMenuItem((T 'tray.lang_auto'))
$miLangAuto.Tag = 'auto'
$miLangAuto.Checked = ($script:uiLangSetting -eq 'auto')
$miLangAuto.Add_Click({ param($sender, $e) Set-UiLanguage ([string]$sender.Tag) })
$miLangZh = New-Object System.Windows.Forms.ToolStripMenuItem((T 'tray.lang_zh'))
$miLangZh.Tag = 'zh'
$miLangZh.Checked = ($script:uiLangSetting -eq 'zh')
$miLangZh.Add_Click({ param($sender, $e) Set-UiLanguage ([string]$sender.Tag) })
$miLangEn = New-Object System.Windows.Forms.ToolStripMenuItem((T 'tray.lang_en'))
$miLangEn.Tag = 'en'
$miLangEn.Checked = ($script:uiLangSetting -eq 'en')
$miLangEn.Add_Click({ param($sender, $e) Set-UiLanguage ([string]$sender.Tag) })
[void]$miLang.DropDownItems.Add($miLangAuto)
[void]$miLang.DropDownItems.Add($miLangZh)
[void]$miLang.DropDownItems.Add($miLangEn)
[void]$script:chooserMenu.Items.Add($miLang)
[void]$script:chooserMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$miChooserExit = $script:chooserMenu.Items.Add((T 'tray.exit'))
$miChooserShow.Add_Click({ Show-ChooserWindow })
$miOpenConfig.Add_Click({
    if (Test-Path -LiteralPath $configFile) {
        try { Start-Process -FilePath $configFile -ErrorAction Stop } catch {
            try { Start-Process -FilePath $script:notepadExePath -ArgumentList ('"' + $configFile + '"') } catch {}
        }
    }
})
$miOpenShots.Add_Click({
    $shotDir = Join-Path $dataDir 'screenshots'
    try {
        if (-not (Test-Path -LiteralPath $shotDir)) { New-Item -ItemType Directory -Path $shotDir -Force | Out-Null }
        Start-Process -FilePath $shotDir
    } catch {}
})
$miOpenLog.Add_Click({
    $lf = Join-Path $dataDir 'logs\launcher.log'
    if (Test-Path -LiteralPath $lf) {
        try { Start-Process -FilePath $lf -ErrorAction Stop } catch {
            try { Start-Process -FilePath $script:notepadExePath -ArgumentList ('"' + $lf + '"') } catch {}
        }
    }
})
$miChooserExit.Add_Click({
    $script:exiting = $true
    try { $form.Close() } catch {}
})
$script:chooserMenu.Add_Opening({
    Sync-WindowOptionsFromConfig
    # 动态清理旧的活跃会话菜单项，按当前会话实时重建
    for ($idx = $script:chooserMenu.Items.Count - 1; $idx -ge 0; $idx--) {
        if ([string]$script:chooserMenu.Items[$idx].Tag -eq 'session-dyn') {
            $oldItem = $script:chooserMenu.Items[$idx]
            $script:chooserMenu.Items.RemoveAt($idx)
            try { $oldItem.Dispose() } catch {}
        }
    }
    $active = @(Get-ActiveSessions)
    Update-ChooserTrayText $active.Count
    if ($active.Count -eq 0) { return }
    $insertAt = 1
    $sepTop = New-Object System.Windows.Forms.ToolStripSeparator
    $sepTop.Tag = 'session-dyn'
    $script:chooserMenu.Items.Insert($insertAt++, $sepTop)
    foreach ($s in $active) {
        $label = '● ' + (Format-SessionDisplay $s)
        $sub = New-Object System.Windows.Forms.ToolStripMenuItem($label)
        $sub.Tag = 'session-dyn'

        $miFocus = New-Object System.Windows.Forms.ToolStripMenuItem((T 'tray.focus'))
        $miFocus.Tag = $s
        $miFocus.Add_Click({ param($sender, $e) Focus-SessionWindow $sender.Tag })
        [void]$sub.DropDownItems.Add($miFocus)

        $miReconn = New-Object System.Windows.Forms.ToolStripMenuItem((T 'tray.reconnect'))
        $miReconn.Tag = $s
        $miReconn.Add_Click({ param($sender, $e) Invoke-Reconnect $sender.Tag })
        [void]$sub.DropDownItems.Add($miReconn)

        $miStop = New-Object System.Windows.Forms.ToolStripMenuItem((T 'tray.close'))
        $miStop.Tag = $s
        $miStop.Add_Click({
            param($sender, $e)
            if (Stop-Session $sender.Tag) { Update-SessionUi }
        })
        [void]$sub.DropDownItems.Add($miStop)

        $script:chooserMenu.Items.Insert($insertAt++, $sub)
    }
    $miStopAll = New-Object System.Windows.Forms.ToolStripMenuItem((T 'tray.close_all' @($active.Count)))
    $miStopAll.Tag = 'session-dyn'
    $miStopAll.Add_Click({
        $all = @(Get-ActiveSessions)
        foreach ($item in $all) { [void](Stop-Session $item) }
        $script:sessionSelectedPid = 0
        Update-SessionUi
    })
    $script:chooserMenu.Items.Insert($insertAt++, $miStopAll)
})
$script:chooserTray.ContextMenuStrip = $script:chooserMenu
$script:chooserTray.Add_MouseClick({
    param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Show-ChooserWindow }
})
$script:chooserTray.Add_DoubleClick({ Show-ChooserWindow })
$script:chooserTray.Visible = $true

$form.Add_FormClosing({
    param($s, $e)
    # 仅拦截用户关闭（X / Esc / Alt+F4）；系统关机/注销、任务管理器结束等允许直接退出
    if (-not $script:exiting -and $e.CloseReason -eq [System.Windows.Forms.CloseReason]::UserClosing) {
        $e.Cancel = $true
        try { $form.Hide() } catch {}
        Write-AppLog -Component 'ui' -Message '选择器窗口关闭到系统托盘'
    }
})

$form.Add_FormClosed({
    if ($script:timer) { $script:timer.Stop(); $script:timer.Dispose() }
    if ($script:fadeTimer) { $script:fadeTimer.Stop(); $script:fadeTimer.Dispose() }
    Cancel-DeferredRefresh
    if ($script:spinTimer) { $script:spinTimer.Stop(); $script:spinTimer.Dispose() }
    if ($script:sessionTimer) { $script:sessionTimer.Stop(); $script:sessionTimer.Dispose() }
    if ($script:devicePollTimer) { $script:devicePollTimer.Stop(); $script:devicePollTimer.Dispose() }
    if ($script:activationTimer) { $script:activationTimer.Stop(); $script:activationTimer.Dispose() }
    if ($script:wakeHost) { try { $script:wakeHost.Dispose() } catch {}; $script:wakeHost = $null }
    if ($script:refreshProc -or $script:refreshing) { try { Stop-BackgroundRefresh } catch {} }
    Stop-DeviceProbe
    if ($script:probeTimer) { $script:probeTimer.Stop(); $script:probeTimer.Dispose() }
    if ($script:rowMenu) { try { $script:rowMenu.Dispose() } catch {}; $script:rowMenu = $null }
    if ($script:wifiMenu) { try { $script:wifiMenu.Dispose() } catch {}; $script:wifiMenu = $null }
    if ($script:chooserTray) {
        try { $script:chooserTray.Visible = $false } catch {}
        try { $script:chooserTray.Dispose() } catch {}
        $script:chooserTray = $null
    }
    if ($script:chooserMenu) { try { $script:chooserMenu.Dispose() } catch {}; $script:chooserMenu = $null }
    if ($script:chooserIcon) { try { $script:chooserIcon.Dispose() } catch {}; $script:chooserIcon = $null }
    if ($script:chooserMutex) {
        try { $script:chooserMutex.ReleaseMutex() } catch {}
        try { $script:chooserMutex.Dispose() } catch {}
        $script:chooserMutex = $null
    }
    if ($script:chooserEvent) { try { $script:chooserEvent.Dispose() } catch {}; $script:chooserEvent = $null }
})

[System.Windows.Forms.Application]::Run($form)
$form.Dispose()
