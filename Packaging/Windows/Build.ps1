param([string]$OutDir = "build/windows")
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$out = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Force -Path $out | Out-Null
& python (Join-Path $root 'Windows/build.py') --output-dir $out
if ($LASTEXITCODE -ne 0) { throw 'The offline page could not be built.' }
$page = Join-Path $out 'Locked In Flight.html'
$exe = Join-Path $out 'Locked-In-Flight-Windows.exe'
$csc = @("$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe", "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe") |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (!$csc) { throw 'The Windows .NET Framework 4 compiler was not found.' }
# The .NET Framework compiler treats mixed slash styles differently from PowerShell.
$source = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot 'Launcher.cs')).ProviderPath
$icon = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot 'AppIcon.ico')).ProviderPath
& $csc /nologo /target:winexe /platform:anycpu /optimize+ /r:System.Windows.Forms.dll "/win32icon:$icon" "/resource:$page,FlightPage" "/out:$exe" $source
if ($LASTEXITCODE -ne 0) { throw 'Could not compile the Windows launcher.' }
Write-Host "Built $exe"
