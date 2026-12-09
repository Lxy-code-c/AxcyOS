# AxcyOS-Gui.ps1  --  the graphical window (WinForms, no console)
#
# Wraps the two engines as child processes and streams their output:
#   source : AxcyOS-Get.ps1   (UUP dump, or a local ISO)
#   build  : AxcyOS-Build.ps1 (inject + pack)
#
# ASCII-only source. Every visible string comes from data\ui.txt, which is
# read explicitly as UTF-8, so Chinese labels survive bad transfer encodings.

param(
    [switch]$NoElevate
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
try { [System.Windows.Forms.Application]::EnableVisualStyles() } catch { }

# High-DPI: without this the whole window is bitmap-stretched and looks blurry
# on 125% / 150% displays. Best effort: the newer API if present, the old one
# otherwise, and silence on systems that have neither.
try {
    Add-Type -Namespace AxcyNat -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();' -ErrorAction Stop
    [void][AxcyNat.Dpi]::SetProcessDPIAware()
} catch { }

# ============================================================
# modern control set (rounded cards / flat buttons / flat radios)
# ============================================================
$uiSource = @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Windows.Forms;

namespace AxcyUI
{
    // Shared palette: one place to change the look.
    public static class Tok
    {
        public static readonly Color Canvas   = Color.FromArgb(22, 23, 26);
        public static readonly Color Card     = Color.FromArgb(30, 32, 36);
        public static readonly Color CardEdge = Color.FromArgb(45, 48, 54);
        public static readonly Color Text     = Color.FromArgb(232, 234, 237);
        public static readonly Color Muted    = Color.FromArgb(154, 160, 166);
        public static readonly Color Accent   = Color.FromArgb(138, 180, 248);
        public static readonly Color Good     = Color.FromArgb(129, 201, 149);
        public static readonly Color Danger   = Color.FromArgb(242, 138, 138);
        public static readonly Color Field    = Color.FromArgb(37, 39, 44);
    }

    internal static class Gfx
    {
        public static GraphicsPath Round(Rectangle r, int radius)
        {
            var p = new GraphicsPath();
            int d = Math.Max(1, radius * 2);
            if (d > r.Width) d = r.Width;
            if (d > r.Height) d = r.Height;
            p.AddArc(r.X, r.Y, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }

        public static Color Mix(Color a, Color b, double t)
        {
            return Color.FromArgb(
                (int)(a.A + (b.A - a.A) * t),
                (int)(a.R + (b.R - a.R) * t),
                (int)(a.G + (b.G - a.G) * t),
                (int)(a.B + (b.B - a.B) * t));
        }
    }

    // A rounded card with a small title, children live inside .Body.
    public class Card : Panel
    {
        public Panel Body;
        public string Title = "";
        public int Radius = 12;

        public Card()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                     ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
            BackColor = Tok.Card;
            Body = new Panel();
            Body.BackColor = Tok.Card;
            Body.Location = new Point(0, 38);
            Controls.Add(Body);
            UpdateRegion();
        }

        void UpdateRegion()
        {
            if (Width <= 0 || Height <= 0) return;
            using (var path = Gfx.Round(new Rectangle(0, 0, Width, Height), Radius))
                Region = new Region(path);
        }

        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            if (Body != null) Body.Size = new Size(Width, Math.Max(0, Height - 38));
            UpdateRegion();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
            var r = new Rectangle(0, 0, Width - 1, Height - 1);
            using (var path = Gfx.Round(r, Radius))
            using (var pen = new Pen(Tok.CardEdge))
                g.DrawPath(pen, path);
            if (!string.IsNullOrEmpty(Title))
            {
                using (var f = new Font("Segoe UI Semibold", 9.5f))
                using (var b = new SolidBrush(Tok.Accent))
                    g.DrawString(Title, f, b, 18, 12);
            }
        }
    }

    // Rounded container, no title (used for the log well).
    public class Well : Panel
    {
        public int Radius = 12;

        public Well()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                     ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
            BackColor = Tok.Field;
            UpdateRegion();
        }

        void UpdateRegion()
        {
            if (Width <= 0 || Height <= 0) return;
            using (var path = Gfx.Round(new Rectangle(0, 0, Width, Height), Radius))
                Region = new Region(path);
        }

        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            UpdateRegion();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            var r = new Rectangle(0, 0, Width - 1, Height - 1);
            using (var path = Gfx.Round(r, Radius))
            using (var pen = new Pen(Tok.CardEdge))
                g.DrawPath(pen, path);
        }
    }

    // Flat button with rounded corners, real hover/press/disabled states.
    public class RoundButton : Button
    {
        public int Radius = 9;
        bool hover, down;

        public RoundButton()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                     ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            BackColor = Tok.Field;
            ForeColor = Tok.Text;
            Cursor = Cursors.Hand;
            Font = new Font("Segoe UI", 9f);
            UseVisualStyleBackColor = false;
        }

        protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hover = false; down = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) { down = true; Invalidate(); base.OnMouseDown(e); }
        protected override void OnMouseUp(MouseEventArgs e) { down = false; Invalidate(); base.OnMouseUp(e); }
        protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;

            Color baseColor = Enabled ? BackColor : Gfx.Mix(BackColor, Tok.Canvas, 0.55);
            if (Enabled)
            {
                if (down) baseColor = Gfx.Mix(baseColor, Color.Black, 0.18);
                else if (hover) baseColor = Gfx.Mix(baseColor, Color.White, 0.10);
            }

            var r = new Rectangle(0, 0, Width - 1, Height - 1);
            using (var path = Gfx.Round(r, Radius))
            {
                using (var b = new SolidBrush(baseColor)) g.FillPath(b, path);
                using (var pen = new Pen(Gfx.Mix(baseColor, Color.White, 0.14))) g.DrawPath(pen, path);
            }

            Color fg = Enabled ? ForeColor : Tok.Muted;
            TextRenderer.DrawText(g, Text, Font, r, fg,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter |
                TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);

            if (Focused && ShowFocusCues)
            {
                var inner = new Rectangle(3, 3, Width - 7, Height - 7);
                using (var path = Gfx.Round(inner, Math.Max(2, Radius - 3)))
                using (var pen = new Pen(Gfx.Mix(fg, baseColor, 0.55)) { DashStyle = DashStyle.Dot })
                    g.DrawPath(pen, path);
            }
        }
    }

    // Radio button drawn flat: 16px ring, accent dot when checked.
    public class FlatRadio : RadioButton
    {
        bool hover;

        public FlatRadio()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                     ControlStyles.OptimizedDoubleBuffer, true);
            ForeColor = Tok.Text;
            Font = new Font("Segoe UI", 9f);
            Cursor = Cursors.Hand;
            AutoSize = false;
        }

        protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hover = false; Invalidate(); base.OnMouseLeave(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;

            var ring = new Rectangle(0, (Height - 16) / 2, 16, 16);
            Color col = Checked ? Tok.Accent : (hover ? Gfx.Mix(Tok.Muted, Tok.Text, 0.4) : Tok.Muted);
            if (!Enabled) col = Gfx.Mix(col, Tok.Canvas, 0.6);
            using (var pen = new Pen(col, 1.6f)) g.DrawEllipse(pen, ring);
            if (Checked)
            {
                Color dot = Enabled ? Tok.Accent : Gfx.Mix(Tok.Accent, Tok.Canvas, 0.6);
                using (var b = new SolidBrush(dot))
                    g.FillEllipse(b, new Rectangle(ring.X + 4, ring.Y + 4, 8, 8));
            }
            var textRect = new Rectangle(24, 0, Math.Max(0, Width - 24), Height);
            TextRenderer.DrawText(g, Text, Font, textRect, Enabled ? Tok.Text : Tok.Muted,
                TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        }
    }
}
'@
if (-not ("AxcyUI.Card" -as [type])) {
    Add-Type -TypeDefinition $uiSource -ReferencedAssemblies System.Windows.Forms, System.Drawing -ErrorAction Stop
}

$script:Root    = $PSScriptRoot
$script:Repo    = Split-Path $script:Root -Parent
$script:DataDir = Join-Path $script:Repo "data"
$script:Ver     = "1.1.0"
$script:Started = Get-Date
$script:Proc    = $null
$script:Job     = ""
$script:Busy    = $false
$script:StOut   = @{ Pos = 0; Rest = ""; Dec = $null }
$script:StErr   = @{ Pos = 0; Rest = ""; Dec = $null }
$script:OutPath = ""
$script:ErrPath = ""
$script:LibFiles = @()
$script:AppRows = @()

function Get-UiText {
    param([string]$Path)
    $map = @{}
    if (-not (Test-Path -LiteralPath $Path)) { return $map }
    foreach ($line in (Get-Content -LiteralPath $Path -Encoding UTF8)) {
        if ($line -match "^\s*#" -or $line.Trim() -eq "") { continue }
        $i = $line.IndexOf("=")
        if ($i -lt 1) { continue }
        $k = $line.Substring(0, $i).Trim()
        $v = $line.Substring($i + 1)
        $map[$k] = $v.Replace("\n", "`n")
    }
    return $map
}

$uiFile = Join-Path $script:DataDir "ui.txt"
$UI = Get-UiText $uiFile
function T {
    param([string]$Key, [string]$Fallback = "")
    if ($UI.ContainsKey($Key) -and $UI[$Key] -ne "") { return $UI[$Key] }
    return $Fallback
}

# version comes from the VERSION file so the window never claims a stale number
$verFile = Join-Path $script:Repo "VERSION"
if (Test-Path -LiteralPath $verFile) {
    try {
        $vt = ((Get-Content -LiteralPath $verFile -Raw) -replace "\s", "")
        if ($vt -match "^\d+(\.\d+)*$") { $script:Ver = $vt }
    } catch { }
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal($id)
    return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ---- the build needs admin for DISM + oscdimg, so the window asks up front ----
if (-not $NoElevate -and -not (Test-Admin)) {
    try {
        Start-Process -FilePath "powershell.exe" -Verb RunAs -WindowStyle Hidden -ArgumentList @(
            "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"", "-NoElevate"
        )
        exit
    } catch {
        [System.Windows.Forms.MessageBox]::Show((T "msg.needadmin" "Administrator rights are required. Right-click and pick Run as administrator.")) | Out-Null
        exit
    }
}

# ---- library helpers ----
function Get-LibraryDir {
    if (Test-Path "E:\") { return "E:\AxcyOS\source" }
    return (Join-Path $env:PUBLIC "AxcyOS\source")
}

# ============================================================
# window
# ============================================================
$form = New-Object System.Windows.Forms.Form
$form.Text = (T "app.title" "AxcyOS") + "  v" + $script:Ver
$wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$winH = 900
if ($wa.Height -gt 0 -and ($wa.Height - 40) -lt $winH) { $winH = $wa.Height - 40 }
if ($winH -lt 720) { $winH = 720 }
$form.Size = New-Object System.Drawing.Size(940, $winH)
$form.MinimumSize = New-Object System.Drawing.Size(940, 640)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = "FixedSingle"
$form.MaximizeBox = $false
$form.BackColor = [System.Drawing.Color]::FromArgb(22, 23, 26)
$form.ForeColor = [System.Drawing.Color]::FromArgb(232, 234, 237)
$form.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)

$title = New-Object System.Windows.Forms.Label
$title.Text = (T "app.headline" "AxcyOS  -  Windows 10, minus the noise")
$title.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 17)
$title.ForeColor = [System.Drawing.Color]::FromArgb(138, 180, 248)
$title.AutoSize = $true
$title.Location = New-Object System.Drawing.Point(20, 14)
$form.Controls.Add($title)

$sub = New-Object System.Windows.Forms.Label
$sub.Text = (T "app.sub" "ISO source: UUP dump or your own file.  Build: debloat + first-logon setup + clean ISO.")
$sub.ForeColor = [System.Drawing.Color]::FromArgb(154, 160, 166)
$sub.AutoSize = $true
$sub.Location = New-Object System.Drawing.Point(22, 50)
$form.Controls.Add($sub)

# one hairline under the header: the only "chrome" the flat dark look needs
$divider = New-Object System.Windows.Forms.Panel
$divider.Location = New-Object System.Drawing.Point(20, 76)
$divider.Size = New-Object System.Drawing.Size(900, 1)
$divider.BackColor = [System.Drawing.Color]::FromArgb(40, 43, 48)
$form.Controls.Add($divider)

# 1366x768 这类屏幕放不下 900px 高的内容，用滚动宿主兜住，避免日志区被窗口底边切掉
$host_ = New-Object System.Windows.Forms.Panel
$host_.Location = New-Object System.Drawing.Point(0, 84)
$host_.Size = New-Object System.Drawing.Size(($form.ClientSize.Width), ($form.ClientSize.Height - 84))
$host_.AutoScroll = $true
$host_.BackColor = [System.Drawing.Color]::FromArgb(22, 23, 26)
$form.Controls.Add($host_)

function New-Card {
    param([string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H)
    $c = New-Object AxcyUI.Card
    $c.Title = $Text
    $c.Location = New-Object System.Drawing.Point($X, $Y)
    $c.Size = New-Object System.Drawing.Size($W, $H)
    $c.Body.Size = New-Object System.Drawing.Size($W, ($H - 38))
    return $c
}

function New-Label {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 0, [int]$H = 18, [int]$R = 154, [int]$G = 160, [int]$B = 166)
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text
    $l.Location = New-Object System.Drawing.Point($X, $Y)
    $l.ForeColor = [System.Drawing.Color]::FromArgb($R, $G, $B)
    $l.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)
    if ($W -gt 0) { $l.Size = New-Object System.Drawing.Size($W, $H) } else { $l.AutoSize = $true }
    return $l
}

function New-Combo {
    param([int]$X, [int]$Y, [int]$W)
    $c = New-Object System.Windows.Forms.ComboBox
    $c.DropDownStyle = "DropDownList"
    $c.FlatStyle = "Flat"
    $c.Location = New-Object System.Drawing.Point($X, $Y)
    $c.Size = New-Object System.Drawing.Size($W, 26)
    $c.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)
    $c.BackColor = [System.Drawing.Color]::FromArgb(45, 47, 51)
    $c.ForeColor = [System.Drawing.Color]::FromArgb(232, 234, 237)
    return $c
}

function New-Button {
    param([string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H, [string]$Kind = "ghost")
    $b = New-Object AxcyUI.RoundButton
    $b.Text = $Text
    $b.Location = New-Object System.Drawing.Point($X, $Y)
    $b.Size = New-Object System.Drawing.Size($W, $H)
    switch ($Kind) {
        "primary" { $b.BackColor = [System.Drawing.Color]::FromArgb(138, 180, 248); $b.ForeColor = [System.Drawing.Color]::FromArgb(18, 20, 24); $b.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 9.5) }
        "success" { $b.BackColor = [System.Drawing.Color]::FromArgb(129, 201, 149); $b.ForeColor = [System.Drawing.Color]::FromArgb(18, 20, 24); $b.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 10) }
        "danger"  { $b.BackColor = [System.Drawing.Color]::FromArgb(58, 38, 40); $b.ForeColor = [System.Drawing.Color]::FromArgb(242, 138, 138) }
        default   { $b.BackColor = [System.Drawing.Color]::FromArgb(37, 39, 44); $b.ForeColor = [System.Drawing.Color]::FromArgb(232, 234, 237) }
    }
    return $b
}

# ---------- 1. source ----------
$g1 = New-Card (T "g1" "1 - ISO source") 20 8 880 234
$host_.Controls.Add($g1)

$rdoUup = New-Object AxcyUI.FlatRadio
$rdoUup.Text = (T "src.uup" "UUP dump (Microsoft update servers: any build, Insider, ARM64)")
$rdoUup.Location = New-Object System.Drawing.Point(14, 22)
$rdoUup.Size = New-Object System.Drawing.Size(700, 22)
$rdoUup.Checked = $true
$rdoUup.ForeColor = [System.Drawing.Color]::FromArgb(232, 234, 237)
$g1.Body.Controls.Add($rdoUup)

$g1.Body.Controls.Add((New-Label (T "src.family" "Family") 32 54))
$cboFam = New-Combo 110 50 300
foreach ($f in @(
    (T "fam.w10" "Windows 10 22H2 (latest servicing)"),
    (T "fam.w11" "Windows 11 (latest public)"),
    (T "fam.ins" "Windows 11 Insider preview"),
    (T "fam.any" "Custom keyword")
)) { $null = $cboFam.Items.Add($f) }
$cboFam.SelectedIndex = 0
$g1.Body.Controls.Add($cboFam)

$txtKw = New-Object System.Windows.Forms.TextBox
$txtKw.Location = New-Object System.Drawing.Point(418, 50)
$txtKw.Size = New-Object System.Drawing.Size(140, 24)
$txtKw.Enabled = $false
$txtKw.BackColor = [System.Drawing.Color]::FromArgb(45, 47, 51)
$txtKw.ForeColor = [System.Drawing.Color]::FromArgb(232, 234, 237)
$txtKw.Text = "19045"
$g1.Body.Controls.Add($txtKw)

$g1.Body.Controls.Add((New-Label (T "src.arch" "Target arch") 566 54))
$cboArch = New-Combo 646 50 128
foreach ($a in @(
    (T "arch.auto" "Auto (this PC)"),
    (T "arch.amd64" "x64 / amd64"),
    (T "arch.x86" "x86 (32-bit)"),
    (T "arch.arm64" "ARM64")
)) { $null = $cboArch.Items.Add($a) }
$cboArch.SelectedIndex = 0
$g1.Body.Controls.Add($cboArch)

$g1.Body.Controls.Add((New-Label (T "src.lang" "Language") 32 88))
$cboLang = New-Combo 110 84 140
foreach ($l in @("zh-cn", "zh-tw", "en-us", "ja-jp", "ko-kr")) { $null = $cboLang.Items.Add($l) }
$cboLang.SelectedIndex = 0
$g1.Body.Controls.Add($cboLang)

$g1.Body.Controls.Add((New-Label (T "src.ed" "Edition") 262 88))
$cboEd = New-Combo 330 84 240
foreach ($e in @("Windows Pro|PROFESSIONAL", "Windows Home|CORE", "Windows Home China|CORECOUNTRYSPECIFIC", "Windows Pro Workstations|PPIPRO", "Windows Education|EDUCATION", "Windows Enterprise|ENTERPRISE")) {
    $null = $cboEd.Items.Add($e.Split("|")[0] + "  (" + $e.Split("|")[1] + ")")
}
$cboEd.SelectedIndex = 0
$g1.Body.Controls.Add($cboEd)

$btnUup = New-Button (T "btn.uup" "Get the ISO via UUP") 586 80 280 42 "primary"
$g1.Body.Controls.Add($btnUup)

$rdoFile = New-Object AxcyUI.FlatRadio
$rdoFile.Text = (T "src.file" "Local ISO file (an image you already own)")
$rdoFile.Location = New-Object System.Drawing.Point(14, 132)
$rdoFile.Size = New-Object System.Drawing.Size(600, 22)
$rdoFile.ForeColor = [System.Drawing.Color]::FromArgb(232, 234, 237)
$g1.Body.Controls.Add($rdoFile)

$g1.Body.Controls.Add((New-Label (T "iso.label" "ISO") 32 166))
$cboIso = New-Combo 110 162 460
$g1.Body.Controls.Add($cboIso)

$btnBrowse = New-Button (T "btn.browse" "Browse...") 578 160 110 26
$g1.Body.Controls.Add($btnBrowse)

$btnRefresh = New-Button (T "btn.refresh" "Refresh") 692 160 176 26
$g1.Body.Controls.Add($btnRefresh)

# ---------- 2. apps ----------
$g2 = New-Card (T "g2" "2 - Preinstalled apps to remove") 20 252 880 240
$host_.Controls.Add($g2)

$clb = New-Object System.Windows.Forms.CheckedListBox
$clb.Location = New-Object System.Drawing.Point(14, 24)
$clb.Size = New-Object System.Drawing.Size(620, 172)
$clb.BackColor = [System.Drawing.Color]::FromArgb(45, 47, 51)
$clb.ForeColor = [System.Drawing.Color]::FromArgb(232, 234, 237)
$clb.BorderStyle = "None"
$clb.CheckOnClick = $true
$clb.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)
$clb.IntegralHeight = $false
$g2.Body.Controls.Add($clb)

$catFile = Join-Path $script:DataDir "AxcyOS-Apps.txt"
if (Test-Path -LiteralPath $catFile) {
    foreach ($line in (Get-Content -LiteralPath $catFile -Encoding UTF8)) {
        if ($line.Trim() -eq "" -or $line.TrimStart().StartsWith("#")) { continue }
        $p = $line.Split("|")
        if ($p.Count -lt 4) { continue }
        $def = $false
        if ($p.Count -ge 5 -and $p[4].Trim().ToLower() -eq "d") { $def = $true }
        $script:AppRows += [pscustomobject]@{
            No    = $p[0].Trim()
            Id    = $p[1].Trim()
            Label = $p[2].Trim()
            Cn    = $p[3].Trim()
            Dflt  = $def
        }
    }
}
foreach ($a in $script:AppRows) {
    $txt = ("[{0}] {1}  ({2})" -f $a.No, $a.Cn, $a.Id)
    $idx = $clb.Items.Add($txt)
    if ($a.Dflt) { $clb.SetItemChecked($idx, $true) }
}

$hintApps = New-Label (T "apps.hint" "Tick = remove at first logon.  New accounts are covered too (provisioned packages).") 646 26 224 52
$g2.Body.Controls.Add($hintApps)

$cntLbl = New-Label "" 652 82 200 20 138 180 248
$g2.Body.Controls.Add($cntLbl)

$btnAll = New-Button (T "btn.all" "All 20") 650 106 100 26
$g2.Body.Controls.Add($btnAll)

$btnDef = New-Button (T "btn.def" "Default 16") 752 106 110 26
$g2.Body.Controls.Add($btnDef)

$btnNone = New-Button (T "btn.none" "None") 650 140 100 26
$g2.Body.Controls.Add($btnNone)

# counts are read from the catalog, so editing data\AxcyOS-Apps.txt keeps the
# button labels honest
$defCount = @($script:AppRows | Where-Object { $_.Dflt }).Count
if ($script:AppRows.Count -gt 0) {
    $btnAll.Text = (T "btn.all" "All") + " " + $script:AppRows.Count
    $btnDef.Text = (T "btn.def" "Default") + " " + $defCount
}

# ---------- 3. build ----------
$g3 = New-Card (T "g3" "3 - Build the AxcyOS ISO") 20 502 880 120
$host_.Controls.Add($g3)

$script:OutDir = if (Test-Path "E:\") { "E:\AxcyOS" } else { Join-Path $env:PUBLIC "AxcyOS" }

$btnBuild = New-Button ((T "btn.build" "Build  ->") + "  <name>-AxcyOS.iso") 16 22 500 46 "success"
$g3.Body.Controls.Add($btnBuild)
$btnStop = New-Button (T "btn.stop" "Stop") 528 22 130 46 "danger"
$btnStop.Enabled = $false
$g3.Body.Controls.Add($btnStop)

$btnOpen = New-Button (T "btn.open" "Open output folder") 666 22 200 30
$g3.Body.Controls.Add($btnOpen)

$lblPath = New-Label ((T "build.hint" "Output") + " " + $script:OutDir) 668 56 198 24 120 126 132
$lblPath.AutoEllipsis = $true
$g3.Body.Controls.Add($lblPath)

# ---------- log ----------
$logWell = New-Object AxcyUI.Well
$logWell.Location = New-Object System.Drawing.Point(20, 634)
$logH = 162
if ($logH -lt 80) { $logH = 80 }
$logWell.Size = New-Object System.Drawing.Size(880, $logH)
$host_.Controls.Add($logWell)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Location = New-Object System.Drawing.Point(14, 12)
$txtLog.Size = New-Object System.Drawing.Size(852, ($logH - 24))
$txtLog.Anchor = "Top,Left,Right,Bottom"
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = "Vertical"
$txtLog.BorderStyle = "None"
$txtLog.BackColor = [System.Drawing.Color]::FromArgb(37, 39, 44)
$txtLog.ForeColor = [System.Drawing.Color]::FromArgb(198, 202, 208)
$txtLog.Font = New-Object System.Drawing.Font("Consolas", 9)
$logWell.Controls.Add($txtLog)

function Write-Log {
    param([string]$Line)
    # A 20-60 minute UUP run can print tens of thousands of lines; cap the
    # buffer so the window does not slow down or run out of memory.
    if ($txtLog.Lines.Length -gt 4000) {
        $keep = $txtLog.Lines[($txtLog.Lines.Length - 2500)..($txtLog.Lines.Length - 1)]
        $txtLog.Text = (($keep -join "`r`n") + "`r`n")
    }
    $txtLog.AppendText($Line + "`r`n")
    $txtLog.SelectionStart = $txtLog.TextLength
    $txtLog.ScrollToCaret()
}

function Update-Count {
    $n = 0
    for ($i = 0; $i -lt $clb.Items.Count; $i++) { if ($clb.GetItemChecked($i)) { $n++ } }
    $cntLbl.Text = ("{0} / {1}" -f $n, $clb.Items.Count)
}

function Load-Library {
    $dir = Get-LibraryDir
    $script:LibFiles = @()
    if (Test-Path -LiteralPath $dir) {
        $script:LibFiles = @(Get-ChildItem -LiteralPath $dir -Filter "*.iso" -File -ErrorAction SilentlyContinue |
                             Where-Object { $_.Name -notlike "*-AxcyOS.iso" } |
                             Sort-Object LastWriteTime -Descending)
    }
    $cboIso.Items.Clear()
    [void]$cboIso.Items.Add((T "iso.auto" "Auto - newest in the library"))
    foreach ($f in $script:LibFiles) { [void]$cboIso.Items.Add($f.Name) }
    if ($script:LibFiles.Count -gt 1) { [void]$cboIso.Items.Add((T "iso.all" "All ISOs in the library (one by one)")) }
    $cboIso.SelectedIndex = 0
}

function Sync-UiState {
    $busy = $script:Busy
    $fileMode = $rdoFile.Checked
    $rdoUup.Enabled = -not $busy
    $rdoFile.Enabled = -not $busy
    $cboFam.Enabled = (-not $busy) -and (-not $fileMode)
    $cboArch.Enabled = (-not $busy) -and (-not $fileMode)
    $cboLang.Enabled = (-not $busy) -and (-not $fileMode)
    $cboEd.Enabled = (-not $busy) -and (-not $fileMode)
    $txtKw.Enabled = (-not $busy) -and (-not $fileMode) -and ($cboFam.SelectedIndex -eq 3)
    $btnUup.Enabled = (-not $busy) -and (-not $fileMode)
    $cboIso.Enabled = (-not $busy) -and $fileMode
    $btnBrowse.Enabled = (-not $busy) -and $fileMode
    $btnRefresh.Enabled = (-not $busy) -and $fileMode
    $clb.Enabled = -not $busy
    $btnAll.Enabled = -not $busy
    $btnDef.Enabled = -not $busy
    $btnNone.Enabled = -not $busy
    $btnBuild.Enabled = -not $busy
    $btnOpen.Enabled = $true
    $btnStop.Enabled = [bool]$busy
}

# ============================================================
# child process runner  (stdout + stderr, streamed line by line)
# ============================================================
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 700

function Read-Stream {
    param([string]$Path, [hashtable]$State, [string]$Prefix = "")
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return }
    try {
        $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $len = $fs.Length
            if ($len -gt $State.Pos) {
                $null = $fs.Seek($State.Pos, [IO.SeekOrigin]::Begin)
                $want = $len - $State.Pos
                $buf = New-Object byte[] $want
                $got = $fs.Read($buf, 0, $want)
                if ($got -gt 0) {
                    $State.Pos = $State.Pos + $got
                    if (-not $State.Dec) { $State.Dec = [Text.Encoding]::UTF8.GetDecoder() }
                    $chunk = $State.Dec.GetString($buf, 0, $got, $false)
                    $State.Rest = $State.Rest + $chunk
                }
            }
        } finally { $fs.Dispose() }
    } catch { return }
    while ($true) {
        $i = $State.Rest.IndexOf("`n")
        if ($i -lt 0) { break }
        $line = $State.Rest.Substring(0, $i).TrimEnd("`r")
        $State.Rest = $State.Rest.Substring($i + 1)
        $line = $line -replace "`e\[[0-9;]*m", ""
        if ($line.Trim() -ne "") { Write-Log ($Prefix + $line) }
    }
}

function Flush-Stream {
    param([hashtable]$State, [string]$Prefix = "")
    if ($State.Dec) {
        $tail = $State.Dec.GetString((New-Object byte[] 0), 0, 0, $true)
        if ($tail) { $State.Rest = $State.Rest + $tail }
    }
    if ($State.Rest -and $State.Rest.Trim() -ne "") {
        $line = ($State.Rest -replace "`e\[[0-9;]*m", "")
        foreach ($l in ($line -split "`r?`n")) { if ($l.Trim() -ne "") { Write-Log ($Prefix + $l) } }
    }
    $State.Rest = ""
}

function Set-Busy {
    param([bool]$On, [string]$Text = "")
    $script:Busy = $On
    Sync-UiState
    if ($On) {
        $script:Started = Get-Date
        $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $form.Text = (T "app.busy" "AxcyOS  -  working, please wait") + "  v" + $script:Ver
        if ($Text -ne "") { Write-Log $Text }
    } else {
        $form.Cursor = [System.Windows.Forms.Cursors]::Default
        $form.Text = (T "app.title" "AxcyOS") + "  v" + $script:Ver
    }
}

# Quote a value for the child powershell command line, following the same rules
# CommandLineToArgvW uses when it parses the line back:
#   - CR/LF dropped (a newline would end the argument outright)
#   - no space and no quote -> pass through untouched
#   - backslashes are doubled only when they sit right before a quote (or before
#     the closing quote), which is what keeps "E:\a b\" and UNC paths intact
#   - a literal quote becomes \" (plus doubled preceding backslashes)
# This still stops a value from breaking out of its own argument.
function Quote-Arg([string]$v) {
    $s = "$v" -replace '[\r\n]', ''
    if ($s -eq "") { return '""' }
    if ($s -notmatch '[\s"]') { return $s }
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append('"')
    $bs = 0
    foreach ($ch in $s.ToCharArray()) {
        if ($ch -eq '\') { $bs++; continue }
        if ($ch -eq '"') {
            [void]$sb.Append('\' * (2 * $bs + 1))
            [void]$sb.Append('"')
            $bs = 0
            continue
        }
        if ($bs -gt 0) { [void]$sb.Append('\' * $bs); $bs = 0 }
        [void]$sb.Append($ch)
    }
    if ($bs -gt 0) { [void]$sb.Append('\' * (2 * $bs)) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Start-Job2 {
    param([string]$Script, [string]$ArgLine, [string]$Kind)
    $tag = [guid]::NewGuid().ToString("N")
    $script:OutPath = Join-Path $env:TEMP ("axcy-" + $tag + ".log")
    $script:ErrPath = $script:OutPath + ".err"
    $script:StOut = @{ Pos = 0; Rest = ""; Dec = $null }
    $script:StErr = @{ Pos = 0; Rest = ""; Dec = $null }
    $script:Job = $Kind

    $psArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$Script`"")
    if ($ArgLine -ne "") { $psArgs += $ArgLine }
    $script:Proc = Start-Process -FilePath "powershell.exe" -ArgumentList $psArgs `
        -WorkingDirectory $script:Root -WindowStyle Hidden -PassThru `
        -RedirectStandardOutput $script:OutPath -RedirectStandardError $script:ErrPath
    $timer.Start()
}

$timer.add_Tick({
    Read-Stream $script:OutPath $script:StOut ""
    Read-Stream $script:ErrPath $script:StErr "! "
    if (-not $script:Proc) { $timer.Stop(); return }
    $exited = $false
    try { $exited = $script:Proc.HasExited } catch { $exited = $true }
    if (-not $exited) {
        # elapsed time in the title bar: the only progress signal a black-box
        # UUP run can honestly give
        $mins = [int]((Get-Date) - $script:Started).TotalMinutes
        $form.Text = (T "app.busy" "working") + "  " + $mins + " min  |  v" + $script:Ver
        return
    }

    $timer.Stop()
    Read-Stream $script:OutPath $script:StOut ""
    Read-Stream $script:ErrPath $script:StErr "! "
    Flush-Stream $script:StOut ""
    Flush-Stream $script:StErr "! "
    $code = 1
    try { $code = $script:Proc.ExitCode } catch { $code = 1 }
    Set-Busy $false
    if ($code -eq 0) {
        Write-Log (T "log.ok" "Done. Exit code 0.")
        if ($script:Job -eq "uup" -or $script:Job -eq "copy") {
            Load-Library
            if ($script:LibFiles.Count -gt 0) { Write-Log ((T "log.newiso" "New ISO in the library:") + " " + $script:LibFiles[0].Name) }
        }
    } else {
        Write-Log ((T "log.fail" "Stopped with exit code") + " " + $code + ".")
    }
    try {
        if ($script:OutPath) { Remove-Item -LiteralPath $script:OutPath -Force -ErrorAction SilentlyContinue }
        if ($script:ErrPath) { Remove-Item -LiteralPath $script:ErrPath -Force -ErrorAction SilentlyContinue }
    } catch { }
    $script:Proc = $null
    $script:Job = ""
})

# ============================================================
# buttons
# ============================================================
$btnAll.add_Click({ for ($i = 0; $i -lt $clb.Items.Count; $i++) { $clb.SetItemChecked($i, $true) } ; Update-Count })
$btnNone.add_Click({ for ($i = 0; $i -lt $clb.Items.Count; $i++) { $clb.SetItemChecked($i, $false) } ; Update-Count })
$btnDef.add_Click({
    for ($i = 0; $i -lt $clb.Items.Count; $i++) { $clb.SetItemChecked($i, [bool]$script:AppRows[$i].Dflt) }
    Update-Count
})
$clb.add_Click({ Update-Count })
$clb.add_SelectedIndexChanged({ Update-Count })

$rdoFile.add_CheckedChanged({ Sync-UiState })
$rdoUup.add_CheckedChanged({ Sync-UiState })
$cboFam.add_SelectedIndexChanged({ Sync-UiState })

$btnRefresh.add_Click({ Load-Library; Write-Log ((T "log.lib" "Library refreshed:") + " " + $script:LibFiles.Count + " ISO(s).") })

$btnBrowse.add_Click({
    if ($script:Busy) { return }
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = (T "dlg.pick" "Pick a Windows ISO")
    $dlg.Filter = "ISO image (*.iso)|*.iso|All files (*.*)|*.*"
    $dir = Get-LibraryDir
    if (Test-Path -LiteralPath $dir) { $dlg.InitialDirectory = $dir }
    if ($dlg.ShowDialog() -eq "OK") {
        Write-Log ((T "log.picked" "Selected:") + " " + $dlg.FileName)
        Set-Busy $true (T "log.copy" "Copying the ISO into the library...")
        try {
            Start-Job2 -Script (Join-Path $script:Root "AxcyOS-Get.ps1") -ArgLine ("-FromFile " + (Quote-Arg $dlg.FileName)) -Kind "copy"
        } catch {
            Set-Busy $false
            Write-Log ("! " + $_.Exception.Message)
        }
    }
})


$btnUup.add_Click({
    if ($script:Busy) { return }
    $kw = ""
    $ex = ""
    switch ($cboFam.SelectedIndex) {
        0 { $kw = "Windows 10, version 22H2" }
        1 { $kw = "Windows 11"; $ex = "(?i)Insider" }
        2 { $kw = "Insider" }
        3 { $kw = $txtKw.Text.Trim(); if ($kw -eq "") { $kw = "19045" } }
    }
    $lang = $cboLang.SelectedItem.ToString()
    $ed = ($cboEd.SelectedItem.ToString() -replace "^.*\(", "").TrimEnd(")")
    $arch = ""
    switch ($cboArch.SelectedIndex) {
        1 { $arch = "amd64" }
        2 { $arch = "x86" }
        3 { $arch = "arm64" }
    }
    $argLine = ("-UupGo -Uup {0} -UupLang {1} -UupEd {2}" -f (Quote-Arg $kw), (Quote-Arg $lang), (Quote-Arg $ed))
    if ($ex -ne "") { $argLine = $argLine + (" -UupExclude " + (Quote-Arg $ex)) }
    if ($arch -ne "") { $argLine = $argLine + (" -UupArch " + (Quote-Arg $arch)) }
    Set-Busy $true (T "log.uup" "UUP: resolving builds, then downloading and converting. 20-60 min.")
    try {
        Start-Job2 -Script (Join-Path $script:Root "AxcyOS-Get.ps1") -ArgLine $argLine -Kind "uup"
    } catch {
        Set-Busy $false
        Write-Log ("! " + $_.Exception.Message)
    }
})

$btnBuild.add_Click({
    if ($script:Busy) { return }
    $pick = @()
    for ($i = 0; $i -lt $clb.Items.Count; $i++) {
        if ($clb.GetItemChecked($i)) { $pick += $script:AppRows[$i].No }
    }
    $appsPick = "none"
    if ($pick.Count -gt 0) { $appsPick = ($pick -join ",") }

    if ($script:LibFiles.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show((T "msg.nolib" "No ISO in the library yet. Fetch one via UUP or Browse.")) | Out-Null
        return
    }

    $isoArgs = ""
    if ($rdoFile.Checked) {
        $all = ($script:LibFiles.Count -gt 1) -and ($cboIso.SelectedIndex -eq ($cboIso.Items.Count - 1))
        if ($all) {
            $quoted = (@($script:LibFiles | ForEach-Object { Quote-Arg $_.FullName }) -join ",")
            Write-Log ((T "log.buildsrc" "Source ISOs:") + " " + $script:LibFiles.Count)
        } else {
            $sel = 0
            if ($cboIso.SelectedIndex -gt 0) { $sel = $cboIso.SelectedIndex - 1 }
            $one = $script:LibFiles[$sel]
            if (-not $one) { $one = $script:LibFiles[0] }
            $quoted = Quote-Arg $one.FullName
            Write-Log ((T "log.buildsrc" "Source ISO:") + " " + $one.FullName)
        }
        $isoArgs = "-Iso " + $quoted
    } else {
        $one = $script:LibFiles[0]
        $isoArgs = ('-Iso ' + (Quote-Arg $one.FullName))
        Write-Log ((T "log.buildsrc" "Source ISO:") + " " + $one.FullName)
    }

    $argLine = ('-AppsPick "' + $appsPick + '" -NoPrompt')
    if ($isoArgs -ne "") { $argLine = $isoArgs + " " + $argLine }
    Set-Busy $true ((T "log.build" "Building. Copying the image, injecting the payload, packing the ISO.") + "  apps=" + $pick.Count)
    try {
        Start-Job2 -Script (Join-Path $script:Root "AxcyOS-Build.ps1") -ArgLine $argLine -Kind "build"
    } catch {
        Set-Busy $false
        Write-Log ("! " + $_.Exception.Message)
    }
})

$btnOpen.add_Click({
    $out = $script:OutDir
    if (Test-Path -LiteralPath $out) { Start-Process -FilePath "explorer.exe" -ArgumentList "`"$out`"" }
    else { Write-Log (T "msg.noout" "The output folder does not exist yet.") }
})

# Stop: kills the whole child tree (powershell -> cmd -> aria2/7z/dism ...),
# otherwise only the wrapper dies and the download keeps running unnoticed.
$btnStop.add_Click({
    if (-not $script:Busy) { return }
    $childPid = $null
    try { if ($script:Proc) { $childPid = $script:Proc.Id } } catch { $childPid = $null }
    if (-not $childPid) { Write-Log (T "log.nothing" "Nothing is running."); return }
    Write-Log ((T "log.stop" "Stopping the job ...") + "  pid " + $childPid)
    try {
        Start-Process -FilePath "taskkill.exe" -ArgumentList @("/PID", "$childPid", "/T", "/F") `
            -WindowStyle Hidden -Wait -ErrorAction Stop | Out-Null
    } catch {
        Write-Log ("! " + $_.Exception.Message)
        try { Stop-Process -Id $childPid -Force -ErrorAction SilentlyContinue } catch { }
    }
})

$form.add_FormClosing({
    if (-not $script:Busy) { return }
    $ea = $null
    if ($args -and $args.Count -gt 0) { $ea = $args[$args.Count - 1] }
    $r = [System.Windows.Forms.MessageBox]::Show((T "msg.closing" "A job is still running. Closing now leaves it running in the background. Close anyway?"), "AxcyOS", "YesNo", "Warning")
    if ($r -ne "Yes" -and $ea) { $ea.Cancel = $true }
})

$form.add_Shown({
    Load-Library
    Sync-UiState
    Update-Count
    Write-Log (T "log.ready" "Ready. Pick a source, tick the apps, press Build.")
    if ($script:AppRows.Count -eq 0) { Write-Log ("! " + (T "log.nodata" "App catalog unreadable.")) }
    if ($script:LibFiles.Count -eq 0) { Write-Log (T "log.nolibwarn" "No ISO in the library yet.") }
})

[void]$form.ShowDialog()
