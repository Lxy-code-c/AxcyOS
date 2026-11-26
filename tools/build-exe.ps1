# build-exe.ps1  --  compile AxcyOS.exe from tools\Launcher.cs
# Uses the csc.exe that ships inside .NET Framework (present on every Windows 10).
# ASCII-only source.

param(
    [string]$Out = ""
)

$ErrorActionPreference = "Stop"
$here = $PSScriptRoot
$repo = Split-Path $here -Parent
if ($Out -eq "") { $Out = Join-Path $repo "AxcyOS.exe" }

$cands = @(
    (Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"),
    (Join-Path $env:WINDIR "Microsoft.NET\Framework\v4.0.30319\csc.exe"),
    (Join-Path $env:WINDIR "Microsoft.NET\Framework64\v3.5\csc.exe")
)
$csc = $null
foreach ($c in $cands) { if (Test-Path -LiteralPath $c) { $csc = $c; break } }
if (-not $csc) {
    Write-Host "  [X] csc.exe not found. Install .NET Framework 4.x, or use AxcyOS.cmd instead." -ForegroundColor Red
    exit 1
}

$src = Join-Path $here "Launcher.cs"
if (-not (Test-Path -LiteralPath $src)) { Write-Host "  [X] Launcher.cs missing." -ForegroundColor Red; exit 1 }

Write-Host ("  Compiling with " + $csc) -ForegroundColor Gray
& $csc /nologo /target:winexe /optimize /r:System.Windows.Forms.dll /r:System.Drawing.dll /out:"$Out" "$src"
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $Out)) {
    Write-Host "  [X] Compile failed." -ForegroundColor Red
    exit 1
}
Write-Host ("  [OK] " + $Out + "  (" + [math]::Round((Get-Item -LiteralPath $Out).Length / 1KB) + " KB)") -ForegroundColor Green
exit 0
