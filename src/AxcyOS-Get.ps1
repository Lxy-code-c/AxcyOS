# AxcyOS-Get.ps1  --  acquire a Windows ISO, two ways only:
#   UUP  : uupdump.net, straight from Microsoft's update servers
#   FILE : an ISO you already own, picked from disk
#
# Sources are limited to UUP dump and local ISO; no third-party mirror.
# ASCII-only source on purpose (it survives any transport encoding).

param(
    [string]$Dest = "",
    [string]$Uup = "",
    [string]$UupLang = "",
    [string]$UupEd = "",
    [string]$FromFile = "",
    [string]$UupExclude = "",
    [string]$UupArch = "",
    [switch]$UupGo,
    [switch]$NoPrompt,
    [switch]$Quiet
)

$ErrorActionPreference = "Stop"
$ProgressPreference    = "SilentlyContinue"
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

function Say {
    param([string]$Text, [string]$Kind = "info")
    if ($Quiet) { return }
    $c = switch ($Kind) {
        "ok"   { "Green" }
        "warn" { "Yellow" }
        "err"  { "Red" }
        default { "Gray" }
    }
    Write-Host $Text -ForegroundColor $c
}

# ============================================================
# UUP dump engine (uupdump.net)
#   Any build, any Insider ring, ARM64 included, straight from
#   Microsoft's update servers.  The converter that arrives with
#   the download pack carries cdimage + wimlib + 7z, so this path
#   needs no ADK and no third-party mirror.
# ============================================================
function Invoke-UupApi {
    param([string]$Url)
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
    $lastMsg = ""
    for ($try = 1; $try -le 3; $try++) {
        try {
            $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 40 -Headers @{ "User-Agent" = "AxcyOS/1.0" }
            return ($r.Content | ConvertFrom-Json)
        } catch {
            $lastMsg = $_.Exception.Message
            if ($try -lt 3) {
                if ($lastMsg -match "429" -or $lastMsg -match "TooMany") {
                    Say "  uupdump.net is rate-limiting this network; waiting a moment ..." "warn"
                } else {
                    Say ("  Connection hiccup (" + $lastMsg + "); retry " + $try + " of 3 ...") "warn"
                }
                Start-Sleep -Seconds (3 * $try)
                continue
            }
            throw
        }
    }
    throw ("UUP API did not answer: " + $lastMsg)
}

function Get-UupBuilds {
    param([string]$Search, [string]$Exclude = "")
    $url = "https://api.uupdump.net/listid.php?search=" + [uri]::EscapeDataString($Search) + "&sortByDate=1"
    $j = Invoke-UupApi $url
    $out = @()
    if ($j.response -and $j.response.builds) {
        foreach ($p in $j.response.builds.PSObject.Properties) {
            $b = $p.Value
            $title = "$($b.title)"
            # Skip entries that are only cumulative/delta packages: they carry no
            # full OS image, so converting them cannot produce a bootable ISO.
            if ($title -match "(?i)Preview Update|Cumulative Update|Dynamic Update|Servicing Stack|Safe OS|Setup Dynamic|\.NET Framework|Feature Pack|OOBE Update|Out-of-Band|Hotfix") { continue }
            if ($Exclude -ne "" -and $title -match $Exclude) { continue }
            $out += [pscustomobject]@{
                Title   = $title
                Build   = "$($b.build)"
                Arch    = "$($b.arch)"
                Uuid    = "$($b.uuid)"
                Created = [int64]$b.created
            }
        }
    }
    return @($out | Sort-Object -Property @{ Expression = { $_.Created }; Descending = $true })
}

function Get-UupLangs {
    param([string]$Uuid)
    $j = Invoke-UupApi ("https://api.uupdump.net/listlangs.php?id=" + $Uuid)
    if ($j.response -and $j.response.langList) { return @($j.response.langList) }
    return @()
}

function Get-UupEditions {
    param([string]$Uuid, [string]$Lang)
    # 这些值虽然来自 uupdump 的 JSON，但仍是外部输入：统一转义，防止上游返回带 & ? 的值把查询串改形
    $j = Invoke-UupApi ("https://api.uupdump.net/listeditions.php?id=" + [uri]::EscapeDataString($Uuid) + "&lang=" + [uri]::EscapeDataString($Lang))
    $ids = @()
    $names = @{}
    if ($j.response) {
        if ($j.response.editionList) { $ids = @($j.response.editionList) }
        if ($j.response.editionFancyNames) {
            foreach ($p in $j.response.editionFancyNames.PSObject.Properties) { $names[$p.Name] = "$($p.Value)" }
        }
    }
    $out = @()
    foreach ($i in $ids) {
        $nice = $i
        if ($names.ContainsKey($i)) { $nice = $names[$i] }
        $out += [pscustomobject]@{ Id = $i; Name = $nice }
    }
    return @($out)
}

function Save-UupPack {
    param([string]$Uuid, [string]$Lang, [string]$Edition, [string]$OutFile)
    $url = "https://uupdump.net/get.php?id=" + [uri]::EscapeDataString($Uuid) + "&pack=" + [uri]::EscapeDataString($Lang) + "&edition=" + [uri]::EscapeDataString($Edition)
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
    $lastErr = ""
    for ($try = 1; $try -le 2; $try++) {
        try {
            if (Test-Path -LiteralPath $OutFile) { Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue }
            Invoke-WebRequest -Uri $url -Method Post -Body @{ autodl = "2"; updates = "1" } -OutFile $OutFile -UseBasicParsing -TimeoutSec 150
            break
        } catch {
            $lastErr = $_.Exception.Message
            if ($try -lt 2) { Say ("  Pack download hiccup (" + $lastErr + "); retrying once ...") "warn"; Start-Sleep -Seconds 4 }
        }
    }
    if (-not (Test-Path -LiteralPath $OutFile)) { throw ("The download pack could not be fetched: " + $lastErr) }
    $fi = Get-Item -LiteralPath $OutFile
    if ($fi.Length -lt 2) { throw "The download pack is too small to be a zip (refused by uupdump.net?). Try another edition or language." }
    $fs = [IO.File]::OpenRead($OutFile)
    try {
        $buf = New-Object byte[] 2
        $null = $fs.Read($buf, 0, 2)
    } finally { $fs.Dispose() }
    if ($buf[0] -ne 0x50 -or $buf[1] -ne 0x4B) {
        throw "uupdump.net refused this selection (the answer was not a zip). Try another edition or language."
    }
    # uupdump publishes no hash for the pack, so at least print what we got:
    # a rerun with the same inputs should show the same fingerprint.
    try {
        $packHash = (Get-FileHash -LiteralPath $OutFile -Algorithm SHA256).Hash
        Say ("  pack.zip  " + [math]::Round($fi.Length / 1MB, 1) + " MB  SHA-256 " + $packHash) "gray"
        Set-Content -LiteralPath ($OutFile + ".sha256.txt") -Value ("{0} *{1}" -f $packHash, [IO.Path]::GetFileName($OutFile)) -Encoding ASCII
    } catch { }
}

function Expand-UupPack {
    param([string]$ZipFile, [string]$Dir)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($ZipFile)
    try {
        foreach ($e in $zip.Entries) {
            $fn = $e.FullName
            if ($fn -match "\.\.") { continue }          # no path traversal
            if ($fn.StartsWith("/") -or $fn.StartsWith("\") -or $fn -match "^[A-Za-z]:") { continue }  # no rooted escape
            $target = Join-Path $Dir $fn
            if ($fn.EndsWith("/")) {
                if (-not (Test-Path -LiteralPath $target)) { $null = New-Item -ItemType Directory -Path $target -Force }
                continue
            }
            $parent = Split-Path $target -Parent
            if (-not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $target, $true)
        }
    } finally {
        $zip.Dispose()
    }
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

function Measure-TreeGB {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    $n = 0
    try { $n = (Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum } catch { }
    if (-not $n) { $n = 0 }
    return [math]::Round($n / 1GB, 2)
}

function Start-UupFlow {
    param([string]$Search, [string]$LangWanted, [string]$EdWanted, [string]$WorkRoot, [string]$Library, [string]$Exclude = "", [string]$Arch = "")

    Say ""
    Say ("  Looking up builds for: " + $Search) "info"
    $builds = @(Get-UupBuilds -Search $Search -Exclude $Exclude)
    if ($builds.Count -eq 0) {
        Say "  [X] Nothing found. Try another keyword (19045 / 22631 / 26100 / Insider / Server)." "err"
        return $null
    }
    if ($builds.Count -gt 30) { $builds = @($builds[0..29]) }

    $rows = @()
    for ($i = 0; $i -lt $builds.Count; $i++) {
        $rows += [pscustomobject]@{
            No   = $i + 1
            Text = ("[{0}] {1}  ({2}, {3})" -f ($i + 1), $builds[$i].Title, $builds[$i].Build, $builds[$i].Arch)
            Obj  = $builds[$i]
        }
    }
    if (-not ($NoPrompt -or $UupGo)) {
        Write-Host ""
        Write-Host "  Builds, newest first. Pick the line whose arch matches your target." -ForegroundColor Cyan
        foreach ($r in $rows) { Write-Host ("    " + $r.Text) -ForegroundColor Gray }
    } else {
        Say ("  {0} candidate build(s); picking one that matches the requested architecture." -f $rows.Count) "gray"
    }

    $pick = $null
    if ($NoPrompt -or $UupGo) {
        $want = "amd64"
        $a = "$Arch".Trim().ToLower()
        if ($a -eq "arm64" -or $a -eq "x86" -or $a -eq "amd64" -or $a -eq "x64") {
            if ($a -eq "x64") { $want = "amd64" } else { $want = $a }
        } else {
            try {
                $cpu = (Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1).Architecture
                if ($cpu -eq 12) { $want = "arm64" }
                elseif ($cpu -eq 0) { $want = "x86" }
            } catch { }
        }
        $pick = @($rows | Where-Object { $_.Obj.Arch -eq $want })[0].Obj
        if (-not $pick) {
            Say ("  No {0} entry in the newest builds; falling back to the newest one ({1})." -f $want, $rows[0].Obj.Arch) "warn"
            $pick = $rows[0].Obj
        }
        Say ("  Auto-picked: " + $pick.Title + " (" + $pick.Build + ", " + $pick.Arch + ")") "gray"
    } else {
        while ($true) {
            $in = Read-Host ("  Number [1-" + $rows.Count + "]")
            if ($in.Trim() -match "^[0-9]+$" -and [int]$in.Trim() -ge 1 -and [int]$in.Trim() -le $rows.Count) {
                $pick = $rows[[int]$in.Trim() - 1].Obj
                break
            }
            Say "  Type a number from the list." "warn"
        }
    }

    $langs = @(Get-UupLangs $pick.Uuid)
    if ($langs.Count -eq 0) { Say "  [X] No language list from uupdump.net." "err"; return $null }

    $lang = ""
    if ($LangWanted -ne "") {
        $lang = @($langs | Where-Object { $_ -eq $LangWanted.ToLower() })[0]
        if (-not $lang) { Say ("  [X] This build has no language '" + $LangWanted + "'.") "err"; return $null }
        Say ("  Language: " + $lang) "ok"
    } elseif ($NoPrompt -or $UupGo) {
        if ($langs -contains "zh-cn") { $lang = "zh-cn" } else { $lang = $langs[0] }
        Say ("  Auto-picked language: " + $lang) "gray"
    } else {
        $show = @($langs | Select-Object -First 30)
        $pref = -1
        for ($i = 0; $i -lt $show.Count; $i++) { if ($show[$i] -eq "zh-cn") { $pref = $i } }
        Write-Host ""
        Write-Host "  Languages (zh-cn = Simplified Chinese):" -ForegroundColor Cyan
        for ($i = 0; $i -lt $show.Count; $i++) { Write-Host ("    [{0}] {1}" -f ($i + 1), $show[$i]) -ForegroundColor Gray }
        while ($true) {
            $in = Read-Host "  Number [Enter = zh-cn when listed]"
            if ($in.Trim() -eq "") {
                if ($pref -ge 0) { $lang = "zh-cn" } else { $lang = $show[0] }
                break
            }
            if ($in.Trim() -match "^[0-9]+$" -and [int]$in.Trim() -ge 1 -and [int]$in.Trim() -le $show.Count) {
                $lang = $show[[int]$in.Trim() - 1]
                break
            }
            Say "  Type a number from the list." "warn"
        }
        Say ("  Language: " + $lang) "ok"
    }

    $eds = @(Get-UupEditions $pick.Uuid $lang)
    if ($eds.Count -eq 0) { Say "  [X] No edition list for this build + language." "err"; return $null }

    $ed = $null
    if ($EdWanted -ne "") {
        $ed = @($eds | Where-Object { $_.Id -eq $EdWanted.ToUpper() -or $_.Name -eq $EdWanted })[0]
        if (-not $ed) {
            Say ("  [X] No edition matches '" + $EdWanted + "' for this build.") "err"
            Say ("      Available: " + (@($eds | ForEach-Object { $_.Id }) -join ", ")) "gray"
            return $null
        }
    } elseif ($NoPrompt -or $UupGo) {
        $ed = @($eds | Where-Object { $_.Id -eq "PROFESSIONAL" })[0]
        if (-not $ed) { $ed = $eds[0] }
        Say ("  Auto-picked edition: " + $ed.Name) "gray"
    } else {
        Write-Host ""
        Write-Host "  Editions:" -ForegroundColor Cyan
        for ($i = 0; $i -lt $eds.Count; $i++) {
            Write-Host ("    [{0}] {1}  ({2})" -f ($i + 1), $eds[$i].Name, $eds[$i].Id) -ForegroundColor Gray
        }
        while ($true) {
            $in = Read-Host "  Number"
            if ($in.Trim() -match "^[0-9]+$" -and [int]$in.Trim() -ge 1 -and [int]$in.Trim() -le $eds.Count) {
                $ed = $eds[[int]$in.Trim() - 1]
                break
            }
            Say "  Type a number from the list." "warn"
        }
    }
    Say ("  Edition: " + $ed.Name + " (" + $ed.Id + ")") "ok"

    $tag = $pick.Build + "_" + $pick.Arch + "_" + $lang + "_" + $ed.Id.ToLower()
    $dir = Join-Path $WorkRoot $tag
    if ($dir -match "[ \t]") {
        Say "  [X] The work folder path contains a space:" "err"
        Say ("      " + $dir) "gray"
        Say "      uupdump's converter refuses paths with spaces. Re-run with -Dest on a space-free path." "gray"
        return $null
    }
    $null = New-Item -ItemType Directory -Path $dir -Force

    $free = $null
    try {
        $drive = (Get-Item -LiteralPath $dir).Root.Replace(":\", "")
        $free = [math]::Round((Get-PSDrive -Name $drive -ErrorAction Stop).Free / 1GB, 1)
    } catch { }
    if ($null -ne $free) {
        Say ("  Free space on that drive: " + $free + " GB  (8-10 GB wanted)") ($(if ($free -lt 12) { "warn" } else { "info" }))
    }

    $oldIso = @(Get-ChildItem -LiteralPath $dir -Filter "*.iso" -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Length -gt 1GB } | Sort-Object LastWriteTime -Descending)
    if ($oldIso.Count -gt 0) {
        Say ("  This build is already converted: " + $oldIso[0].Name) "ok"
        $destFile = Join-Path $Library $oldIso[0].Name
        if (Test-Path -LiteralPath $destFile) {
            $li = Get-Item -LiteralPath $destFile
            if ($li.Length -ne $oldIso[0].Length) {
                $destFile = Join-Path $Library ([IO.Path]::GetFileNameWithoutExtension($oldIso[0].Name) + "-" + (Get-Date -Format "HHmmss") + ".iso")
            }
        }
        try {
            Move-Item -LiteralPath $oldIso[0].FullName -Destination $destFile -Force
            Say ("  [OK] " + $destFile + "  (" + [math]::Round((Get-Item -LiteralPath $destFile).Length / 1GB, 2) + " GB)") "ok"
            return $destFile
        } catch {
            return $oldIso[0].FullName
        }
    }

    $zipPath = Join-Path $dir "pack.zip"
    Say ""
    Say "  Asking uupdump.net for the download pack ..." "info"
    Save-UupPack -Uuid $pick.Uuid -Lang $lang -Edition $ed.Id -OutFile $zipPath
    Say "  Pack received." "ok"

    Expand-UupPack -ZipFile $zipPath -Dir $dir
    $cmd = Join-Path $dir "uup_download_windows.cmd"
    if (-not (Test-Path -LiteralPath $cmd)) { Say "  [X] The pack has no uup_download_windows.cmd." "err"; return $null }
    Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath ($zipPath + ".sha256.txt") -Force -ErrorAction SilentlyContinue

    Say ""
    Say "  Starting download + conversion. A second console opens (UAC)." "info"
    Say "  It fetches aria2, 7zr and the converter from uupdump.net, then 4-6 GB." "gray"
    Say "  Expect 20-60 minutes. Keep this window open." "gray"
    Say ""
    Start-Process -FilePath $env:COMSPEC -ArgumentList @("/c", "uup_download_windows.cmd") -WorkingDirectory $dir | Out-Null

    $start = Get-Date
    $lastReport = Get-Date
    $isoFile = $null
    while (((Get-Date) - $start).TotalMinutes -lt 240) {
        $found = @(Get-ChildItem -LiteralPath $dir -Filter "*.iso" -File -ErrorAction SilentlyContinue |
                   Sort-Object LastWriteTime -Descending)
        if ($found.Count -gt 0 -and $found[0].Length -gt 1GB) { $isoFile = $found[0]; break }
        if (((Get-Date) - $lastReport).TotalSeconds -ge 60) {
            $lastReport = Get-Date
            $el = [int](((Get-Date) - $start).TotalMinutes)
            Say ("  " + $el + " min in, " + (Measure-TreeGB $dir) + " GB on disk ...") "gray"
        }
        Start-Sleep -Seconds 10
    }

    if (-not $isoFile) {
        Say "  [X] No ISO appeared within 4 hours." "err"
        Say ("      Read the other console, then re-run " + $cmd + " by hand if needed.") "gray"
        return $null
    }

    $destFile = Join-Path $Library $isoFile.Name
    if (Test-Path -LiteralPath $destFile) {
        $li = Get-Item -LiteralPath $destFile
        if ($li.Length -ne $isoFile.Length) {
            $destFile = Join-Path $Library ([IO.Path]::GetFileNameWithoutExtension($isoFile.Name) + "-" + (Get-Date -Format "HHmmss") + ".iso")
        }
    }
    Say ("  Moving the finished ISO to " + $Library + " ...") "info"
    try {
        Move-Item -LiteralPath $isoFile.FullName -Destination $destFile -Force
        Say ("  [OK] " + $destFile + "  (" + [math]::Round((Get-Item -LiteralPath $destFile).Length / 1GB, 2) + " GB)") "ok"
        if ($NoPrompt -or $UupGo) {
            Say ("  Work folder kept at " + $dir + " (about " + (Measure-TreeGB $dir) + " GB of packages; delete it when you no longer need a rerun).") "gray"
        } else {
            $gone = Read-Host "  Delete the downloaded UUP packages to free ~6 GB? (y/N)"
            if ($gone.Trim().ToLower() -eq "y") {
                Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
                Say "  Work folder removed." "ok"
            }
        }
        return $destFile
    } catch {
        Say ("  ISO is done but could not be moved: " + $_.Exception.Message) "warn"
        Say ("  It sits at " + $isoFile.FullName) "gray"
        return $isoFile.FullName
    }
}

# ---- destinations ----
if ($Dest -eq "") {
    if (Test-Path "E:\") { $Dest = "E:\AxcyOS\source" }
    else { $Dest = Join-Path $env:PUBLIC "AxcyOS\source" }
}
$null = New-Item -ItemType Directory -Path $Dest -Force
if (-not (Test-BigFiles $Dest)) {
    Say ("  [X] " + $Dest + " is on FAT32; a Windows ISO is larger than the 4 GB limit.") "err"
    Say '      Use an NTFS drive, e.g. -Dest E:\AxcyOS\source' "gray"
    exit 1
}
$uupRoot = Join-Path (Split-Path $Dest -Parent) "uup"

function Test-IsoFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { Say ("  [X] Not found: " + $Path) "err"; return $false }
    $it = Get-Item -LiteralPath $Path
    if ($it.PSIsContainer) { Say ("  [X] That is a folder, not an ISO: " + $Path) "err"; return $false }
    if ($it.Length -lt 100MB) {
        Say ("  [X] Too small to be a Windows ISO (" + [math]::Round($it.Length / 1MB) + " MB).") "err"
        return $false
    }
    return $true
}

function Add-IsoToLibrary {
    param([string]$Path)
    $full = (Resolve-Path -LiteralPath $Path).Path
    $name = Split-Path $full -Leaf
    $target = Join-Path $Dest $name
    if ($full -eq $target) {
        Say ("  Already in the library: " + $target) "ok"
        return $target
    }
    try {
        $null = New-Item -ItemType HardLink -Path $target -Value $full -ErrorAction Stop
        Say ("  Linked into the library, no copy (same drive): " + $target) "ok"
        return $target
    } catch {
        if (Test-Path -LiteralPath $target) {
            $have = Get-Item -LiteralPath $target
            if ($have.Length -eq (Get-Item -LiteralPath $full).Length) {
                Say ("  Already in the library (same size): " + $target) "ok"
                return $target
            }
            # a different ISO with the same file name must not be silently overwritten
            $alt = Join-Path $Dest ([IO.Path]::GetFileNameWithoutExtension($name) + "-" + (Get-Date -Format "HHmmss") + ".iso")
            $target = $alt
        }
        try {
            Copy-Item -LiteralPath $full -Destination $target -Force
            Say ("  Copied into the library, about 5 GB: " + $target) "ok"
            return $target
        } catch {
            Say ("  Could not copy, will be used in place: " + $_.Exception.Message) "warn"
            return $full
        }
    }
}

# ---- mode: a local ISO given on the command line ----
if ($FromFile -ne "") {
    if (-not (Test-IsoFile $FromFile)) { exit 1 }
    $p = Add-IsoToLibrary $FromFile
    Say ("  ISO ready: " + $p) "ok"
    Say "  Next: press Build in the AxcyOS window (or run src\AxcyOS-Build.ps1)." "info"
    exit 0
}

# ---- mode: UUP, driven by -UupGo ----
if ($UupGo -or $Uup -ne "") {
    $kw = $Uup
    if ($kw.Trim() -eq "") { $kw = "Windows 10, version 22H2" }
    $made = Start-UupFlow -Search $kw -LangWanted $UupLang -EdWanted $UupEd -WorkRoot $uupRoot -Library $Dest -Exclude $UupExclude -Arch $UupArch
    if ($made) {
        Say ("  [OK] " + $made) "ok"
        exit 0
    }
    exit 1
}

# ---- interactive menu (console use) ----
Write-Host ""
Write-Host "  AxcyOS ISO source" -ForegroundColor Cyan
Write-Host "    [1] UUP dump - any build, Insider ring, ARM64, no ADK" -ForegroundColor Gray
Write-Host "    [2] Local ISO - an image you already own" -ForegroundColor Gray
$c = Read-Host "  Number"
if ($c.Trim() -eq "2") {
    $lib = @(Get-ChildItem -LiteralPath $Dest -Filter "*.iso" -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($lib.Count -eq 0) {
        Say ("  No ISO in " + $Dest + " yet.") "warn"
        Say "  Copy one in there, then start the build. The GUI can pick a file from anywhere." "info"
    } else {
        Say "  ISOs in the library:" "ok"
        foreach ($e in $lib) { Say ("    " + $e.Name + "  (" + [math]::Round($e.Length / 1GB, 2) + " GB)") "gray" }
    }
    exit 0
}
Write-Host ""
Write-Host "    [1] Windows 10 22H2 (latest servicing build)" -ForegroundColor Gray
Write-Host "    [2] Windows 11 (latest public build)" -ForegroundColor Gray
Write-Host "    [3] Insider preview (Canary / Dev / Beta)" -ForegroundColor Gray
Write-Host "    [4] Keyword (19045 / 22631 / 26100 / Server ...)" -ForegroundColor Gray
$fam = Read-Host "  Number"
$kw = "Windows 10, version 22H2"
$ex = ""
switch ($fam.Trim()) {
    "1" { $kw = "Windows 10, version 22H2" }
    "2" { $kw = "Windows 11"; $ex = "(?i)Insider" }
    "3" { $kw = "Insider" }
    "4" { $kw = Read-Host "  Keyword" }
}
if ($kw.Trim() -eq "") { $kw = "Windows 10, version 22H2" }
$made = Start-UupFlow -Search $kw -LangWanted "" -EdWanted "" -WorkRoot $uupRoot -Library $Dest -Exclude $ex
if ($made) { Say ("  [OK] " + $made) "ok"; exit 0 }
exit 1
