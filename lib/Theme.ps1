# Light/dark theme (the WoTheme C# type) and themed windows.
# Dot-sourced by Start-App.ps1 (script scope: the functions below see the script's variables). Windows PowerShell 5.1, ASCII only.

# ---------------------------------------------------------------- theme (light / dark, follows the Windows app mode)
# Config `theme`: "system" (default) follows Settings > Personalization > Colors > app mode and switches open windows live when it
# changes; "light" or "dark" fixes it. Settings > Theme in the picker changes it too. All of it lives in the WoTheme type so WinForms
# closures can reach it ([WoTheme]::...) without script functions. Every window goes through New-ThemedForm and every ToolTip through
# New-ThemedToolTip. Message boxes and the folder/color pickers are drawn by Windows itself and are not themed here.
function Initialize-Theme([string]$Mode, [int]$Zoom = 100) {
    if ('WoTheme' -as [type]) { return }
    try {
        Add-Type -AssemblyName System.Windows.Forms; Add-Type -AssemblyName System.Drawing
        Add-CachedType -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using System.Windows.Forms.VisualStyles;
using Microsoft.Win32;

// Light/dark theme for the WinForms UI (C# 5: Windows PowerShell 5.1 compiles Add-Type code with the .NET Framework compiler).
// Light mode leaves every control exactly as WinForms draws it; dark mode recolors controls and remembers what it changed so a
// switch back to light restores the original values. Mode "system" follows Settings > Personalization > Colors > app mode
// (AppsUseLightTheme) and updates open windows when it changes. High contrast always wins: no dark palette is applied then.
public static class WoTheme {
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
    [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] static extern int SetWindowTheme(IntPtr hwnd, string subAppName, string subIdList);
    [DllImport("uxtheme.dll", EntryPoint = "#133")] static extern bool AllowDarkModeForWindow(IntPtr hwnd, bool allow);
    [DllImport("uxtheme.dll", EntryPoint = "#135")] static extern int SetPreferredAppMode(int mode);
    [DllImport("uxtheme.dll", EntryPoint = "#136")] static extern void FlushMenuThemes();
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);

    class Orig {
        public Color Back, Fore, Border, Over, Down, Link, ActiveLink, Visited, DisabledLink;
        public FlatStyle Flat;
        public BorderStyle Box;
        public bool VisualBack, HeaderHooked, NativeHooked, Grid, PaintHooked, BackSet, ForeSet, ComboHooked;
        public DrawMode Draw;
        public WoGridLines GridPainter;
        public WoCombo ComboPainter;
        public string Role = "";
    }

    static readonly ConditionalWeakTable<Control, Orig> seen = new ConditionalWeakTable<Control, Orig>();
    static readonly List<Form> forms = new List<Form>();
    static readonly List<WeakReference> tips = new List<WeakReference>();
    static string mode = "system";
    static bool dark, hooked, rendererSet, appModeSet;
    static int build = -1;

    public static event EventHandler Changed;
    public static string Mode { get { return mode; } }
    public static bool Dark { get { return dark; } }

    // Palette. Light values are exactly what the app drew before theming existed.
    public static Color Back { get { return dark ? Color.FromArgb(32, 32, 32) : SystemColors.Control; } }
    public static Color Fore { get { return dark ? Color.FromArgb(240, 240, 240) : SystemColors.ControlText; } }
    public static Color Field { get { return dark ? Color.FromArgb(43, 43, 43) : SystemColors.Window; } }
    public static Color FieldFore { get { return dark ? Color.FromArgb(240, 240, 240) : SystemColors.WindowText; } }
    public static Color Hint { get { return dark ? Color.FromArgb(160, 160, 160) : SystemColors.GrayText; } }
    public static Color Error { get { return dark ? Color.FromArgb(255, 128, 128) : Color.Firebrick; } }
    public static Color Link { get { return dark ? Color.FromArgb(102, 178, 255) : Color.FromArgb(0, 102, 204); } }
    public static Color Warn { get { return dark ? Color.FromArgb(255, 170, 80) : Color.FromArgb(196, 98, 0); } }
    public static Color OpenRow { get { return dark ? Color.FromArgb(28, 66, 40) : Color.FromArgb(222, 245, 226); } }
    public static Color Border { get { return dark ? Color.FromArgb(85, 85, 85) : SystemColors.ControlDark; } }
    public static Color Disabled { get { return dark ? Color.FromArgb(128, 128, 128) : SystemColors.GrayText; } }
    internal static Color ButtonBack { get { return Color.FromArgb(55, 55, 55); } }
    internal static Color ButtonHover { get { return Color.FromArgb(70, 70, 70); } }
    internal static Color ButtonDown { get { return Color.FromArgb(85, 85, 85); } }
    internal static Color HeaderBack { get { return Color.FromArgb(45, 45, 45); } }
    internal static Color HeaderLine { get { return Color.FromArgb(70, 70, 70); } }
    internal static Color GridLine { get { return Color.FromArgb(58, 58, 58); } }
    internal static Color SelectBack { get { return Color.FromArgb(38, 79, 120); } }
    internal static Color MenuBack { get { return Color.FromArgb(43, 43, 43); } }
    internal static Color MenuHover { get { return Color.FromArgb(65, 65, 65); } }
    internal static Color CheckBack { get { return Color.FromArgb(60, 90, 130); } }

    static int Build {
        get {
            if (build < 0) {
                build = 0;
                try {
                    object v = Registry.GetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion", "CurrentBuildNumber", "0");
                    int b; if (v != null && int.TryParse(v.ToString(), out b)) build = b;
                } catch { }
            }
            return build;
        }
    }

    // True when Windows apps are set to dark (Settings > Personalization > Colors > Choose your default app mode).
    public static bool SystemIsDark() {
        try {
            object v = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1);
            return v is int && (int)v == 0;
        } catch { return false; }
    }

    static string Normalize(string m) {
        m = (m ?? "").Trim().ToLowerInvariant();
        return (m == "light" || m == "dark") ? m : "system";
    }

    static bool Resolve() {
        if (SystemInformation.HighContrast) return false;
        if (mode == "dark") return true;
        if (mode == "light") return false;
        return SystemIsDark();
    }

    // Call once, before the first window is created.
    public static void Init(string m) {
        mode = Normalize(m);
        dark = Resolve();
        ApplyGlobal();
        if (!hooked) { SystemEvents.UserPreferenceChanged += OnPreferenceChanged; hooked = true; }
        if (!zoomFilterSet) { Application.AddMessageFilter(new ZoomFilter()); zoomFilterSet = true; }
    }

    // ---- Zoom (percent, 70-250): scales the text and layout of every window, including ones opened later.
    // Each window remembers the zoom it currently shows (and its original font size) so changes are always relative to 100%.
    class ZoomState { public int Pct = 100; public float BaseSize; }
    static int zoom = 100;
    static readonly ConditionalWeakTable<Form, ZoomState> zoomStates = new ConditionalWeakTable<Form, ZoomState>();
    public static int Zoom { get { return zoom; } }
    public static int ClampZoom(int pct) { return Math.Max(70, Math.Min(250, pct)); }

    // Settings > Zoom, Ctrl+plus/minus/0, Ctrl+wheel, config `zoom`. Open windows change at once; Changed is raised so the list redraws.
    public static void SetZoom(int pct) {
        zoom = ClampZoom(pct);
        Form[] open; lock (forms) { open = forms.ToArray(); }
        // Freeze painting while the font, layout and list change, then repaint each window once (WM_SETREDRAW), so a zoom step is not drawn in pieces.
        List<Form> frozen = new List<Form>();
        foreach (Form f in open) { if (!f.IsDisposed && f.IsHandleCreated) { SendMessage(f.Handle, 0x000B, IntPtr.Zero, IntPtr.Zero); frozen.Add(f); } }
        try {
            foreach (Form f in frozen) ApplyZoom(f);
            EventHandler h = Changed;
            if (h != null) h(null, EventArgs.Empty);
        } finally {
            foreach (Form f in frozen) { if (!f.IsDisposed) { SendMessage(f.Handle, 0x000B, (IntPtr)1, IntPtr.Zero); f.Invalidate(true); } }
        }
    }

    // Raised after the user zoomed with Ctrl+wheel or Ctrl+plus/minus/0 (not for SetZoom calls from code): the picker saves `zoom`.
    public static event EventHandler ZoomStepped;
    static readonly int[] zoomSteps = { 70, 80, 90, 100, 110, 125, 150, 175, 200, 225, 250 };

    static void StepZoom(int dir) {   // dir: +1 larger, -1 smaller, 0 back to 100%
        int target = 100;
        if (dir > 0) { target = zoomSteps[zoomSteps.Length - 1]; foreach (int s in zoomSteps) { if (s > zoom) { target = s; break; } } }
        else if (dir < 0) { target = zoomSteps[0]; for (int i = zoomSteps.Length - 1; i >= 0; i--) { if (zoomSteps[i] < zoom) { target = zoomSteps[i]; break; } } }
        if (target == zoom) return;
        SetZoom(target);
        EventHandler h = ZoomStepped;
        if (h != null) h(null, EventArgs.Empty);
    }

    // Ctrl+wheel and Ctrl+plus/minus/0 anywhere in a Wrangler window (list, text boxes, dialogs). Installed once by Init.
    class ZoomFilter : IMessageFilter {
        int wheel;
        public bool PreFilterMessage(ref Message m) {
            bool isWheel = m.Msg == 0x020A, isKey = m.Msg == 0x0100;   // WM_MOUSEWHEEL, WM_KEYDOWN
            if (!isWheel && !isKey) return false;
            // The wheel message carries the key state itself (MK_CONTROL = 0x0008 in the low word of wParam); keys need the live state.
            bool ctrl = isWheel ? (((long)m.WParam & 0x0008) != 0 || (Control.ModifierKeys & Keys.Control) == Keys.Control) : (Control.ModifierKeys & Keys.Control) == Keys.Control;
            if (!ctrl) return false;
            Control c = Control.FromHandle(m.HWnd);
            Form f = c != null ? c.FindForm() : Form.ActiveForm;
            if (f == null) return false;
            lock (forms) { if (!forms.Contains(f)) return false; }
            try {
                if (isWheel) {
                    wheel += (short)(((long)m.WParam >> 16) & 0xFFFF);   // high word = wheel delta; a notch is 120, touchpads send less
                    int steps = wheel / 120; wheel -= steps * 120;
                    for (int i = 0; i < Math.Abs(steps); i++) StepZoom(steps > 0 ? 1 : -1);
                    return true;
                }
                int vk = (int)m.WParam;
                if (vk == 0xBB || vk == 0x6B) { StepZoom(1); return true; }          // = / + and numpad +
                if (vk == 0xBD || vk == 0x6D) { StepZoom(-1); return true; }         // - and numpad -
                if (vk == 0x30 || vk == 0x60) { StepZoom(0); return true; }          // 0 and numpad 0
            } catch { }
            return false;
        }
    }
    static bool zoomFilterSet;

    static void ApplyZoom(Form f) {
        ZoomState st;
        if (!zoomStates.TryGetValue(f, out st)) { st = new ZoomState(); st.BaseSize = f.Font.SizeInPoints; zoomStates.Add(f, st); }
        if (st.Pct == zoom) return;
        float r = zoom / (float)st.Pct;
        Rectangle wa = Screen.FromControl(f).WorkingArea;
        Point mid = new Point(f.Left + f.Width / 2, f.Top + f.Height / 2);
        f.SuspendLayout();
        try {
            // Font first (children without their own font inherit it), then the layout; both by the same factor so text still fits.
            Font old = f.Font;
            f.Font = new Font(old.FontFamily, st.BaseSize * zoom / 100f, old.Style, GraphicsUnit.Point);
            f.Scale(new SizeF(r, r));
            ScaleColumns(f, r);
        } finally { f.ResumeLayout(true); }
        st.Pct = zoom;
        // Keep the window centered where it was and on screen; if it is larger than the screen, it fills the screen instead.
        int w = Math.Min(f.Width, wa.Width), h = Math.Min(f.Height, wa.Height);
        int x = Math.Max(wa.Left, Math.Min(mid.X - w / 2, wa.Right - w)), y = Math.Max(wa.Top, Math.Min(mid.Y - h / 2, wa.Bottom - h));
        f.SetBounds(x, y, w, h);
    }

    static void ScaleColumns(Control c, float r) {
        ListView lv = c as ListView;
        if (lv != null) foreach (ColumnHeader col in lv.Columns) col.Width = (int)Math.Round(col.Width * r);
        foreach (Control k in c.Controls) ScaleColumns(k, r);
    }

    // Settings > Theme: switch now (UI thread). Raises Changed even when the colors stay the same.
    public static void SetMode(string m) {
        mode = Normalize(m);
        Refresh(true);
    }

    static void OnPreferenceChanged(object sender, UserPreferenceChangedEventArgs e) {
        if (mode != "system" && e.Category != UserPreferenceCategory.Accessibility) return;
        Form f = null;
        lock (forms) { foreach (Form x in forms) { if (x.IsHandleCreated && !x.IsDisposed) { f = x; break; } } }
        if (f == null) return;   // no window open: the next one picks up the current setting when it is created
        try {
            if (f.InvokeRequired) f.BeginInvoke(new MethodInvoker(delegate { Refresh(false); }));
            else Refresh(false);
        } catch { }
    }

    static void Refresh(bool force) {
        bool d = Resolve();
        if (d == dark && !force) return;
        bool flipped = d != dark;
        dark = d;
        if (flipped) {
            ApplyGlobal();
            Form[] open; lock (forms) { open = forms.ToArray(); }
            foreach (Form f in open) {
                if (f.IsDisposed) continue;
                TitleBar(f, true);
                ApplyTree(f);
                f.Invalidate(true);
            }
        }
        EventHandler h = Changed;
        if (h != null) h(null, EventArgs.Empty);
    }

    static void ApplyGlobal() {
        if (Build >= 17763 && (dark || appModeSet)) {
            // Native parts (text box right-click menus, scroll bars) follow the app mode. Undocumented uxtheme exports, so best effort.
            try { SetPreferredAppMode(dark ? (Build >= 18362 ? 2 : 1) : 0); FlushMenuThemes(); appModeSet = dark; } catch { }
        }
        if (dark) { ToolStripManager.Renderer = new WoDarkRenderer(); rendererSet = true; }
        else if (rendererSet) { ToolStripManager.RenderMode = ToolStripManagerRenderMode.Professional; rendererSet = false; }
        lock (tips) {
            for (int i = tips.Count - 1; i >= 0; i--) {
                ToolTip t = tips[i].Target as ToolTip;
                if (t == null) { tips.RemoveAt(i); continue; }
                try { t.OwnerDraw = dark; } catch { }
            }
        }
    }

    // Register a window: its title bar and controls follow the theme from now on. Call right after creating it.
    public static Form Track(Form f) {
        if (f == null) return f;
        f.HandleCreated += OnFormHandleCreated;
        f.Load += OnFormLoad;
        f.FormClosed += OnFormClosed;
        lock (forms) { forms.Add(f); }
        return f;
    }

    // Register a ToolTip: drawn dark in dark mode, native otherwise.
    public static ToolTip Tip(ToolTip t) {
        if (t == null) return t;
        t.Draw += OnTipDraw;
        t.OwnerDraw = dark;
        lock (tips) { tips.Add(new WeakReference(t)); }
        return t;
    }

    static void OnFormHandleCreated(object sender, EventArgs e) { TitleBar(sender as Form, false); }
    static void OnFormLoad(object sender, EventArgs e) {
        Control c = sender as Control;
        if (c == null) return;
        Form f = c as Form;
        if (f != null) { try { ApplyZoom(f); } catch { } }
        ApplyTree(c);
    }
    static void OnFormClosed(object sender, FormClosedEventArgs e) { lock (forms) { forms.Remove(sender as Form); } }

    static void TitleBar(Form f, bool redraw) {
        if (f == null || !f.IsHandleCreated || Build < 17763) return;
        try {
            int v = dark ? 1 : 0;
            // 20 = DWMWA_USE_IMMERSIVE_DARK_MODE (Windows 10 20H1 and later); 19 on 1809-1909.
            if (DwmSetWindowAttribute(f.Handle, 20, ref v, 4) != 0) DwmSetWindowAttribute(f.Handle, 19, ref v, 4);
            // 36 = DWMWA_TEXT_COLOR (Windows 11): bright caption text in dark mode, the system default otherwise. Ignored on Windows 10.
            int text = dark ? (Fore.B << 16) | (Fore.G << 8) | Fore.R : unchecked((int)0xFFFFFFFF);
            DwmSetWindowAttribute(f.Handle, 36, ref text, 4);
            if (redraw) SetWindowPos(f.Handle, IntPtr.Zero, 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0004 | 0x0010 | 0x0020);   // NOSIZE|NOMOVE|NOZORDER|NOACTIVATE|FRAMECHANGED
        } catch { }
    }

    // Recolor a control and everything inside it. In light mode only controls that were dark before are touched (restored).
    public static void ApplyTree(Control c) {
        if (c == null || c.IsDisposed) return;
        Orig o;
        if (!seen.TryGetValue(c, out o)) {
            if (dark) { o = Record(c); seen.Add(c, o); }
        }
        if (o != null && o.Role != "keep") { try { Style(c, o); } catch { } }
        foreach (Control k in c.Controls) ApplyTree(k);
    }

    // Leave a control's colors alone (for example a color swatch).
    public static void Keep(Control c) {
        if (c == null) return;
        Orig o;
        if (seen.TryGetValue(c, out o)) o.Role = "keep";
        else { o = new Orig(); o.Role = "keep"; seen.Add(c, o); }
    }

    static Orig Record(Control c) {
        Orig o = new Orig();
        o.Back = c.BackColor; o.Fore = c.ForeColor;
        // A color the control only inherits from its parent (ambient) is reset, not copied, when light mode restores it:
        // copying it would pin the parent's dark color on the control.
        o.BackSet = IsSet(c, "BackColor"); o.ForeSet = IsSet(c, "ForeColor");
        ButtonBase bb = c as ButtonBase;
        if (bb != null) {
            o.Flat = bb.FlatStyle; o.VisualBack = bb.UseVisualStyleBackColor;
            o.Border = bb.FlatAppearance.BorderColor; o.Over = bb.FlatAppearance.MouseOverBackColor; o.Down = bb.FlatAppearance.MouseDownBackColor;
        }
        ComboBox cb = c as ComboBox;
        if (cb != null) { o.Flat = cb.FlatStyle; o.Draw = cb.DrawMode; }
        ListView lv = c as ListView;
        if (lv != null) o.Grid = lv.GridLines;
        TextBox tb = c as TextBox;
        if (tb != null) o.Box = tb.BorderStyle;
        LinkLabel ll = c as LinkLabel;
        if (ll != null) { o.Link = ll.LinkColor; o.ActiveLink = ll.ActiveLinkColor; o.Visited = ll.VisitedLinkColor; o.DisabledLink = ll.DisabledLinkColor; }
        else if (c is Label) {
            int fc = c.ForeColor.ToArgb();
            if (fc == SystemColors.GrayText.ToArgb()) o.Role = "hint";
            else if (fc == Color.Firebrick.ToArgb() || fc == Color.Red.ToArgb()) o.Role = "error";
        }
        return o;
    }

    static void Style(Control c, Orig o) {
        if (c is Form) {
            if (dark) { c.BackColor = Back; c.ForeColor = Fore; } else Restore(c, o);
            return;
        }
        Button b = c as Button;
        if (b != null) {
            if (dark) {
                b.FlatStyle = FlatStyle.Flat; b.UseVisualStyleBackColor = false;
                b.BackColor = ButtonBack; b.ForeColor = Fore;
                b.FlatAppearance.BorderColor = Border; b.FlatAppearance.MouseOverBackColor = ButtonHover; b.FlatAppearance.MouseDownBackColor = ButtonDown;
                if (!o.PaintHooked) { b.Paint += OnButtonPaint; o.PaintHooked = true; }
            } else {
                b.FlatStyle = o.Flat; Restore(c, o);
                b.FlatAppearance.BorderColor = o.Border; b.FlatAppearance.MouseOverBackColor = o.Over; b.FlatAppearance.MouseDownBackColor = o.Down;
                b.UseVisualStyleBackColor = o.VisualBack;   // after BackColor, which clears it
            }
            return;
        }
        LinkLabel ll = c as LinkLabel;
        if (ll != null) {
            ll.LinkColor = dark ? Link : o.Link; ll.ActiveLinkColor = dark ? Link : o.ActiveLink;
            ll.VisitedLinkColor = dark ? Link : o.Visited; ll.DisabledLinkColor = dark ? Disabled : o.DisabledLink;
            return;
        }
        if (c is Label) {
            if (o.Role == "hint") c.ForeColor = dark ? Hint : o.Fore;
            else if (o.Role == "error") c.ForeColor = dark ? Error : o.Fore;
            return;   // other labels, check boxes, panels and group boxes inherit the form's colors
        }
        ComboBox cb = c as ComboBox;
        if (cb != null) {
            cb.FlatStyle = dark ? FlatStyle.Flat : o.Flat;
            if (dark) { cb.BackColor = Field; cb.ForeColor = FieldFore; } else Restore(c, o);
            // The flat style still draws the arrow button and the open list in light colors; WoCombo repaints the arrow and
            // the list items are drawn here.
            if (!o.ComboHooked) { cb.DrawItem += OnComboDrawItem; cb.DropDown += OnComboDropDown; o.ComboHooked = true; }
            if (dark && o.ComboPainter == null) o.ComboPainter = new WoCombo(cb);
            DrawMode want = dark ? DrawMode.OwnerDrawFixed : o.Draw;
            if (cb.DrawMode != want) cb.DrawMode = want;
            cb.Invalidate();
            return;
        }
        if (c is TextBoxBase || c is ListBox || c is ListView || c is TreeView || c is UpDownBase) {
            if (dark) { c.BackColor = Field; c.ForeColor = FieldFore; } else Restore(c, o);
            TextBox tb = c as TextBox;
            // The themed 3D border lights up in the Windows accent color on focus; a plain single border stays quiet in dark mode.
            if (tb != null && o.Box == BorderStyle.Fixed3D) tb.BorderStyle = dark ? BorderStyle.FixedSingle : o.Box;
            ListView lv = c as ListView;
            if (lv != null) {
                if (!o.HeaderHooked) {
                    lv.DrawColumnHeader += OnDrawHeader; lv.DrawItem += OnDrawItem; lv.DrawSubItem += OnDrawSubItem;
                    o.HeaderHooked = true;
                }
                lv.OwnerDraw = dark;   // only the column headers are drawn by us; rows stay native
                if (o.Grid) {
                    // Windows draws list grid lines in a fixed light color, so in dark mode they are turned off and drawn dim by WoGridLines.
                    if (dark && o.GridPainter == null) o.GridPainter = new WoGridLines(lv);
                    lv.GridLines = !dark;
                    lv.Invalidate();
                }
            }
            if (!(c is TextBox) || ((TextBox)c).Multiline) Native(c, o);
        }
    }

    // Dark scroll bars (and the list view's header strip) through the native "DarkMode_Explorer" theme, where Windows offers it.
    static void Native(Control c, Orig o) {
        if (Build < 17763) return;
        if (!o.NativeHooked) { c.HandleCreated += OnNativeHandleCreated; o.NativeHooked = true; }
        if (c.IsHandleCreated) NativeTheme(c);
    }
    static void OnNativeHandleCreated(object sender, EventArgs e) { Control c = sender as Control; if (c != null) NativeTheme(c); }
    static void NativeTheme(Control c) {
        try {
            IntPtr h = c.Handle;
            try { AllowDarkModeForWindow(h, dark); } catch { }
            SetWindowTheme(h, dark ? "DarkMode_Explorer" : null, null);
            if (c is ListView) {
                IntPtr hdr = SendMessage(h, 0x101F, IntPtr.Zero, IntPtr.Zero);   // LVM_GETHEADER
                if (hdr != IntPtr.Zero) {
                    try { AllowDarkModeForWindow(hdr, dark); } catch { }
                    SetWindowTheme(hdr, dark ? "DarkMode_ItemsView" : null, null);
                }
            }
        } catch { }
    }

    static void OnDrawHeader(object sender, DrawListViewColumnHeaderEventArgs e) {
        if (!dark) { e.DrawDefault = true; return; }
        Rectangle r = e.Bounds;
        using (SolidBrush bg = new SolidBrush(HeaderBack)) e.Graphics.FillRectangle(bg, r);
        using (Pen p = new Pen(HeaderLine)) {
            e.Graphics.DrawLine(p, r.Right - 1, r.Top + 3, r.Right - 1, r.Bottom - 4);
            e.Graphics.DrawLine(p, r.Left, r.Bottom - 1, r.Right, r.Bottom - 1);
        }
        TextFormatFlags f = TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix;
        HorizontalAlignment a = e.Header == null ? HorizontalAlignment.Left : e.Header.TextAlign;
        if (a == HorizontalAlignment.Right) f |= TextFormatFlags.Right; else if (a == HorizontalAlignment.Center) f |= TextFormatFlags.HorizontalCenter; else f |= TextFormatFlags.Left;
        string text = e.Header == null ? "" : e.Header.Text;
        TextRenderer.DrawText(e.Graphics, text, e.Font, Rectangle.Inflate(r, -6, 0), Fore, f);
    }
    static bool IsSet(Control c, string name) {
        try { PropertyDescriptor p = TypeDescriptor.GetProperties(c)[name]; return p == null || p.ShouldSerializeValue(c); } catch { return true; }
    }
    static void Restore(Control c, Orig o) {
        if (o.BackSet) c.BackColor = o.Back; else c.ResetBackColor();
        if (o.ForeSet) c.ForeColor = o.Fore; else c.ResetForeColor();
    }

    // Dark combo box items: the open list and, for a drop-down list, the closed box's text.
    static void OnComboDrawItem(object sender, DrawItemEventArgs e) {
        ComboBox cb = sender as ComboBox;
        if (cb == null) return;
        bool sel = (e.State & DrawItemState.Selected) != 0;
        Color back = dark ? (sel ? SelectBack : Field) : (sel ? SystemColors.Highlight : cb.BackColor);
        Color fore = dark ? FieldFore : (sel ? SystemColors.HighlightText : cb.ForeColor);
        using (SolidBrush bg = new SolidBrush(back)) e.Graphics.FillRectangle(bg, e.Bounds);
        if (e.Index >= 0 && e.Index < cb.Items.Count) {
            Rectangle tr = new Rectangle(e.Bounds.X + 2, e.Bounds.Y, Math.Max(0, e.Bounds.Width - 2), e.Bounds.Height);
            TextRenderer.DrawText(e.Graphics, cb.GetItemText(cb.Items[e.Index]), e.Font ?? cb.Font, tr, fore,
                TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        }
    }
    // Dark scroll bar on the open list, where Windows offers one.
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct COMBOBOXINFO { public int cbSize; public RECT rcItem, rcButton; public int stateButton; public IntPtr hwndCombo, hwndItem, hwndList; }
    [DllImport("user32.dll")] static extern bool GetComboBoxInfo(IntPtr hwnd, ref COMBOBOXINFO info);
    static void OnComboDropDown(object sender, EventArgs e) {
        ComboBox cb = sender as ComboBox;
        if (cb == null || Build < 17763) return;
        try {
            COMBOBOXINFO ci = new COMBOBOXINFO(); ci.cbSize = Marshal.SizeOf(typeof(COMBOBOXINFO));
            if (GetComboBoxInfo(cb.Handle, ref ci) && ci.hwndList != IntPtr.Zero) {
                try { AllowDarkModeForWindow(ci.hwndList, dark); } catch { }
                SetWindowTheme(ci.hwndList, dark ? "DarkMode_Explorer" : null, null);
            }
        } catch { }
    }

    // Whether the list had grid lines before dark mode turned the native ones off.
    static bool seenGrid(ListView lv) { Orig o; return seen.TryGetValue(lv, out o) && o.Grid; }

    // A disabled flat button draws its text in a gray that vanishes on a dark background; draw it lighter.
    static void OnButtonPaint(object sender, PaintEventArgs e) {
        Button b = sender as Button;
        if (!dark || b == null || b.Enabled || b.Image != null) return;
        Rectangle r = b.ClientRectangle;
        using (SolidBrush bg = new SolidBrush(ButtonBack)) e.Graphics.FillRectangle(bg, r);
        using (Pen p = new Pen(Border)) e.Graphics.DrawRectangle(p, r.X, r.Y, r.Width - 1, r.Height - 1);
        TextRenderer.DrawText(e.Graphics, b.Text, b.Font, r, Disabled, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis);
    }

    // Light mode: rows stay native. Dark mode: every row of a details list is drawn here, because the native dark theme draws
    // selected rows unevenly and the first column's text black on them. Cells keep their own colors; selected rows get one flat blue.
    static bool DrawRows(ListViewItem it) { return dark && it != null && it.ListView != null && it.ListView.View == View.Details; }
    static void OnDrawItem(object sender, DrawListViewItemEventArgs e) { e.DrawDefault = !DrawRows(e.Item); }
    static void OnDrawSubItem(object sender, DrawListViewSubItemEventArgs e) {
        if (!DrawRows(e.Item) || e.SubItem == null) { e.DrawDefault = true; return; }
        Rectangle b = e.Bounds;
        if (e.ColumnIndex == 0 && e.Header != null) b = new Rectangle(b.X, b.Y, e.Header.Width, b.Height);   // column 0 reports the whole row
        bool own = !e.Item.UseItemStyleForSubItems;
        bool sel = e.Item.Selected;
        Color back = sel ? SelectBack : (own ? e.SubItem.BackColor : e.Item.BackColor);
        if (back.IsEmpty) back = e.Item.ListView.BackColor;
        using (SolidBrush bg = new SolidBrush(back)) e.Graphics.FillRectangle(bg, b);
        using (Pen gp = new Pen(GridLine)) {
            if (e.Item.ListView.GridLines || seenGrid(e.Item.ListView)) {
                e.Graphics.DrawLine(gp, b.Left, b.Bottom - 1, b.Right - 1, b.Bottom - 1);
                e.Graphics.DrawLine(gp, b.Right - 1, b.Top, b.Right - 1, b.Bottom - 1);
            }
        }
        Rectangle tr = new Rectangle(b.X + 3, b.Y, Math.Max(0, b.Width - 4), b.Height);
        if (e.ColumnIndex == 0 && e.Item.ListView.CheckBoxes) {
            CheckBoxState cs = e.Item.Checked ? CheckBoxState.CheckedNormal : CheckBoxState.UncheckedNormal;
            Size gs = CheckBoxRenderer.GetGlyphSize(e.Graphics, cs);
            // Draw the box where Windows hit-tests it (the state-image slot, left of the icon/label), so a click on the box
            // ticks it instead of landing on the row and replacing the selection. The slot grows with display scaling.
            int slotRight = b.X + 20, textLeft = b.X + 20;
            try {
                Rectangle ic = e.Item.GetBounds(ItemBoundsPortion.Icon), lb = e.Item.GetBounds(ItemBoundsPortion.Label);
                if (ic.Left > b.X + gs.Width / 2 && ic.Left < b.X + 80) slotRight = ic.Left;
                if (lb.Left >= slotRight && lb.Left < b.X + 100) textLeft = lb.Left + 2;
            } catch { }
            int cx = b.X + Math.Max(0, (slotRight - b.X - gs.Width) / 2);
            CheckBoxRenderer.DrawCheckBox(e.Graphics, new Point(cx, b.Y + Math.Max(0, (b.Height - gs.Height) / 2)), cs);
            tr = new Rectangle(textLeft, b.Y, Math.Max(0, b.Right - textLeft - 1), b.Height);
        }
        Color fc = own ? e.SubItem.ForeColor : e.Item.ForeColor;
        Font font = (own ? e.SubItem.Font : e.Item.Font) ?? e.Item.ListView.Font;
        if (fc.IsEmpty || (sel && e.ColumnIndex == 0)) fc = FieldFore;
        TextFormatFlags f = TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix;
        HorizontalAlignment a = e.Header == null ? HorizontalAlignment.Left : e.Header.TextAlign;
        if (a == HorizontalAlignment.Right) f |= TextFormatFlags.Right; else if (a == HorizontalAlignment.Center) f |= TextFormatFlags.HorizontalCenter; else f |= TextFormatFlags.Left;
        TextRenderer.DrawText(e.Graphics, e.SubItem.Text, font, tr, fc, f);
    }

    static void OnTipDraw(object sender, DrawToolTipEventArgs e) {
        if (!dark) { e.DrawBackground(); e.DrawBorder(); e.DrawText(); return; }
        Rectangle r = e.Bounds;
        using (SolidBrush bg = new SolidBrush(MenuBack)) e.Graphics.FillRectangle(bg, r);
        using (Pen p = new Pen(Border)) e.Graphics.DrawRectangle(p, r.X, r.Y, r.Width - 1, r.Height - 1);
        Rectangle tr = new Rectangle(r.X + 3, r.Y, Math.Max(0, r.Width - 4), r.Height);
        TextRenderer.DrawText(e.Graphics, e.ToolTipText, e.Font, tr, Fore, TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
    }
}

// Draws dim grid lines over a details-view ListView after Windows paints it (dark mode only, native grid lines off).
public class WoGridLines : NativeWindow {
    readonly ListView lv;
    public WoGridLines(ListView l) {
        lv = l;
        l.HandleCreated += OnHandleCreated;
        l.HandleDestroyed += OnHandleDestroyed;
        if (l.IsHandleCreated) AssignHandle(l.Handle);
    }
    void OnHandleCreated(object sender, EventArgs e) { if (Handle == IntPtr.Zero) AssignHandle(lv.Handle); }
    void OnHandleDestroyed(object sender, EventArgs e) { ReleaseHandle(); }
    protected override void WndProc(ref Message m) {
        base.WndProc(ref m);
        if (m.Msg == 0x000F && WoTheme.Dark && !lv.GridLines) { try { Draw(); } catch { } }   // WM_PAINT
    }
    void Draw() {
        if (lv.IsDisposed || lv.View != View.Details || lv.Items.Count == 0) return;
        ListViewItem first = lv.TopItem;
        if (first == null) return;
        Rectangle fb = first.Bounds;
        int h = fb.Height;
        if (h <= 0) return;
        Rectangle cr = lv.ClientRectangle;
        int yEnd = Math.Min(cr.Bottom, fb.Top + (lv.Items.Count - first.Index) * h);
        ColumnHeader[] cols = new ColumnHeader[lv.Columns.Count];
        foreach (ColumnHeader c in lv.Columns) { if (c.DisplayIndex >= 0 && c.DisplayIndex < cols.Length) cols[c.DisplayIndex] = c; }
        using (Graphics g = lv.CreateGraphics())
        using (Pen p = new Pen(WoTheme.GridLine)) {
            for (int y = fb.Top + h - 1; y < yEnd; y += h) g.DrawLine(p, cr.Left, y, cr.Right, y);
            int x = fb.Left;   // includes the horizontal scroll offset
            foreach (ColumnHeader c in cols) {
                if (c == null) continue;
                x += c.Width;
                if (x - 1 >= cr.Left && x - 1 < cr.Right) g.DrawLine(p, x - 1, fb.Top, x - 1, yEnd - 1);
            }
        }
    }
}

// Repaints a flat combo box's arrow button and border in dark mode (WinForms draws them in light system colors).
public class WoCombo : NativeWindow {
    readonly ComboBox cb;
    public WoCombo(ComboBox c) {
        cb = c;
        c.HandleCreated += OnHandleCreated;
        c.HandleDestroyed += OnHandleDestroyed;
        if (c.IsHandleCreated) AssignHandle(c.Handle);
    }
    void OnHandleCreated(object sender, EventArgs e) { if (Handle == IntPtr.Zero) AssignHandle(cb.Handle); }
    void OnHandleDestroyed(object sender, EventArgs e) { ReleaseHandle(); }
    protected override void WndProc(ref Message m) {
        base.WndProc(ref m);
        if (m.Msg == 0x000F && WoTheme.Dark && cb.FlatStyle == FlatStyle.Flat) { try { Draw(); } catch { } }   // WM_PAINT
    }
    void Draw() {
        if (cb.IsDisposed) return;
        Rectangle r = cb.ClientRectangle;
        if (r.Width < 20 || r.Height < 8) return;
        int w = SystemInformation.VerticalScrollBarWidth;
        Rectangle arrow = new Rectangle(r.Right - w - 1, r.Top + 1, w, r.Height - 2);
        using (Graphics g = cb.CreateGraphics()) {
            using (SolidBrush bg = new SolidBrush(cb.Enabled ? WoTheme.ButtonBack : WoTheme.Field)) g.FillRectangle(bg, arrow);
            using (Pen p = new Pen(WoTheme.Border)) {
                g.DrawRectangle(p, r.X, r.Y, r.Width - 1, r.Height - 1);
                g.DrawLine(p, arrow.Left - 1, arrow.Top, arrow.Left - 1, arrow.Bottom - 1);
            }
            int cx = arrow.Left + arrow.Width / 2, cy = arrow.Top + arrow.Height / 2;
            Point[] tri = { new Point(cx - 4, cy - 2), new Point(cx + 4, cy - 2), new Point(cx, cy + 2) };
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (SolidBrush fb = new SolidBrush(cb.Enabled ? WoTheme.Fore : WoTheme.Disabled)) g.FillPolygon(fb, tri);
        }
    }
}

public class WoDarkColors : ProfessionalColorTable {
    public WoDarkColors() { UseSystemColors = false; }
    public override Color ToolStripDropDownBackground { get { return WoTheme.MenuBack; } }
    public override Color ImageMarginGradientBegin { get { return WoTheme.MenuBack; } }
    public override Color ImageMarginGradientMiddle { get { return WoTheme.MenuBack; } }
    public override Color ImageMarginGradientEnd { get { return WoTheme.MenuBack; } }
    public override Color MenuBorder { get { return WoTheme.Border; } }
    public override Color MenuItemBorder { get { return WoTheme.MenuHover; } }
    public override Color MenuItemSelected { get { return WoTheme.MenuHover; } }
    public override Color MenuItemSelectedGradientBegin { get { return WoTheme.MenuHover; } }
    public override Color MenuItemSelectedGradientEnd { get { return WoTheme.MenuHover; } }
    public override Color MenuItemPressedGradientBegin { get { return WoTheme.MenuHover; } }
    public override Color MenuItemPressedGradientMiddle { get { return WoTheme.MenuHover; } }
    public override Color MenuItemPressedGradientEnd { get { return WoTheme.MenuHover; } }
    public override Color SeparatorDark { get { return WoTheme.Border; } }
    public override Color SeparatorLight { get { return WoTheme.MenuBack; } }
    public override Color CheckBackground { get { return WoTheme.CheckBack; } }
    public override Color CheckSelectedBackground { get { return WoTheme.CheckBack; } }
    public override Color CheckPressedBackground { get { return WoTheme.CheckBack; } }
    public override Color ToolStripBorder { get { return WoTheme.Border; } }
    public override Color ToolStripGradientBegin { get { return WoTheme.Back; } }
    public override Color ToolStripGradientMiddle { get { return WoTheme.Back; } }
    public override Color ToolStripGradientEnd { get { return WoTheme.Back; } }
}

public class WoDarkRenderer : ToolStripProfessionalRenderer {
    public WoDarkRenderer() : base(new WoDarkColors()) { RoundedEdges = false; }
    protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e) {
        e.TextColor = (e.Item != null && !e.Item.Enabled) ? WoTheme.Disabled : WoTheme.Fore;
        base.OnRenderItemText(e);
    }
    protected override void OnRenderArrow(ToolStripArrowRenderEventArgs e) {
        e.ArrowColor = (e.Item != null && !e.Item.Enabled) ? WoTheme.Disabled : WoTheme.Fore;
        base.OnRenderArrow(e);
    }
    // The stock check mark is a black bitmap; draw a light one instead.
    protected override void OnRenderItemCheck(ToolStripItemImageRenderEventArgs e) {
        Rectangle r = e.ImageRectangle;
        if (r.Width <= 0 || r.Height <= 0) { base.OnRenderItemCheck(e); return; }
        r = Rectangle.Inflate(r, 1, 1);
        using (SolidBrush b = new SolidBrush(WoTheme.CheckBack)) e.Graphics.FillRectangle(b, r);
        SmoothingMode old = e.Graphics.SmoothingMode;
        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        using (Pen p = new Pen(WoTheme.Fore, 2f)) {
            e.Graphics.DrawLines(p, new PointF[] {
                new PointF(r.Left + r.Width * 0.25f, r.Top + r.Height * 0.52f),
                new PointF(r.Left + r.Width * 0.43f, r.Top + r.Height * 0.70f),
                new PointF(r.Left + r.Width * 0.76f, r.Top + r.Height * 0.32f) });
        }
        e.Graphics.SmoothingMode = old;
    }
}
'@
        [WoTheme]::Init($Mode); [WoTheme]::SetZoom($Zoom)
    } catch { Write-AppLog "Theme support unavailable, the windows stay light: $_" }
}

# A new Form registered with the theme (title bar and controls follow light/dark). Use instead of New-Object ...Form.
# Gives the controls of a window names a screen reader can announce (buttons and check boxes by their text; lists, boxes and edit fields by the
# label next to them or by the window title). Call it once after the controls are added. Never changes how anything looks or behaves.
function Set-AccessibleNames($Container, [string]$Fallback = '') {
    try {
        $lastLabel = ''
        foreach ($c in @($Container.Controls)) {
            if ($c -is [System.Windows.Forms.Label]) { if ($c.Text -and $c.Text.Length -lt 60) { $lastLabel = ([string]$c.Text).Trim().TrimEnd(':') }; continue }
            if ($c.AccessibleName) { continue }
            if ($c -is [System.Windows.Forms.Button] -or $c -is [System.Windows.Forms.CheckBox]) { $c.AccessibleName = ([string]$c.Text) -replace '\.\.\.$', '' -replace '&', '' }
            elseif ($c -is [System.Windows.Forms.ListView] -or $c -is [System.Windows.Forms.TextBox] -or $c -is [System.Windows.Forms.ComboBox] -or $c -is [System.Windows.Forms.NumericUpDown]) {
                $n = $(if ($lastLabel) { $lastLabel } else { $Fallback }); if ($n) { $c.AccessibleName = $n }
            }
        }
    } catch { }
}

function New-ThemedForm {
    $f = New-Object System.Windows.Forms.Form
    if ('WoTheme' -as [type]) { [void][WoTheme]::Track($f) }
    $f
}

# A new ToolTip drawn in the theme's colors. Use instead of New-Object ...ToolTip.
function New-ThemedToolTip {
    $t = New-Object System.Windows.Forms.ToolTip
    if ('WoTheme' -as [type]) { [void][WoTheme]::Tip($t) }
    $t
}
