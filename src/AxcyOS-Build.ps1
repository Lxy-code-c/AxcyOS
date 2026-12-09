# AxcyOS-Build.ps1  --  Window 2: turn one or more Windows ISOs into AxcyOS ISOs
#
# ASCII-only source on purpose: parses correctly whatever the code page / BOM state.
# Chinese text only comes from data files (AxcyOS-Apps.txt), read explicitly as UTF-8.
#
# What it supports
#   - Any Windows ISO you can obtain: Win7 SP1, Win8.1, Win10 22H2, Win11 26H2 ...
#   - x86 / x64 / ARM64: the architecture is read from install.wim and the answer
#     file is generated for that architecture.
#   - One or many ISOs in a single run: each input ISO produces its own output ISO.
#   - Optional app list: pick which preinstalled apps to remove by number.
#
# Two modes
#   full   : Win10+  -> payload injected into every edition + first-logon automation
#   repack : Win7/8  -> ISO repacked untouched (the payload needs PowerShell 5.1,
#                       Win7 only ships 2.0, so nothing is injected)
#
# Usage
#   powershell -ExecutionPolicy Bypass -File .\AxcyOS-Build.ps1
#   ... -Iso "E:\AxcyOS\source\a.iso","E:\AxcyOS\source\b.iso"
#   ... -AppsPick "1,3,5-8"          (numbers from AxcyOS-Apps.txt)
#   ... -AppsPick "all" / "default" / "none"
#   ... -Out "E:\AxcyOS\AxcyOS.iso"  (single-ISO runs only)

[CmdletBinding()]
param(
    [string[]]$Iso = @(),
    [string]$Out = "",
    [string]$Work = "",
    [string]$Apps = "",
    [string]$AppsPick = "",
    [string]$Oscdimg = "",
    [switch]$NoDownload,
    [switch]$Clean,
    [switch]$All,
    [switch]$NoPrompt
)

$ErrorActionPreference = "Stop"
$ProgressPreference    = "SilentlyContinue"

try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$Script:Stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$Script:LogFile = $null
$Script:Oscdimg = $null
$Script:Version = "1.1.0"
$verFile = Join-Path (Split-Path $PSScriptRoot -Parent) "VERSION"
if (Test-Path -LiteralPath $verFile) {
    try {
        $vt = ((Get-Content -LiteralPath $verFile -Raw) -replace "\s", "")
        if ($vt -match "^\d+(\.\d+)*$") { $Script:Version = $vt }
    } catch { }
}

function Say {
    param([string]$Text, [string]$Kind = "info")
    $c = switch ($Kind) {
        "ok"    { "Green" }
        "warn"  { "Yellow" }
        "err"   { "Red" }
        default { "Gray" }
    }
    Write-Host $Text -ForegroundColor $c
    if ($Script:LogFile) {
        try { Add-Content -LiteralPath $Script:LogFile -Value ("[{0}] {1}" -f (Get-Date -Format "HH:mm:ss"), $Text) -Encoding UTF8 } catch { }
    }
}

function Step {
    param([int]$No, [string]$Title)
    Write-Host ""
    Write-Host ("-" * 64) -ForegroundColor DarkGray
    Write-Host ("  Step {0}. {1}" -f $No, $Title) -ForegroundColor White
    Write-Host ("-" * 64) -ForegroundColor DarkGray
}

function Fail {
    param([string]$Message, [string]$Hint = "")
    Say ""
    Say ("  [X] " + $Message) "err"
    if ($Hint) { Say ("      " + $Hint) "warn" }
    Say ""
    exit 1
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-BigFiles {
    param([string]$Path)
    try {
        $root = [IO.Path]::GetPathRoot($Path)
        if (-not $root) { return $true }
        $letter = $root.Substring(0, 1)
        if ($letter -notmatch "^[A-Za-z]$") { return $true }
        $v = Get-Volume -DriveLetter $letter -ErrorAction Stop
        if ("$($v.FileSystemType)" -match "^(FAT|FAT32)$") { return $false }
    } catch { }
    return $true
}

function Get-FreeGB {
    param([string]$Path)
    try {
        $q = [string](Split-Path $Path -Qualifier)
        if (-not $q) { return $null }
        $d = Get-PSDrive -Name $q.TrimEnd(":") -ErrorAction Stop
        return [math]::Round($d.Free / 1GB, 1)
    } catch { return $null }
}

function Get-OemCodePage {
    try {
        $cp = (Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage" -Name OEMCP -ErrorAction Stop).OEMCP
        if ($cp) { return [int]$cp }
    } catch { }
    return 437
}

function Invoke-NativeText {
    param([string]$Exe, [string[]]$Arguments)
    $tmpOut = Join-Path $env:TEMP ("axcy-" + [guid]::NewGuid().ToString("N") + ".out.txt")
    $tmpErr = $tmpOut + ".err.txt"
    $text = ""
    try {
        $p = Start-Process -FilePath $Exe -ArgumentList $Arguments -Wait -PassThru -WindowStyle Hidden `
             -RedirectStandardOutput $tmpOut -RedirectStandardError $tmpErr -ErrorAction Stop
        $bytes = [IO.File]::ReadAllBytes($tmpOut)
        $enc = [Text.Encoding]::GetEncoding((Get-OemCodePage))
        $text = $enc.GetString($bytes)
        if ($text.Length -eq 0 -and (Test-Path -LiteralPath $tmpErr)) {
            $text = $enc.GetString([IO.File]::ReadAllBytes($tmpErr))
        }
    } catch { }
    finally {
        Remove-Item -LiteralPath $tmpOut -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tmpErr -Force -ErrorAction SilentlyContinue
    }
    return $text
}

function Get-WimMeta {
    param([string]$WimFile)
    $meta = @{ Indexes = @(1); Arch = "x64"; Build = 0; Major = 10 }
    $raw = ""
    try { $raw = (Invoke-NativeText "dism.exe" @("/Get-WimInfo", "/WimFile:`"$WimFile`"")) } catch { }
    if (-not $raw) { return $meta }

    # Chinese DISM labels, built from code points so this file stays pure ASCII.
    $cnIndex  = [char]0x7D22 + [char]0x5F15
    $cnArch   = [char]0x4F53 + [char]0x7CFB + [char]0x7ED3 + [char]0x6784
    $cnImgVer = [char]0x6620 + [char]0x50CF + [char]0x7248 + [char]0x672C
    $cnVer    = [char]0x7248 + [char]0x672C

    $idx = @()
    foreach ($m in [regex]::Matches($raw, "(?:Index|$cnIndex)\s*[:\uff1a]\s*(\d+)")) { $idx += [int]$m.Groups[1].Value }
    if ($idx.Count -gt 0) { $meta.Indexes = @($idx | Sort-Object -Unique) }

    $am = [regex]::Match($raw, "(?i)(?:Architecture|$cnArch)\s*[:\uff1a]\s*(x64|x86|arm64)\b")
    if (-not $am.Success) { $am = [regex]::Match($raw, "(?i)\b(arm64|x64|x86)\b") }
    if ($am.Success) { $meta.Arch = $am.Groups[1].Value.ToLower() }

    $vm = [regex]::Match($raw, "(?i)(?:Image Version|$cnImgVer)\s*[:\uff1a]\s*(\d+)\.(\d+)\.(\d+)")
    if (-not $vm.Success) { $vm = [regex]::Match($raw, "(?i)(?:Version|$cnVer)\s*[:\uff1a]\s*(\d+)\.(\d+)\.(\d+)") }
    if (-not $vm.Success) { $vm = [regex]::Match($raw, "\b(\d{1,2})\.(\d{1,2})\.(\d{1,5})\b") }
    if ($vm.Success) {
        $meta.Major = [int]$vm.Groups[1].Value
        $meta.Build = [int]$vm.Groups[3].Value
    }
    return $meta
}

function ConvertTo-SafeName {
    param([string]$Name)
    $s = $Name -replace '[\\/:*?"<>|]', "_"
    $s = $s.Trim().TrimEnd(".")
    if ($s -eq "") { $s = "iso" }
    if ($s -match "^(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$") { $s = $s + "_iso" }
    if ($s.Length -gt 60) { $s = $s.Substring(0, 60) }
    return $s
}

function Get-ShortPath {
    # 8.3 form of a path. oscdimg's -bootdata values are quote-delimited inside
    # one command-line token; a space there breaks the token, a short path
    # cannot contain one. Falls back to the original path (NTFS without 8.3 is
    # fine as long as the path has no spaces).
    param([string]$Path)
    if (-not $Path) { return $Path }
    try {
        $fso = New-Object -ComObject Scripting.FileSystemObject
        try { $f = $fso.GetFile($Path) } catch { $f = $fso.GetFolder($Path) }
        $sp = "$($f.ShortPath)"
        if ($sp -and $sp.Length -gt 0) { return $sp }
    } catch { }
    return $Path
}

function Test-MicrosoftSigned {
    # Anything we download and then execute has to carry a valid Microsoft
    # signature; otherwise a hijacked mirror could hand us an arbitrary exe.
    param([string]$Path, [string]$What = "installer")
    try {
        $sig = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
        if ("$($sig.Status)" -ne "Valid") {
            Say ("  [X] " + $What + ": signature status is " + $sig.Status + ".") "err"
            return $false
        }
        $subj = "$($sig.SignerCertificate.Subject)"
        # 必须按 DN 里的完整字段比对：原来的 -notmatch "O=Microsoft Corporation" 是子串匹配，
        # 一个主题写成 "O=Microsoft Corporation Test" / "O=Microsoft CorporationX" 的证书
        # 同样能过。这里要求 O 字段前后是逗号或字符串边界。
        if ($subj -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') {
            Say ("  [X] " + $What + ": signed by an unexpected publisher: " + $subj) "err"
            return $false
        }
        Say ("  " + $What + ": signature verified (Microsoft Corporation).") "ok"
        return $true
    } catch {
        Say ("  [X] " + $What + ": signature could not be checked - " + $_.Exception.Message) "err"
        return $false
    }
}

function Get-AppCatalog {
    param([string]$Path)
    $list = @()
    if (-not (Test-Path -LiteralPath $Path)) { return $list }
    $lines = Get-Content -LiteralPath $Path -Encoding UTF8
    foreach ($line in $lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line.TrimStart().StartsWith("#")) { continue }
        $parts = $line.Split("|")
        if ($parts.Count -lt 3) { continue }
        $dflt = $false
        if ($parts.Count -ge 5) { $dflt = ($parts[4].Trim().ToLower() -eq "d") }
        $cn = ""
        if ($parts.Count -ge 4) { $cn = $parts[3].Trim() }
        $list += [pscustomobject]@{
            No      = $parts[0].Trim()
            Id      = $parts[1].Trim()
            Label   = $parts[2].Trim()
            CnLabel = $cn
            Default = $dflt
        }
    }
    return $list
}

function Resolve-AppPick {
    param([object[]]$Catalog, [string]$Pick)
    $ids = @()
    $p = "$Pick".Trim()
    $pl = $p.ToLower()
    if ($p -eq "" -or $pl -eq "default") {
        foreach ($a in $Catalog) { if ($a.Default) { $ids += $a.Id } }
        return @($ids)
    }
    if ($pl -eq "none" -or $pl -eq "keep") { return @() }
    if ($pl -eq "all") {
        foreach ($a in $Catalog) { $ids += $a.Id }
        return @($ids)
    }

    # Accept ";" and full-width / ideographic commas as separators too.
    $norm = $p -replace "[;\u003B\uFF1B\u3001\uFF0C]", ","
    $unmatched = @()
    foreach ($token in $norm.Split(",")) {
        $t = $token.Trim()
        if ($t -eq "") { continue }
        $hit = $false
        if ($t -match "^(\d+)\s*-\s*(\d+)$") {
            $from = [int]$Matches[1]; $to = [int]$Matches[2]
            if ($from -gt $to) { $x = $from; $from = $to; $to = $x }
            if ($to - $from -gt 200) { $to = $from + 200 }
            foreach ($n in ($from..$to)) {
                foreach ($a in $Catalog) {
                    $no = 0
                    if ([int]::TryParse("$($a.No)", [ref]$no) -and $no -eq $n) { $ids += $a.Id; $hit = $true }
                }
            }
        } elseif ($t -match "^\d+$") {
            $n = [int]$t
            foreach ($a in $Catalog) {
                $no = 0
                if ([int]::TryParse("$($a.No)", [ref]$no) -and $no -eq $n) { $ids += $a.Id; $hit = $true }
            }
        } elseif ($t -match "^\*") {
            $kw = $t.Substring(1).Trim()
            foreach ($a in $Catalog) {
                if ($a.Id -like "*$kw*" -or $a.Label -like "*$kw*") { $ids += $a.Id; $hit = $true }
            }
        } else {
            foreach ($a in $Catalog) {
                if ($a.Id -eq $t -or $a.Label -eq $t) { $ids += $a.Id; $hit = $true }
            }
        }
        if (-not $hit) { $unmatched += $t }
    }
    $out = @($ids | Select-Object -Unique)
    if ($unmatched.Count -gt 0) {
        Write-Warning ("These picks matched nothing and were skipped: " + ($unmatched -join ", "))
    }
    if ($out.Count -eq 0) {
        Write-Warning "The pick removed no app. Use numbers from the list, or all / default / none."
    }
    return $out
}

function Find-Oscdimg {
    if ($Oscdimg -and (Test-Path -LiteralPath $Oscdimg)) { return $Oscdimg }
    $cmd = Get-Command "oscdimg.exe" -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $roots = @()
    if ($env:ProgramFiles) { $roots += Join-Path $env:ProgramFiles "Windows Kits\10\Assessment and Deployment Kit\Deployment Tools" }
    if (${env:ProgramFiles(x86)}) { $roots += Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\Assessment and Deployment Kit\Deployment Tools" }
    if ($env:ProgramFiles) { $roots += Join-Path $env:ProgramFiles "Windows Kits\8.1\Assessment and Deployment Kit\Deployment Tools" }
    if (${env:ProgramFiles(x86)}) { $roots += Join-Path ${env:ProgramFiles(x86)} "Windows Kits\8.1\Assessment and Deployment Kit\Deployment Tools" }
    foreach ($r in $roots) {
        if (Test-Path -LiteralPath $r) {
            $hit = Get-ChildItem -LiteralPath $r -Filter "oscdimg.exe" -Recurse -File -ErrorAction SilentlyContinue |
                   Where-Object { $_.FullName -match "amd64|x86" } | Select-Object -First 1
            if ($hit) { return $hit.FullName }
        }
    }
    return $null
}

function Get-OscdimgReady {
    param([string]$Found)
    if ($Found) { return $Found }
    Say "  oscdimg.exe not found (it ships with the Microsoft ADK)." "warn"
    Say "  It is the only external tool needed to build a bootable ISO." "info"

    $install = $false
    if (-not $NoDownload) {
        if ($NoPrompt) { $install = $true }
        else {
            $ans = Read-Host "  Download and install Microsoft ADK Deployment Tools now? (~1.5 GB) (Y/N)"
            if ($ans -match "^[Yy]") { $install = $true }
        }
    }
    if (-not $install) { return $null }

    $winget = Get-Command "winget.exe" -ErrorAction SilentlyContinue
    if ($winget) {
        Say "  Installing Microsoft.WindowsADK via winget (first run is slow) ..." "info"
        try { & winget.exe install --id Microsoft.WindowsADK -e --silent --accept-package-agreements --accept-source-agreements | Out-Host }
        catch { Say ("  winget failed: " + $_.Exception.Message) "warn" }
    }
    $found = Find-Oscdimg
    if ($found) { return $found }

    $adkUrl = "https://download.microsoft.com/download/615540bc-be0b-433a-b91b-1f2b0642bb24/adk/adksetup.exe"
    $adkExe = Join-Path $env:TEMP "adksetup.exe"
    Say "  Downloading the ADK installer ..." "info"
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $adkUrl -OutFile $adkExe -UseBasicParsing -TimeoutSec 300
        $adkLen = (Get-Item -LiteralPath $adkExe).Length
        if ($adkLen -lt 1MB) { throw ("the download looks truncated (" + $adkLen + " bytes).") }
        $adkHash = (Get-FileHash -LiteralPath $adkExe -Algorithm SHA256).Hash
        Say ("  adksetup.exe  " + $adkHash) "gray"
        if (-not (Test-MicrosoftSigned -Path $adkExe -What "adksetup.exe")) {
            Remove-Item -LiteralPath $adkExe -Force -ErrorAction SilentlyContinue
            Say "  Refusing to run an unsigned installer. Install the ADK by hand instead." "err"
            return $null
        }
        Say "  Installing Deployment Tools silently ..." "info"
        Start-Process -FilePath $adkExe -ArgumentList "/quiet /norestart /ceip off /features OptionId.DeploymentTools" -Wait
    } catch { Say ("  Automatic install failed: " + $_.Exception.Message) "warn" }
    finally { Remove-Item -LiteralPath $adkExe -Force -ErrorAction SilentlyContinue }
    return (Find-Oscdimg)
}

function Write-Payload {
    param([string]$PayloadDir, [string[]]$AppIds, [string]$SetupScript, [string]$Here)
    $null = New-Item -ItemType Directory -Path $PayloadDir -Force
    Copy-Item -LiteralPath $SetupScript -Destination $PayloadDir -Force

    $lines = @("# AxcyOS remove-apps list, generated by AxcyOS-Build.ps1")
    foreach ($id in $AppIds) { $lines += $id }
    Set-Content -LiteralPath (Join-Path $PayloadDir "remove-apps.txt") -Value $lines -Encoding ASCII

    $assets = Join-Path $Here "assets"
    if (Test-Path -LiteralPath $assets) { Copy-Item -LiteralPath $assets -Destination $PayloadDir -Recurse -Force }
}

function Invoke-BuildOne {
    param(
        [string]$IsoPath,
        [string]$OutPath,
        [string]$WorkRoot,
        [object]$AppsInfo
    )

    $IsoDir   = Join-Path $WorkRoot "iso"
    $MountDir = Join-Path $WorkRoot "mount"
    $Marker   = Join-Path $WorkRoot "meta.txt"
    $DoneMark = Join-Path $IsoDir ".axcy-prepared"

    Step 1 "Source"
    Say ("  Source ISO  : " + $IsoPath) "ok"
    Say ("  Output ISO  : " + $OutPath) "ok"

    if ($Clean) {
        Say "  Cleaning this work folder ..." "warn"
        & dism.exe /Cleanup-Wim 2>$null | Out-Null
        if (Test-Path -LiteralPath $IsoDir)   { Remove-Item -LiteralPath $IsoDir   -Recurse -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $MountDir) { Remove-Item -LiteralPath $MountDir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    $mode = "full"
    $meta = @{ Indexes = @(1); Arch = "x64"; Build = 0; Major = 10 }
    $needPrep   = $true                      # copy the ISO + read the image
    $reInject   = $false                     # work folder exists, but the app list changed
    $markerApps = ""
    $wantApps   = (@(@($AppsInfo.Remove) | Sort-Object) -join ",")

    if (Test-Path -LiteralPath $DoneMark) {
        if (Test-Path -LiteralPath $Marker) {
            foreach ($l in (Get-Content -LiteralPath $Marker)) {
                if ($l -match "^arch=(.+)$")  { $meta.Arch  = $Matches[1] }
                if ($l -match "^build=(\d+)$") { $meta.Build = [int]$Matches[1] }
                if ($l -match "^major=(\d+)$") { $meta.Major = [int]$Matches[1] }
                if ($l -match "^apps=(.*)$")   { $markerApps = (@($Matches[1].Split(",") | Where-Object { $_ } | Sort-Object) -join ",") }
                if ($l -match "^indexes=(.*)$") {
                    $hits = $Matches[1].Split(",") | Where-Object { $_ }
                    if ($hits) { $meta.Indexes = @($hits | ForEach-Object { [int]$_ }) }
                }
            }
        }
        if ($meta.Build -gt 0 -and ($meta.Major -lt 10 -or $meta.Build -lt 10240)) { $mode = "repack" }

        $wimHere = Join-Path $IsoDir "sources\install.wim"
        if (-not (Test-Path -LiteralPath $wimHere)) {
            Say "  Work folder is marked prepared but install.wim is gone; starting over." "warn"
            Remove-Item -LiteralPath $DoneMark -Force -ErrorAction SilentlyContinue
        } elseif (-not (Test-Path -LiteralPath $Marker)) {
            Say "  Work folder marker is missing its metadata; starting over from the source ISO." "warn"
            Remove-Item -LiteralPath $DoneMark -Force -ErrorAction SilentlyContinue
        } elseif ($markerApps -ne $wantApps -and $mode -eq "full") {
            Say "  The app list changed since this ISO was prepared; re-injecting the payload." "warn"
            Remove-Item -LiteralPath $DoneMark -Force -ErrorAction SilentlyContinue
            $needPrep = $false
            if ($mode -eq "full") { $reInject = $true }
        } else {
            $needPrep = $false
            Say "  Already prepared; skipping copy and injection (use -Clean to redo)." "ok"
        }
    }

    if ($needPrep) {
        Step 2 "Mount the ISO and copy its contents"
        $mounted = $false
        try {
            try { Dismount-DiskImage -ImagePath $IsoPath -ErrorAction Stop | Out-Null } catch { }

            $null = Mount-DiskImage -ImagePath $IsoPath -ErrorAction Stop
            $mounted = $true

            $vol = $null
            for ($t = 0; $t -lt 10; $t++) {
                Start-Sleep -Milliseconds 700
                $vol = Get-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue
                if ($vol -and $vol.DriveLetter) { break }
            }
            if (-not $vol -or -not $vol.DriveLetter) { throw "No drive letter was assigned to the ISO (already open in Explorer?)." }

            $isoRoot = "$($vol.DriveLetter):\."
            $wimSrc = Join-Path $isoRoot "sources\install.wim"
            $esdSrc = Join-Path $isoRoot "sources\install.esd"
            if (-not (Test-Path -LiteralPath $wimSrc) -and -not (Test-Path -LiteralPath $esdSrc)) {
                throw "Not a Windows installation ISO (sources\install.wim and install.esd are both missing)."
            }

            if (Test-Path -LiteralPath (Join-Path $IsoDir "sources")) {
                Say "  Overwriting the previous work folder ..." "warn"
                Remove-Item -LiteralPath $IsoDir -Recurse -Force -ErrorAction SilentlyContinue
            }
            $null = New-Item -ItemType Directory -Path $IsoDir -Force

            Say "  Copying ISO contents (~5 GB, please wait) ..." "info"
            $rc = Start-Process -FilePath "robocopy.exe" `
                 -ArgumentList @("`"$isoRoot`"", "`"$IsoDir`"", "/E", "/NFL", "/NDL", "/NJH", "/NJS", "/NP") `
                 -Wait -PassThru -WindowStyle Hidden
            if ($rc.ExitCode -ge 8) { throw ("Copy failed (robocopy exit code " + $rc.ExitCode + ").") }
            Say "  Copy done." "ok"

            $copiedWim = Join-Path $IsoDir "sources\install.wim"
            if (Test-Path -LiteralPath $copiedWim) { & attrib.exe -R "$copiedWim" 2>$null | Out-Null }

            $imgWim = Join-Path $IsoDir "sources\install.wim"
            $imgEsd = Join-Path $IsoDir "sources\install.esd"
            if (-not (Test-Path -LiteralPath $imgWim) -and (Test-Path -LiteralPath $imgEsd)) {
                $esdMeta = Get-WimMeta $imgEsd
                Say ("  install.esd with {0} edition(s); converting to install.wim (slow) ..." -f $esdMeta.Indexes.Count) "warn"
                foreach ($idx in $esdMeta.Indexes) {
                    $p = Start-Process -FilePath "dism.exe" -ArgumentList @(
                        "/Export-Image",
                        "/SourceImageFile:`"$imgEsd`"",
                        "/SourceIndex:$idx",
                        "/DestinationImageFile:`"$imgWim`"",
                        "/Compress:max"
                    ) -Wait -PassThru -WindowStyle Hidden
                    if ($p.ExitCode -ne 0) { throw ("install.esd export failed on index $idx (dism exit code " + $p.ExitCode + ").") }
                    Say ("    exported edition $idx") "gray"
                }
                if (-not (Test-Path -LiteralPath $imgWim)) { throw "install.wim was not produced." }
                Remove-Item -LiteralPath $imgEsd -Force -ErrorAction SilentlyContinue
                Say "  install.wim created." "ok"
            }

            $meta = Get-WimMeta $imgWim
            if ($meta.Build -eq 0 -and (Test-Path -LiteralPath $imgEsd)) { $meta = Get-WimMeta $imgEsd }
            if ($meta.Build -eq 0) {
                throw "dism could not read the image version from install.wim. The ISO may be damaged, or the file is still in use."
            }
            if ($meta.Build -gt 0 -and ($meta.Major -lt 10 -or $meta.Build -lt 10240)) { $mode = "repack" }

            $metaOut = @(("build=" + $meta.Build), ("major=" + $meta.Major), ("arch=" + $meta.Arch), ("indexes=" + ($meta.Indexes -join ",")))
            Set-Content -LiteralPath $Marker -Value $metaOut -Encoding ASCII

            Say ("  Image: build {0}, arch {1}, {2} edition(s)" -f $meta.Build, $meta.Arch, $meta.Indexes.Count) "gray"
            if ($meta.Build -ge 22000) {
                Say "  WARNING: this is a Windows 11 image. The payload stops itself on Win11." "warn"
                Say "  The ISO builds, but no debloat is applied. Use Win10 for the full result." "warn"
            }
            if ($mode -eq "repack") {
                Say "  This image predates Windows 10 (build below 10240)." "warn"
                Say "  Repack-only: the ISO is rebuilt untouched, no payload, no first-logon run." "warn"
                Say "  Reason: the payload needs PowerShell 5.1; those systems ship 2.0." "warn"
            }
        } catch {
            throw $_.Exception.Message
        } finally {
            if ($mounted) { try { Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null } catch { } }
        }
    }

    if ($mode -eq "full" -and ($needPrep -or $reInject)) {
        Step 3 "Inject the AxcyOS payload into install.wim"

        $wim = Join-Path $IsoDir "sources\install.wim"
        if (-not (Test-Path -LiteralPath $wim)) { throw "install.wim missing after the copy step." }

        try {
            $bytes = [IO.File]::ReadAllBytes($AppsInfo.SetupScript)
            $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
            if (-not $hasBom) {
                $txt = [IO.File]::ReadAllText($AppsInfo.SetupScript, (New-Object Text.UTF8Encoding($false)))
                [IO.File]::WriteAllText($AppsInfo.SetupScript, $txt, (New-Object Text.UTF8Encoding($true)))
                Say "  Added a UTF-8 BOM to AxcyOS-Setup.ps1 (encoding safety)." "warn"
            }
        } catch { Say ("  Could not normalise the Setup script encoding: " + $_.Exception.Message) "warn" }

        $indexes = @($meta.Indexes)
        Say ("  Payload goes into all {0} edition(s): {1}" -f $indexes.Count, ($indexes -join ", ")) "info"
        Say ("  Apps to remove: {0}" -f $AppsInfo.RemoveCount) "info"

        foreach ($idx in $indexes) {
            if (Test-Path -LiteralPath $MountDir) {
                Say "  Cleaning the leftover mount point ..." "warn"
                & dism.exe /Cleanup-Wim 2>$null | Out-Null
                Remove-Item -LiteralPath $MountDir -Recurse -Force -ErrorAction SilentlyContinue
            }
            $null = New-Item -ItemType Directory -Path $MountDir -Force

            Say ("  Mounting image {0} of {1} ..." -f $idx, $indexes.Count) "info"
            & dism.exe /Mount-Wim /WimFile:"$wim" /Index:$idx /MountDir:"$MountDir" | Out-Null
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $MountDir "Windows\System32"))) {
                & dism.exe /Cleanup-Wim 2>$null | Out-Null
                throw ("Failed to mount image index " + $idx + ".")
            }

            $ok = $false
            try {
                Write-Payload -PayloadDir (Join-Path $MountDir "AxcyOS") -AppIds $AppsInfo.Remove -SetupScript $AppsInfo.SetupScript -Here $AppsInfo.Here
                Say ("  Applying changes to edition {0} ..." -f $idx) "info"
                & dism.exe /Unmount-Wim /MountDir:"$MountDir" /Commit | Out-Null
                if ($LASTEXITCODE -ne 0) { throw ("Commit failed on index " + $idx + " (dism exit code " + $LASTEXITCODE + ").") }
                $ok = $true
                Say ("  Edition {0}: payload committed." -f $idx) "ok"
            } catch {
                if (-not $ok) {
                    Say "  Discarding this mount so the next run starts clean ..." "warn"
                    & dism.exe /Unmount-Wim /MountDir:"$MountDir" /Discard 2>$null | Out-Null
                    & dism.exe /Cleanup-Wim 2>$null | Out-Null
                }
                throw $_.Exception.Message
            } finally {
                if ($ok) { Remove-Item -LiteralPath $MountDir -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        Step 4 "Write autounattend.xml"

        $archTag = "amd64"
        if ($meta.Arch -eq "x86") { $archTag = "x86" }
        elseif ($meta.Arch -eq "arm64") { $archTag = "arm64" }
        Say ("  Answer-file architecture: {0}" -f $archTag) "gray"

        $autoUnattend = Join-Path $IsoDir "autounattend.xml"
        $xml = @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="$archTag" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <FirstLogonCommands>
        <SynchronousCommand wcm:action="add">
          <Order>1</Order>
          <CommandLine>powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Normal -File C:\AxcyOS\AxcyOS-Setup.ps1 -Unattended</CommandLine>
          <Description>AxcyOS first-boot setup</Description>
          <RequiresUserInput>false</RequiresUserInput>
        </SynchronousCommand>
      </FirstLogonCommands>
    </component>
  </settings>
</unattend>
"@
        # a here-string starts with a newline; the XML declaration must be the first node
        $xml = $xml.TrimStart("`r", "`n")
        Set-Content -LiteralPath $autoUnattend -Value $xml -Encoding UTF8
        Say "  autounattend.xml written." "ok"

        $markerLines = @()
        if (Test-Path -LiteralPath $Marker) {
            $markerLines = @(Get-Content -LiteralPath $Marker | Where-Object { $_ -notmatch "^apps=" })
        }
        $markerLines += ("apps=" + $wantApps)
        Set-Content -LiteralPath $Marker -Value $markerLines -Encoding ASCII
        Set-Content -LiteralPath $DoneMark -Value ("prepared " + (Get-Date -Format s)) -Encoding ASCII
    } elseif ($mode -eq "repack" -and $needPrep) {
        Step 3 "Repack only (no payload for this Windows version)"
        Set-Content -LiteralPath $DoneMark -Value ("repacked " + (Get-Date -Format s)) -Encoding ASCII
    }

    Step 5 "Pack the ISO"

    $already = $false
    if ((-not $needPrep) -and (-not $reInject) -and (-not $Clean) -and (Test-Path -LiteralPath $OutPath)) {
        $already = $true
    }
    if ($already) {
        $old = Get-Item -LiteralPath $OutPath
        $sizeGB = [math]::Round($old.Length / 1GB, 2)
        $hash = ""
        $hashFileProbe = "$OutPath.sha256.txt"
        if (Test-Path -LiteralPath $hashFileProbe) {
            $hash = ((Get-Content -LiteralPath $hashFileProbe -Raw) -split " ")[0]
        }
        if ($hash -eq "") { $hash = (Get-FileHash -LiteralPath $OutPath -Algorithm SHA256).Hash }
        Say ("  This ISO was already built: " + (Split-Path $OutPath -Leaf) + "  (" + $sizeGB + " GB)") "ok"
        Say "  Nothing changed, so packing is skipped. Use -Clean to force a rebuild." "gray"
        $Script:LastResult = [pscustomobject]@{
            Iso = $IsoPath; Out = $OutPath; SizeGB = $sizeGB; Sha256 = $hash
            Build = $meta.Build; Arch = $meta.Arch; Mode = $mode
        }
        return
    }

    $etfsboot = Join-Path $IsoDir "boot\etfsboot.com"
    $efisys   = Join-Path $IsoDir "efi\Microsoft\boot\efisys.bin"
    if (-not (Test-Path -LiteralPath $efisys)) { $efisys = Join-Path $IsoDir "efi\Microsoft\boot\efisys_noprompt.bin" }

    if ((-not (Test-Path -LiteralPath $etfsboot)) -and (-not (Test-Path -LiteralPath $efisys))) {
        throw "Boot files are missing (boot\etfsboot.com and efi\...\efisys.bin)."
    }

    if ((Test-Path -LiteralPath $etfsboot) -and (Test-Path -LiteralPath $efisys)) {
        # short paths keep a space out of the quote-delimited -bootdata token
        $biosBoot = Get-ShortPath $etfsboot
        $uefiBoot = Get-ShortPath $efisys
        $bootData = '-bootdata:2#p0,e,b"' + $biosBoot + '"#p1,e,b"' + $uefiBoot + '"'
        Say "  Boot: BIOS + UEFI" "gray"
    } elseif (Test-Path -LiteralPath $efisys) {
        $uefiBoot = Get-ShortPath $efisys
        $bootData = '-bootdata:1#p0,e,b"' + $uefiBoot + '"'
        Say "  Boot: UEFI only" "warn"
    } else {
        $biosBoot = Get-ShortPath $etfsboot
        $bootData = '-bootdata:1#p0,e,b"' + $biosBoot + '"'
        Say "  Boot: BIOS only" "warn"
    }

    $outDir = Split-Path $OutPath -Parent
    if ($outDir -and -not (Test-Path -LiteralPath $outDir)) { $null = New-Item -ItemType Directory -Path $outDir -Force }
    if (Test-Path -LiteralPath $OutPath) {
        Say "  Overwriting the existing output file ..." "warn"
        Remove-Item -LiteralPath $OutPath -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $OutPath) { throw "Cannot overwrite the output ISO (file is in use)." }
    }

    Say "  Packing (5-10 min, depends on disk speed) ..." "info"
    & $Script:Oscdimg -m -o -u2 -udfver102 -h $bootData "$IsoDir" "$OutPath" | Out-Host
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $OutPath)) { throw ("oscdimg failed (exit code " + $LASTEXITCODE + ").") }

    Step 6 "Verify the result"

    $sizeGB = [math]::Round((Get-Item -LiteralPath $OutPath).Length / 1GB, 2)
    $hash = (Get-FileHash -LiteralPath $OutPath -Algorithm SHA256).Hash
    $hashFile = "$OutPath.sha256.txt"
    Set-Content -LiteralPath $hashFile -Value ("{0} *{1}" -f $hash, (Split-Path $OutPath -Leaf)) -Encoding ASCII

    $Script:LastResult = [pscustomobject]@{
        Iso    = $IsoPath
        Out    = $OutPath
        SizeGB = $sizeGB
        Sha256 = $hash
        Build  = $meta.Build
        Arch   = $meta.Arch
        Mode   = $mode
    }
}

# ============================================================
try { Clear-Host } catch { }
Write-Host ""
Write-Host "  +------------------------------------------------------------+" -ForegroundColor Cyan
Write-Host "  |   A x c y O S   -   I S O   B u i l d e r                  |" -ForegroundColor Cyan
Write-Host "  |   Win7 / Win8 / Win10 / Win11 ISO   ->   AxcyOS ISO        |" -ForegroundColor Cyan
Write-Host ("  |   v" + $Script:Version.PadRight(55) + "|") -ForegroundColor DarkCyan
Write-Host "  +------------------------------------------------------------+" -ForegroundColor Cyan
Write-Host ""

if (-not (Test-Admin)) { Fail "Administrator rights required." "Right-click AxcyOS.cmd (or AxcyOS.exe) and pick 'Run as administrator'." }
if ([Environment]::OSVersion.Version.Major -lt 10) { Fail "This only runs on a Windows 10 / 11 host." }

$here = $PSScriptRoot
$setupScript = Join-Path $here "AxcyOS-Setup.ps1"
if (-not (Test-Path -LiteralPath $setupScript)) {
    $alt = Join-Path (Split-Path $here -Parent) "src\AxcyOS-Setup.ps1"
    if (Test-Path -LiteralPath $alt) { $setupScript = $alt }
}
if (-not (Test-Path -LiteralPath $setupScript)) {
    Fail "AxcyOS-Setup.ps1 not found next to this script." "Keep all AxcyOS files in one folder."
}

if ($Work -eq "") {
    if (Test-Path "E:\") { $Work = "E:\AxcyOS\build" }
    else { $Work = Join-Path $env:PUBLIC "AxcyOS\build" }
}
if (-not (Test-BigFiles $Work)) { Fail ("Work folder is on FAT32: " + $Work) "Windows images and the ISO exceed 4 GB. Pass -Work on an NTFS drive." }
try { $null = New-Item -ItemType Directory -Path $Work -Force } catch { Fail ("Cannot create work folder: " + $Work) "Pass -Work <path>." }
$Script:LogFile = Join-Path $Work ("build-" + $Script:Stamp + ".log")

Say ("  Work folder : " + $Work)
Say ("  Log         : " + $Script:LogFile)

if ($Apps -eq "") {
    $cands = @(
        (Join-Path $here "AxcyOS-Apps.txt"),
        (Join-Path $here "data\AxcyOS-Apps.txt"),
        (Join-Path (Split-Path $here -Parent) "data\AxcyOS-Apps.txt")
    )
    foreach ($c in $cands) { if (Test-Path -LiteralPath $c) { $Apps = $c; break } }
    if ($Apps -eq "") { $Apps = $cands[0] }
}
$catalog = @(Get-AppCatalog $Apps)
if ($catalog.Count -eq 0) { Say "  App list not readable; nothing will be removed by number." "warn" }

$pick = $AppsPick
if ($catalog.Count -gt 0 -and $pick -eq "" -and -not $NoPrompt) {
    Write-Host ""
    Write-Host "  Which preinstalled apps should be removed?  (d = part of the default set)" -ForegroundColor Cyan
    foreach ($a in $catalog) {
        $flag = " "
        if ($a.Default) { $flag = "d" }
        Write-Host ("    [{0}] {1} {2,-34} {3}" -f $a.No, $flag, $a.Label, $a.CnLabel) -ForegroundColor Gray
    }
    Write-Host "  Type numbers: 1,3,5-8   |   all   |   default   |   none (keep everything)" -ForegroundColor Gray
    $pick = Read-Host "  Your pick [Enter = default]"
    if ($pick.Trim() -eq "") { $pick = "default" }
}

$fallbackIds = @(
    "Microsoft.BingNews", "Microsoft.BingWeather", "Microsoft.BingFinance", "Microsoft.BingSports",
    "Microsoft.WindowsMaps", "Microsoft.YourPhone", "Microsoft.People", "Microsoft.SkypeApp",
    "Microsoft.ZuneMusic", "Microsoft.ZuneVideo", "Microsoft.Microsoft3DViewer", "Microsoft.Print3D",
    "Microsoft.MixedReality.Portal", "Microsoft.MicrosoftSolitaireCollection",
    "Microsoft.WindowsFeedbackHub", "Microsoft.GetHelp"
)
$removeIds = @()
if ($catalog.Count -gt 0) { $removeIds = @(Resolve-AppPick -Catalog $catalog -Pick $pick) }
elseif ($pick.Trim().ToLower() -ne "none") {
    $removeIds = $fallbackIds
    Say "  App list file missing; falling back to the built-in list." "warn"
}
Say ("  Apps to remove: {0}" -f $removeIds.Count) "ok"
if ($removeIds.Count -gt 0) { Say ("    " + ($removeIds -join ", ")) "gray" }

$appsInfo = [pscustomobject]@{
    SetupScript = $setupScript
    Here        = $here
    Remove      = $removeIds
    RemoveCount = $removeIds.Count
}

if ($Iso.Count -eq 0) {
    $found = @()
    $roots = @("E:\AxcyOS\source", "D:\", "E:\", (Join-Path $env:USERPROFILE "Downloads"), (Join-Path $env:USERPROFILE "Desktop"))
    foreach ($r in $roots) {
        if (Test-Path -LiteralPath $r) {
            # never pick one of our own outputs as a source
            $found += @(Get-ChildItem -LiteralPath $r -Filter "*.iso" -File -ErrorAction SilentlyContinue |
                        Where-Object { $_.Name -notlike "*-AxcyOS.iso" })
        }
    }
    $found = @($found | Sort-Object FullName -Unique)
    if ($found.Count -eq 0) { Fail "No ISO found." "Fetch one in the AxcyOS window (UUP or a local file), or drop an ISO into E:\AxcyOS\source." }
    if ($found.Count -eq 1) {
        $Iso = @($found[0].FullName)
        Say ("  Found: " + $Iso[0]) "ok"
    } elseif ($All) {
        $Iso = @($found | ForEach-Object { $_.FullName })
        Say ("  Using all {0} ISO(s) found." -f $Iso.Count) "ok"
    } elseif ($NoPrompt) {
        $newest = @($found | Sort-Object LastWriteTime -Descending)[0]
        $Iso = @($newest.FullName)
        Say ("  Using the newest ISO in the library: " + $newest.FullName) "ok"
        if ($found.Count -gt 1) { Say ("  ({0} ISOs present; pass -All to build every one.)" -f $found.Count) "gray" }
    } else {
        Say "  Several ISOs found:" "info"
        for ($i = 0; $i -lt $found.Count; $i++) { Write-Host ("    [{0}] {1}" -f ($i + 1), $found[$i].FullName) -ForegroundColor Gray }
        $sel = Read-Host "  Numbers to build [Enter = all]"
        if ($sel.Trim() -eq "") {
            $Iso = @($found | ForEach-Object { $_.FullName })
        } else {
            $Iso = @()
            foreach ($t in $sel.Split(",")) {
                $n = $t.Trim()
                if ($n -match "^\d+$" -and [int]$n -ge 1 -and [int]$n -le $found.Count) { $Iso += $found[[int]$n - 1].FullName }
            }
            if ($Iso.Count -eq 0) { Fail "Nothing selected." }
        }
    }
}

$isoExpanded = @()
foreach ($p in $Iso) {
    $t = "$p".Trim()
    if (($t -match '"') -or (($t -match ",") -and -not (Test-Path -LiteralPath $t))) {
        foreach ($q in $t.Split(",")) {
            $qq = $q.Trim().Trim('"').Trim()
            if ($qq -ne "") { $isoExpanded += $qq }
        }
    } else {
        $isoExpanded += $t
    }
}
if ($isoExpanded.Count -gt 0) { $Iso = @($isoExpanded) }

$validIso = @()
foreach ($p in $Iso) {
    if (-not (Test-Path -LiteralPath $p)) { Say ("  Skip, not found: " + $p) "warn"; continue }
    $rp = (Resolve-Path -LiteralPath $p).Path
    if (@($validIso | Where-Object { $_ -eq $rp }).Count -eq 0) { $validIso += $rp }
}
if ($validIso.Count -eq 0) { Fail "No usable ISO given." }
if ($Out -ne "" -and $validIso.Count -gt 1) { Say "  -Out is ignored when several ISOs are built." "warn" }

$freeGB = Get-FreeGB $Work
if ($null -ne $freeGB) {
    $need = 18 * $validIso.Count
    $kind = "info"
    if ($freeGB -lt $need) { $kind = "warn" }
    Say ("  Free space  : {0} GB   (about {1} GB wanted for this batch)" -f $freeGB, $need) $kind
}

Step 0 "Prepare oscdimg"
$oscdimgPath = Find-Oscdimg
$oscdimgPath = Get-OscdimgReady -Found $oscdimgPath
if (-not $oscdimgPath) {
    Say ""
    Say "  Everything else is ready, but oscdimg is missing, so no ISO can be packed." "warn"
    Say "    1) Install Windows ADK (Deployment Tools only), then double-click again." "gray"
    Say "       https://learn.microsoft.com/windows-hardware/get-started/adk-install" "gray"
    Say "    2) Point at it explicitly: -Oscdimg `"C:\path\to\oscdimg.exe`"" "gray"
    exit 1
}
$Script:Oscdimg = $oscdimgPath
Say ("  oscdimg: " + $oscdimgPath) "ok"
# advisory only: a home-made oscdimg still works, but it should not be trusted
try {
    $osig = Get-AuthenticodeSignature -LiteralPath $oscdimgPath -ErrorAction Stop
    if ("$($osig.Status)" -ne "Valid") {
        Say ("  Note: oscdimg.exe signature is " + $osig.Status + " (unsigned or modified build).") "warn"
    }
} catch { }

$results = @()
$failed  = @()

$usedBases = @()
foreach ($one in $validIso) {
    $orig = ConvertTo-SafeName ([IO.Path]::GetFileNameWithoutExtension($one))
    $base = $orig
    $n = 1
    while (@($usedBases | Where-Object { $_ -eq $base }).Count -gt 0) {
        $n++
        $base = $orig + "_" + $n
    }
    $usedBases += $base
    $subWork = Join-Path $Work $base
    $outPath = ""
    if ($Out -ne "" -and $validIso.Count -eq 1) {
        $outPath = $Out
    } else {
        if (Test-Path "E:\") { $outPath = Join-Path "E:\AxcyOS" ($base + "-AxcyOS.iso") }
        else { $outPath = Join-Path (Join-Path $env:PUBLIC "AxcyOS") ($base + "-AxcyOS.iso") }
    }

    # never let the output collide with the input or land inside the work tree
    if ($outPath -notmatch "(?i)\.iso$") { $outPath = $outPath + ".iso" }
    try { $outFull = [IO.Path]::GetFullPath($outPath) } catch { $outFull = $outPath }
    if ($outFull -eq $one) {
        throw "The output path is the source ISO itself; pick another -Out."
    }
    try { $workFull = [IO.Path]::GetFullPath($Work).TrimEnd("\") + "\" } catch { $workFull = "" }
    if ($workFull -ne "" -and $outFull.StartsWith($workFull, [StringComparison]::OrdinalIgnoreCase)) {
        throw "The output ISO cannot live inside the work folder; pick another -Out."
    }

    Write-Host ""
    Write-Host ("=" * 64) -ForegroundColor Cyan
    Write-Host ("  Building: " + (Split-Path $one -Leaf)) -ForegroundColor Cyan
    Write-Host ("=" * 64) -ForegroundColor Cyan

    try {
        $Script:LastResult = $null
        Invoke-BuildOne -IsoPath $one -OutPath $outPath -WorkRoot $subWork -AppsInfo $appsInfo
        if ($null -eq $Script:LastResult) { throw "Build produced no result object." }
        $results += $Script:LastResult
    } catch {
        $failed += $one
        Say ("  [X] " + (Split-Path $one -Leaf) + " -> " + $_.Exception.Message) "err"
        Say "      Prepared data for this ISO is kept; run again to resume." "warn"
    }
}

Write-Host ""
Write-Host ("=" * 64) -ForegroundColor Cyan
Write-Host "  Summary" -ForegroundColor Cyan
Write-Host ("=" * 64) -ForegroundColor Cyan
Write-Host ""
foreach ($r in $results) {
    $modeText = "payload"
    if ($r.Mode -eq "repack") { $modeText = "repack only" }
    Say ("  [OK] {0}  ({1} GB, build {2}, {3}, {4})" -f (Split-Path $r.Out -Leaf), $r.SizeGB, $r.Build, $r.Arch, $modeText) "ok"
}
foreach ($f in $failed) { Say ("  [X] " + (Split-Path $f -Leaf)) "err" }
if ($failed.Count -gt 0) {
    Say ""
    Say "  Some builds failed. Fix the message above and double-click again; finished ones are skipped." "warn"
    exit 1
}
Say ""
Say "  Next: create a VM (VMware / Hyper-V / VirtualBox) and install from the new ISO." "info"
Say "        At first logon the payload runs automatically (3-5 min, screen stays on)." "info"
Say ""
