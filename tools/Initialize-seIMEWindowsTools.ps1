# SPDX-License-Identifier: GPL-3.0-or-later
# Downloads verified build tools into the clone's ignored build directory; no machine-level installations.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ToolRoot,[string]$Python,[string]$Bazelisk,[switch]$NeedMozcTools)
$ErrorActionPreference='Stop'
$cache=Join-Path $ToolRoot 'downloads'
New-Item -ItemType Directory -Path $cache -Force | Out-Null
function Get-Verified([string]$Url,[string]$Filename,[string]$Hash,[string]$Algorithm='SHA256', [long]$Size=0) {
    $path=Join-Path $cache $Filename
    if ((Test-Path -LiteralPath $path) -and (Get-FileHash -LiteralPath $path -Algorithm $Algorithm).Hash -eq $Hash) { return $path }
    if ($Size -gt 0) {
        & (Join-Path $PSScriptRoot 'Fetch-seIMELargeAsset.ps1') -Url $Url -Target $path -Size $Size -Hash $Hash -Algorithm $Algorithm
        if (-not (Test-Path -LiteralPath $path)) { throw "Missing verified large download: $Filename." }
        return $path
    }
    $pending=$path+'.part'
    & curl.exe --fail --location --silent --show-error --retry 2 --max-time 1200 $Url -o $pending
    if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $pending -Algorithm $Algorithm).Hash -ne $Hash) {
        throw "Download or verification failed: $Filename."
    }
    Move-Item -LiteralPath $pending -Destination $path -Force
    return $path
}
function Expand-Verified([string]$Archive,[string]$Dir,[string]$Entry) {
    $path=Join-Path $Dir $Entry
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        New-Item -ItemType Directory -Force -Path $Dir | Out-Null
        & tar.exe -xf $Archive -C $Dir
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Failed to unpack $Archive" }
    }
    return $path
}
$nodeArchive=Get-Verified 'https://nodejs.org/dist/v24.24.0/node-v24.24.0-win-x64.zip' 'node-win-x64.zip' '97CDE0E6F2BFC44422CDB37EA507CA06F257B8BD70852EE532D44684E46561FC'
$node=Expand-Verified $nodeArchive (Join-Path $ToolRoot 'node') 'node-v24.24.0-win-x64/node.exe'
$sdkArchive=Get-Verified 'https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/dotnet-sdk-11.0.101-win-x64.zip' 'dotnet-11.0.101.zip' '990AF75124D50732A6A9455CEF83ED6BDCCB47E46A0AEC558CDDEBCC7767EFB7E2D84E1464DBF14F9343D00FBBEE24AB43D3A82BE0752E0736103A6BE73D788F' 'SHA512' 337986752
$dotnet=Expand-Verified $sdkArchive (Join-Path $ToolRoot 'dotnet') 'dotnet.exe'
if ($NeedMozcTools -and -not $Python) {
    $pyArchive=Get-Verified 'https://api.nuget.org/v3-flatcontainer/python/3.13.11/python.3.13.11.nupkg' 'python-3.13.11.nupkg' '56060654F7A552992CF27F64AC427001446F2C3F15B6ACB41B1B8F38A75B5403'
    $Python=Expand-Verified $pyArchive (Join-Path $ToolRoot 'python') 'tools/python.exe'
}
if ($NeedMozcTools -and -not $Bazelisk) {
    $Bazelisk=Get-Verified 'https://github.com/bazelbuild/bazelisk/releases/download/v1.28.1/bazelisk-windows-amd64.exe' 'bazelisk.exe' 'B9D65A1F7C2D7AF885A96A4FD5AA36B40FB41816D30944390569EEF908BDC954'
}
[pscustomobject]@{Node=$node;Dotnet=$dotnet;Python=$Python;Bazelisk=$Bazelisk}
