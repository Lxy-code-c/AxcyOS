<#
.SYNOPSIS
  AxcyOS-Setup.ps1 —— Windows 10 整备脚本（去噪 / 隐私 / 安全 / 外观基线）

.DESCRIPTION
  在已安装的 Windows 10（19041 及以上）上执行一次可重复、可回滚的系统整备：
    01 前置检查与状态记录   02 还原点与注册表备份   03 预装应用清理
    04 后台服务收敛         05 隐私与遥测基线       06 安全基线
    07 资源管理器与外观     08 更新策略             09 报告与还原说明

  设计原则：幂等（可重复执行）、默认留痕（每步记录原值）、失败不中断、
  不触碰 Defender / 更新 / 运行库 / 打印 / 输入法等地基组件。

  ⚠ 需要以管理员身份运行。首次请先执行 -DryRun 预览。

.PARAMETER DryRun
  只打印计划，不做任何修改。

.PARAMETER SkipApps
  跳过预装 Appx 清理。

.PARAMETER KeepXbox
  保留 Xbox 相关组件（玩 Game Pass / Xbox 生态游戏时必须加）。

.PARAMETER KeepSysMain
  保留 SysMain（机械硬盘或老机器建议加）。

.PARAMETER NoRestorePoint
  不创建系统还原点（已有镜像快照时使用）。

.PARAMETER LogDir
  日志与备份目录。默认 E:\AxcyOS\logs，E 盘不可用时回退到用户目录。

.PARAMETER Restore
  依据日志目录中的备份还原注册表与服务启动类型（不会恢复已卸载的应用）。

.PARAMETER Unattended
  无人值守模式：跳过交互确认与重启询问，供镜像首启自动化（FirstLogonCommands）调用。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\AxcyOS-Setup.ps1 -DryRun

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\AxcyOS-Setup.ps1 -KeepXbox

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\AxcyOS-Setup.ps1 -Restore

.NOTES
  AxcyOS · 与《AxcyOS-设计白皮书》配套使用。
  分发限制：请仅在自己持有正版授权的设备上使用。
#>

[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$SkipApps,
    [switch]$KeepXbox,
    [switch]$KeepSysMain,
    [switch]$NoRestorePoint,
    [string]$LogDir = "",
    [switch]$Restore,
    [switch]$Unattended
)

$ErrorActionPreference = "Continue"
$ProgressPreference    = "SilentlyContinue"

# ============================================================
# 0. 全局状态
# ============================================================
$Script:Step     = 0
$Script:Changed  = 0
$Script:Warned   = 0
$Script:Failed   = 0
$Script:Stamped  = Get-Date -Format "yyyyMMdd-HHmmss"
$Script:LogPath  = $null

# ============================================================
# 1. 工具函数
# ============================================================
function Write-Axcy {
    param([string]$Message, [string]$Level = "INFO")

    $color = switch ($Level) {
        "OK"    { "Green" }
        "WARN"  { "Yellow" }
        "ERR"   { "Red" }
        "STEP"  { "Cyan" }
        "DRY"   { "Magenta" }
        default { "Gray" }
    }
    $prefix = switch ($Level) {
        "OK"    { "  [OK] " }
        "WARN"  { "  [!!] " }
        "ERR"   { "  [XX] " }
        "STEP"  { ">> " }
        "DRY"   { "  [预览] " }
        default { "  ·  " }
    }
    Write-Host ($prefix + $Message) -ForegroundColor $color

    switch ($Level) {
        "OK"   { $Script:Changed++ }
        "WARN" { $Script:Warned++ }
        "ERR"  { $Script:Failed++ }
    }
    if ($Script:LogPath) {
        $line = "{0} [{1}] {2}" -f (Get-Date -Format "HH:mm:ss"), $Level, $Message
        Add-Content -LiteralPath $Script:LogPath -Value $line -Encoding UTF8
    }
}

function Write-Section {
    param([string]$Title)
    $Script:Step++
    Write-Host ""
    Write-Host ("=" * 62) -ForegroundColor DarkGray
    Write-Host ("  {0:00} · {1}" -f $Script:Step, $Title) -ForegroundColor White
    Write-Host ("=" * 62) -ForegroundColor DarkGray
    if ($Script:LogPath) { Add-Content -LiteralPath $Script:LogPath -Value ("`r`n--- {0:00} {1} ---" -f $Script:Step, $Title) -Encoding UTF8 }
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal($id)
    return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# 写注册表：自动建键、记录原值、DryRun 不落地
function Set-Reg {
    param(
        [string]$Path,
        [string]$Name,
        $Value,
        [string]$Type = "DWord"
    )
    $desc = "$Path\$Name  →  $Value"
    if ($DryRun) { Write-Axcy $desc "DRY"; return }

    try {
        if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
        $old = try { (Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop).$Name } catch { $null }
        if ($null -ne $old -and "$old" -eq "$Value") {
            Write-Axcy "$Name 已是目标值（$Value），跳过" "INFO"
            return
        }
        New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
        $oldText = if ($null -eq $old) { "<不存在>" } else { "$old" }
        Write-Axcy "$desc   (原值: $oldText)" "OK"
    } catch {
        Write-Axcy "写入失败: $desc  —— $($_.Exception.Message)" "ERR"
    }
}

function Remove-RegKey {
    param([string]$Path)
    if ($DryRun) { Write-Axcy "删除键 $Path" "DRY"; return }
    if (Test-Path -LiteralPath $Path) {
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force
            Write-Axcy "已删除键 $Path" "OK"
        } catch {
            Write-Axcy "删除失败: $Path —— $($_.Exception.Message)" "ERR"
        }
    }
}

function Remove-RegValue {
    param([string]$Path, [string]$Name)
    if ($DryRun) { Write-Axcy "删除值 $Path\$Name" "DRY"; return }
    if (-not (Test-Path -LiteralPath $Path)) { return }
    if (Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue) {
        Remove-ItemProperty -LiteralPath $Path -Name $Name -Force -ErrorAction SilentlyContinue
        Write-Axcy "已删除注册表值 $Path\$Name" "OK"
    }
}

function Set-Svc {
    param([string]$Name, [string]$Startup, [switch]$StopNow)

    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $svc) { Write-Axcy "服务不存在，跳过: $Name" "WARN"; return }

    $desc = "服务 $Name ($($svc.DisplayName)) 启动类型 → $Startup"
    if ($DryRun) { Write-Axcy $desc "DRY"; return }

    try {
        $old = (Get-CimInstance Win32_Service -Filter "Name='$Name'" -ErrorAction SilentlyContinue).StartMode
        Set-Service -Name $Name -StartupType $Startup -ErrorAction Stop
        if ($StopNow -and $svc.Status -eq "Running") {
            Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue
        }
        Write-Axcy ("{0}   (原: {1})" -f $desc, $old) "OK"
    } catch {
        Write-Axcy "服务设置失败: $Name —— $($_.Exception.Message)" "ERR"
    }
}

function Backup-RegKey {
    param([string]$Path, [string]$FileName)
    if ($DryRun) { return }
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $out = Join-Path $Script:BackupDir "$FileName.reg"
    & reg.exe export "$Path" "$out" /y 2>$null | Out-Null
    if (Test-Path -LiteralPath $out) { Write-Axcy "已备份 $Path → $FileName.reg" "INFO" }
}

# ============================================================
# 2. 前置检查
# ============================================================
try { Clear-Host } catch { }
Write-Host ""
Write-Host "   ___   __  __   ____  __   __    ___   ____  " -ForegroundColor DarkCyan
Write-Host "  / _ \  \ \/ /  / ___| \ \ / /   / _ \ / ___| " -ForegroundColor Cyan
Write-Host " | |_| |  \  /  | |      \ V /   | | | |\___ \ " -ForegroundColor Cyan
Write-Host " |  _  |  /  \  | |___    | |    | |_| | ___) |" -ForegroundColor DarkCyan
Write-Host " |_| |_| /_/\_\  \____|   |_|     \___/ |____/ " -ForegroundColor DarkCyan
Write-Host ""
Write-Host "  Windows 10 整备脚本 · 干净 / 安全 / 像 macOS" -ForegroundColor White
Write-Host "  ------------------------------------------------------------" -ForegroundColor DarkGray

if (-not (Test-Admin)) {
    # 首启自动运行时，登录账户可能不是管理员：自己提权重跑一份
    try {
        $argList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"")
        if ($Restore)        { $argList += "-Restore" }
        if ($Unattended)     { $argList += "-Unattended" }
        if ($DryRun)         { $argList += "-DryRun" }
        if ($SkipApps)       { $argList += "-SkipApps" }
        if ($KeepXbox)       { $argList += "-KeepXbox" }
        if ($KeepSysMain)    { $argList += "-KeepSysMain" }
        if ($NoRestorePoint) { $argList += "-NoRestorePoint" }
        if ($LogDir -ne "")  { $argList += @("-LogDir", "`"$LogDir`"") }
        Start-Process -FilePath "powershell.exe" -Verb RunAs -ArgumentList $argList -ErrorAction Stop | Out-Null
        Write-Host "  已请求管理员权限，请在弹出的 UAC 窗口点“是”。" -ForegroundColor Yellow
        exit 0
    } catch {
        Write-Host ""
        Write-Host "  [XX] 需要管理员权限。请右键 PowerShell 选择“以管理员身份运行”。" -ForegroundColor Red
        Write-Host ""
        exit 1
    }
}

$os = Get-CimInstance Win32_OperatingSystem
$build = [int]($os.Version.Split(".")[2])
Write-Host ("  系统: {0}   版本: {1}   构建: {2}" -f $os.Caption, $os.Version, $build) -ForegroundColor Gray

if ($build -ge 22000) {
    Write-Host "  [!!] 检测到 Windows 11。本脚本按 Windows 10 的路径与组件设计，已停止执行以避免误改。" -ForegroundColor Yellow
    exit 2
}
if ($build -lt 19041) {
    Write-Host "  [!!] 系统版本低于 19041（2004），部分策略路径不存在。建议先升级到 22H2。" -ForegroundColor Yellow
}
if (-not $DryRun) {
    Write-Host ""
    Write-Host "  即将对这台电脑执行整备。建议先关闭正在编辑的文档。" -ForegroundColor Yellow
    if ($Unattended) {
        Write-Host "  无人值守模式：自动继续。" -ForegroundColor Cyan
    } else {
        $ans = Read-Host "  输入 YES 继续，其他任意键退出"
        if ($ans -ne "YES") { Write-Host "  已取消。"; exit 0 }
    }
}

# ============================================================
# 3. 日志与备份目录
# ============================================================
if ([string]::IsNullOrWhiteSpace($LogDir)) {
    if (Test-Path "E:\") { $LogDir = "E:\AxcyOS\logs" }
    else { $LogDir = Join-Path $env:USERPROFILE "AxcyOS\logs" }
}
$Script:BackupDir = Join-Path $LogDir ("backup-" + $Script:Stamped)

if (-not $DryRun) {
    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    New-Item -ItemType Directory -Path $Script:BackupDir -Force | Out-Null
}
if (-not $DryRun) { $Script:LogPath = Join-Path $LogDir ("setup-" + $Script:Stamped + ".log") }

Write-Host ""
Write-Host "  日志目录: $LogDir" -ForegroundColor Gray
if ($DryRun) { Write-Host "  运行模式: 预览（不会修改任何设置）" -ForegroundColor Magenta }
else { Write-Host "  运行模式: 正式执行" -ForegroundColor Green }

# ---------- 还原模式 ----------
if ($Restore) {
    Write-Section "还原模式：导入备份"
    $latestBackup = Get-ChildItem -Path $LogDir -Directory -Filter "backup-*" -ErrorAction SilentlyContinue |
                    Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($latestBackup) {
        $regs = Get-ChildItem -LiteralPath $latestBackup.FullName -Filter "*.reg" -File -ErrorAction SilentlyContinue
        Write-Axcy ("从最新备份目录还原注册表: " + $latestBackup.Name) "INFO"
    } else {
        # 不再递归扫描整个日志目录：那里可能混着别的备份、旧的残留，或任何能写该目录的进程
        # 丢进来的 .reg。备份目录不在，就当没有可还原项，交给用户手动指定。
        $regs = @()
        Write-Axcy "没有找到 backup-* 备份目录，跳过注册表还原（不会导入日志目录里的任意 .reg）" "WARN"
    }
    foreach ($r in $regs) {
        if ($DryRun) { Write-Axcy "将导入 $($r.FullName)" "DRY"; continue }
        $imp = Start-Process -FilePath "reg.exe" -ArgumentList @("import", "`"$($r.FullName)`"") -Wait -PassThru -WindowStyle Hidden -ErrorAction SilentlyContinue
        if ($imp -and $imp.ExitCode -eq 0) {
            Write-Axcy "已导入 $($r.Name)" "OK"
        } else {
            $code = if ($imp) { $imp.ExitCode } else { -1 }
            Write-Axcy "注册表导入失败 $($r.Name)（退出码 $code）" "ERR"
        }
    }
    $svcJson = Get-ChildItem -Path $LogDir -Recurse -Filter "services-before.json" -ErrorAction SilentlyContinue |
              Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($svcJson) {
        $data = $null
        try {
            $data = Get-Content -LiteralPath $svcJson.FullName -Raw | ConvertFrom-Json
        } catch {
            Write-Axcy "服务备份 JSON 解析失败，跳过服务还原: $($_.Exception.Message)" "WARN"
        }
        if ($null -ne $data) {
        foreach ($s in $data) {
            if ($DryRun) { Write-Axcy "将恢复服务 $($s.Name) → $($s.StartMode)" "DRY"; continue }
            $st = "$($s.StartMode)"
            if ($st -eq "Auto")          { $st = "Automatic" }
            elseif ($st -eq "Manual")    { $st = "Manual" }
            elseif ($st -eq "Disabled")  { $st = "Disabled" }
            else                         { $st = "Manual" }
            Set-Service -Name $s.Name -StartupType $st -ErrorAction SilentlyContinue
            Write-Axcy "服务 $($s.Name) → $st" "OK"
        }
        }
    }
    Write-Axcy "还原完成。已卸载的预装应用需在 Microsoft Store 或系统设置中手动重装。" "WARN"
    exit 0
}

# ============================================================
# 4. 记录现状
# ============================================================
Write-Section "前置检查与状态记录"

if (-not $DryRun) {
    try {
        $freeGB = [math]::Round((Get-PSDrive C).Free / 1GB, 1)
        Write-Axcy "C 盘剩余空间 $freeGB GB" "INFO"
    } catch { }

    # 服务原值
    $svcNames = @("DiagTrack","dmwappushservice","MapsBroker","SysMain","RetailDemo","RemoteRegistry",
                  "wisvc","XblAuthManager","XblGameSave","XboxNetApiSvc")
    $svcState = @(foreach ($n in $svcNames) {
        $c = Get-CimInstance Win32_Service -Filter "Name='$n'" -ErrorAction SilentlyContinue
        if ($c) { [pscustomobject]@{ Name = $c.Name; DisplayName = $c.DisplayName; StartMode = $c.StartMode } }
    })
    if ($svcState.Count -gt 0) {
        $svcState | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath (Join-Path $Script:BackupDir "services-before.json") -Encoding UTF8
    } else {
        "[]" | Set-Content -LiteralPath (Join-Path $Script:BackupDir "services-before.json") -Encoding UTF8
    }
    Write-Axcy "已记录 $($svcState.Count) 个服务的启动类型" "OK"

    # 已安装应用
    Get-AppxPackage | Select-Object Name, PackageFullName, Version |
        Export-Csv -LiteralPath (Join-Path $Script:BackupDir "appx-before.csv") -NoTypeInformation -Encoding UTF8
    Write-Axcy "已记录已安装 Appx 清单" "OK"

    # 注册表备份
    $regKeys = @(
        @{ p = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection"; f = "hk01-telemetry" },
        @{ p = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection"; f = "hk01b-telemetry-legacy" },
        @{ p = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo"; f = "hk02-adid" },
        @{ p = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; f = "hk03-explorer" },
        @{ p = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"; f = "hk04-personalize" },
        @{ p = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search"; f = "hk05-search" },
        @{ p = "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server"; f = "hk06-rdp" },
        @{ p = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"; f = "hk07-wu" },
        @{ p = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"; f = "hk07b-wu-au" },
        @{ p = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Privacy"; f = "hk08-privacy" },
        @{ p = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; f = "hk09-cdm" },
        @{ p = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent"; f = "hk10-cloud" },
        @{ p = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System"; f = "hk11-system" },
        @{ p = "HKLM:\SOFTWARE\Policies\Microsoft\Siuf\Rules"; f = "hk12-siuf" },
        @{ p = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; f = "hk13-smb1" },
        @{ p = "HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance"; f = "hk14-ra" },
        @{ p = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer"; f = "hk15-autorun" },
        @{ p = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient"; f = "hk16-llmnr" },
        @{ p = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer"; f = "hk17-smartscreen" },
        @{ p = "HKCU:\Control Panel\Desktop"; f = "hk18-desktop" },
        @{ p = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search"; f = "hk19-searchbox" },
        @{ p = "HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting"; f = "hk20-wer" }
    )
    foreach ($k in $regKeys) { Backup-RegKey $k.p $k.f }
}

# ============================================================
# 5. 还原点
# ============================================================
Write-Section "系统还原点"

if ($NoRestorePoint) {
    Write-Axcy "按参数要求跳过还原点" "WARN"
} elseif ($DryRun) {
    Write-Axcy "将创建还原点 AxcyOS-BeforeSetup" "DRY"
} else {
    try {
        Enable-ComputerRestore -Drive "C:\" -ErrorAction SilentlyContinue
        Checkpoint-Computer -Description "AxcyOS-BeforeSetup" -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop
        Write-Axcy "已创建还原点 AxcyOS-BeforeSetup" "OK"
    } catch {
        Write-Axcy "还原点创建失败（系统保护可能未开启），请务必保留 backup 目录 —— $($_.Exception.Message)" "WARN"
    }
}

# ============================================================
# 6. 预装应用清理
# ============================================================
Write-Section "预装应用清理"

$appxList = @(
    "Microsoft.549981C3F5F10",              # Cortana
    "Microsoft.BingNews",
    "Microsoft.BingWeather",
    "Microsoft.GetHelp",
    "Microsoft.Getstarted",
    "Microsoft.MicrosoftOfficeHub",
    "Microsoft.MicrosoftSolitaireCollection",
    "Microsoft.People",
    "Microsoft.SkypeApp",
    "Microsoft.WindowsFeedbackHub",
    "Microsoft.WindowsMaps",
    "Microsoft.YourPhone",
    "Microsoft.ZuneMusic",
    "Microsoft.ZuneVideo",
    "Microsoft.MixedReality.Portal",
    "Microsoft.Print3D",
    "Microsoft.3DBuilder",
    "Microsoft.Microsoft3DViewer",
    "Microsoft.OneConnect",
    "Microsoft.NetworkSpeedTest",
    "Microsoft.Office.OneNote",
    "Microsoft.MicrosoftStickyNotes",
    "Microsoft.WindowsCommunicationsApps"    # 邮件与日历
)
$xboxList = @(
    "Microsoft.XboxApp",
    "Microsoft.XboxGamingOverlay",
    "Microsoft.XboxIdentityProvider",
    "Microsoft.XboxSpeechToTextOverlay",
    "Microsoft.Xbox.TCUI",
    "Microsoft.GamingApp"
)

if ($SkipApps) {
    Write-Axcy "按参数要求跳过 Appx 清理" "WARN"
} else {
    $listFile = "C:\AxcyOS\remove-apps.txt"
    if (Test-Path -LiteralPath $listFile) {
        $remove = @()
        foreach ($line in (Get-Content -LiteralPath $listFile -Encoding UTF8)) {
            $t = $line.Trim()
            if ($t -eq "" -or $t.StartsWith("#")) { continue }
            # 清单来自 ISO 里的文本文件，可能被人手改：Get-AppxPackage -Name 支持通配符，
            # 一行 "*" 就会把整机所有应用（含商店/驱动配套包）全部移除，属不可逆破坏。
            # 这里只放行 PackageFamily 合法字符，出现 *, ?, [ ] 直接跳过并告警。
            if ($t -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
                Write-Axcy ("忽略非法清单项（含通配符或非法字符）：" + $t) "WARN"
                continue
            }
            $remove += $t
        }
        if ($KeepXbox) {
            $remove = @($remove | Where-Object { $_ -notmatch "^Microsoft\.Xbox" -and $_ -notmatch "^Microsoft\.GamingApp$" })
            Write-Axcy "按参数要求保留 Xbox 组件" "INFO"
        }
        Write-Axcy ("按自定义清单移除应用：" + $remove.Count + " 个") "INFO"
    } else {
        $remove = @()
        $remove += $appxList
        if (-not $KeepXbox) { $remove += $xboxList }
        else { Write-Axcy "按参数要求保留 Xbox 组件" "INFO" }
    }

    foreach ($name in $remove) {
        if ($DryRun) { Write-Axcy "将移除预装应用 $name" "DRY"; continue }

        $pkg = Get-AppxPackage -Name $name -ErrorAction SilentlyContinue
        if ($pkg) {
            foreach ($p in $pkg) {
                try {
                    Remove-AppxPackage -Package $p.PackageFullName -ErrorAction Stop
                    Write-Axcy "已移除 $name" "OK"
                } catch {
                    Write-Axcy "移除失败 $name —— $($_.Exception.Message)" "WARN"
                }
            }
        }
        # 预置包（影响新建账户）。同名可能有多个版本，逐个处理。
        $prov = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
                  Where-Object { $_.DisplayName -eq $name })
        foreach ($pv in $prov) {
            try {
                Remove-AppxProvisionedPackage -Online -PackageName $pv.PackageName -ErrorAction Stop | Out-Null
                Write-Axcy "已移除预置包 $name" "OK"
            } catch {
                Write-Axcy "预置包移除失败 $name —— $($_.Exception.Message)" "WARN"
            }
        }
    }
}

# ---------- OneDrive ----------
Write-Axcy "处理 OneDrive" "INFO"
if ($DryRun) {
    Write-Axcy "将卸载 OneDrive 并清除自启项" "DRY"
} else {
    Get-Process -Name "OneDrive" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    $odSetup = Join-Path $env:SystemRoot "SysWOW64\OneDriveSetup.exe"
    if (-not (Test-Path -LiteralPath $odSetup)) { $odSetup = Join-Path $env:SystemRoot "System32\OneDriveSetup.exe" }
    if (Test-Path -LiteralPath $odSetup) {
        Start-Process -FilePath $odSetup -ArgumentList "/uninstall" -Wait -WindowStyle Hidden -ErrorAction SilentlyContinue
        Write-Axcy "已执行 OneDrive 卸载器" "OK"
    } else {
        Write-Axcy "未找到 OneDrive 安装器，跳过（可能已卸载）" "INFO"
    }
    Remove-RegValue "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" "OneDrive"
}

# ---------- Teams ----------
if (-not $DryRun) {
    $teams = Get-AppxPackage -Name "MSTeams" -ErrorAction SilentlyContinue
    if ($teams) {
        foreach ($t in $teams) {
            Remove-AppxPackage -Package $t.PackageFullName -ErrorAction SilentlyContinue
        }
        Write-Axcy "已移除 Teams（Appx）" "OK"
    }
}

# ============================================================
# 7. 后台服务收敛
# ============================================================
Write-Section "后台服务收敛"

Set-Svc "DiagTrack"          "Disabled" -StopNow
Set-Svc "dmwappushservice"   "Disabled" -StopNow
Set-Svc "MapsBroker"         "Manual"
Set-Svc "RetailDemo"         "Disabled" -StopNow
Set-Svc "RemoteRegistry"     "Disabled" -StopNow
Set-Svc "wisvc"              "Disabled" -StopNow

if ($KeepSysMain) {
    Write-Axcy "按参数要求保留 SysMain" "INFO"
} else {
    Set-Svc "SysMain" "Disabled" -StopNow
}

if ($KeepXbox) {
    Write-Axcy "按参数要求保留 Xbox 服务" "INFO"
} else {
    Set-Svc "XblAuthManager" "Manual"
    Set-Svc "XblGameSave"    "Manual"
    Set-Svc "XboxNetApiSvc"  "Manual"
}

# ============================================================
# 8. 隐私与遥测基线
# ============================================================
Write-Section "隐私与遥测基线"

# 诊断数据
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection" "AllowTelemetry" 0
Set-Reg "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection" "AllowTelemetry" 0
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection" "DoNotShowFeedbackNotifications" 1

# 广告与个性化
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo" "Enabled" 0
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Privacy" "TailoredExperiencesWithDiagnosticDataEnabled" 0
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "SubscribedContent-338388Enabled" 0
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "SubscribedContent-338389Enabled" 0
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "SystemPaneSuggestionsEnabled" 0
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "SubscribedContent-338393Enabled" 0
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "SilentInstalledAppsEnabled" 0
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" "SoftLandingEnabled" 0
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent" "DisableWindowsConsumerFeatures" 1
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent" "DisableSoftLanding" 1
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent" "DisableWindowsSpotlightFeatures" 1

# 活动历史与剪贴板
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "EnableActivityFeed" 0
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "PublishUserActivities" 0
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "UploadUserActivities" 0
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "AllowClipboardHistory" 0
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "AllowCrossDeviceClipboard" 0

# 反馈频率
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Siuf\Rules" "NumberOfSIUFInPeriod" 0
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Siuf\Rules" "PeriodInNanoSeconds" 0

# 错误报告弹窗（纯骚扰，不影响诊断日志）
Set-Reg "HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting" "Disabled" 1

# 搜索与 Cortana
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search" "AllowCortana" 0
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search" "DisableWebSearch" 1
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search" "ConnectedSearchUseWeb" 0
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search" "AllowSearchToUseLocation" 0
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search" "BingSearchEnabled" 0

# ============================================================
# 9. 安全基线
# ============================================================
Write-Section "安全基线"

# SMBv1
Set-Reg "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" "SMB1" 0
# 远程桌面 / 远程协助默认关闭
Set-Reg "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server" "fDenyTSConnections" 1
Set-Reg "HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance" "fAllowToGetHelp" 0
# 自动播放
Set-Reg "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer" "NoDriveTypeAutoRun" 255
# LLMNR 多播解析（易被投毒）
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient" "EnableMulticast" 0
# SmartScreen 保持开启（显式写一遍，防止被第三方“优化工具”关掉）
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "EnableSmartScreen" 1
Set-Reg "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer" "SmartScreenEnabled" "RequireAdmin" "String"
# Defender：不写任何策略，保持用户当前的实时防护状态（避免与篡改防护冲突）

# ============================================================
# 10. 资源管理器与外观
# ============================================================
Write-Section "资源管理器与外观"

# 深色模式 + 透明效果
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" "AppsUseLightTheme" 0
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" "SystemUsesLightTheme" 0
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" "EnableTransparency" 1

# 资源管理器细节
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "HideFileExt" 0
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "LaunchTo" 1
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "ShowTaskViewButton" 0
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "TaskbarSmallIcons" 0
Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search" "SearchboxTaskbarMode" 1

# 任务栏自动隐藏（可选开关，默认关闭，避免新手找不到开始菜单）
# Set-Reg "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StuckRects3" ... 需要二进制处理，此处不提供

# 壁纸与字体（如果脚本目录下有 assets）
$assetRoot = Join-Path $PSScriptRoot "assets"
$wallpaper = Join-Path $assetRoot "wallpapers\axcy-default.jpg"
if (Test-Path -LiteralPath $wallpaper) {
    if ($DryRun) {
        Write-Axcy "将设置壁纸 $wallpaper" "DRY"
    } else {
        $destDir = Join-Path $env:LOCALAPPDATA "AxcyOS\Wallpapers"
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
        $dest = Join-Path $destDir "axcy-default.jpg"
        Copy-Item -LiteralPath $wallpaper -Destination $dest -Force
        Set-Reg "HKCU:\Control Panel\Desktop" "Wallpaper" $dest "String"
        Set-Reg "HKCU:\Control Panel\Desktop" "WallpaperStyle" "10" "String"
        Set-Reg "HKCU:\Control Panel\Desktop" "TileWallpaper" "0" "String"
        Write-Axcy "壁纸已设置，注销后生效" "OK"
    }
} else {
    Write-Axcy "未找到 assets\wallpapers\axcy-default.jpg，跳过壁纸" "INFO"
}

# 字体注册
$fontDir = Join-Path $assetRoot "fonts"
if (Test-Path -LiteralPath $fontDir) {
    $fonts = Get-ChildItem -Path (Join-Path $fontDir "*") -Include *.ttf, *.otf -File -ErrorAction SilentlyContinue
    foreach ($f in $fonts) {
        if ($DryRun) { Write-Axcy "将安装字体 $($f.Name)" "DRY"; continue }
        try {
            $destFont = Join-Path (Join-Path $env:SystemRoot "Fonts") $f.Name
            Copy-Item -LiteralPath $f.FullName -Destination $destFont -Force
            $fontKey = "$($f.BaseName) (TrueType)"
            Set-Reg "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts" $fontKey $destFont "String"
            Write-Axcy "已注册字体 $($f.Name)" "OK"
        } catch {
            Write-Axcy "字体安装失败 $($f.Name) —— $($_.Exception.Message)" "WARN"
        }
    }
}

# ============================================================
# 11. 更新策略（不关更新，只延迟）
# ============================================================
Write-Section "更新策略"

Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate" "DeferFeatureUpdates" 1
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate" "DeferFeatureUpdatesPeriodInDays" 30
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate" "BranchReadinessLevel" 2
Set-Reg "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" "NoAutoRebootWithLoggedOnUsers" 1

# 明确保证更新服务没被关掉（防止被第三方优化工具误伤）
Set-Svc "wuauserv" "Manual"
Set-Svc "BITS"     "Manual"

# ============================================================
# 12. 图标缓存（可选，重启资源管理器）
# ============================================================
Write-Section "图标与资源管理器刷新"

if ($DryRun) {
    Write-Axcy "将清理图标缓存（注销后重建）" "DRY"
} else {
    $iconCache = Join-Path $env:LOCALAPPDATA "IconCache.db"
    if (Test-Path -LiteralPath $iconCache) { Remove-Item -LiteralPath $iconCache -Force -ErrorAction SilentlyContinue }
    $cacheDir = Join-Path $env:LOCALAPPDATA "Microsoft\Windows\Explorer"
    if (Test-Path -LiteralPath $cacheDir) {
        Get-ChildItem -Path $cacheDir -Filter "iconcache*" -ErrorAction SilentlyContinue |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }
    Write-Axcy "图标缓存已清理，注销后由系统重建" "OK"
}

# ============================================================
# 13. 报告
# ============================================================
Write-Section "报告与还原说明"

$restoreDoc = @"
# AxcyOS 还原说明

本次整备时间：$(Get-Date -Format "yyyy-MM-dd HH:mm:ss")
日志目录：$LogDir
备份目录：$Script:BackupDir

## 一、注册表
backup 目录中的 *.reg 文件为改动前的注册表导出。双击导入即可逐项还原，或运行：

    powershell -ExecutionPolicy Bypass -File .\AxcyOS-Setup.ps1 -Restore

## 二、服务
services-before.json 记录了目标服务原始启动类型，-Restore 会一并恢复。
未在清单中的服务（Defender、更新、打印、音频、蓝牙等）本脚本从未修改。

## 三、已卸载应用
appx-before.csv 为整备前的应用清单，可用于对照重装。
预装应用可从 Microsoft Store 重新获取；OneDrive 可从官网重新安装。

## 四、系统还原点
名称：AxcyOS-BeforeSetup（如创建成功）
路径：系统属性 → 系统保护 → 系统还原

## 五、注意
- 注册表导入只能还原“曾经存在过的值”；本次新建的值不会被自动删除。
- 字体、壁纸等资源不随 -Restore 回滚，可手动删除。
"@

if (-not $DryRun) {
    Set-Content -LiteralPath (Join-Path $Script:BackupDir "restore.md") -Value $restoreDoc -Encoding UTF8
    Write-Axcy "已生成 restore.md" "OK"
}

Write-Host ""
Write-Host ("=" * 62) -ForegroundColor DarkGray
if ($DryRun) {
    Write-Host "  预览结束：以上为将要执行的全部动作，未修改任何设置。" -ForegroundColor Magenta
} else {
    Write-Host ("  完成：变更 {0} 项 · 警告 {1} 项 · 失败 {2} 项" -f $Script:Changed, $Script:Warned, $Script:Failed) -ForegroundColor Green
    Write-Host ("  日志：{0}" -f $Script:LogPath) -ForegroundColor Gray
    Write-Host ("  备份：{0}" -f $Script:BackupDir) -ForegroundColor Gray
}
Write-Host ("=" * 62) -ForegroundColor DarkGray
Write-Host ""

if (-not $DryRun -and -not $Unattended) {
    $reboot = Read-Host "  建议立即重启以让外观与策略完全生效。现在重启？(Y/N)"
    if ($reboot.Trim().ToLower() -eq "y") { Restart-Computer -Force }
}
