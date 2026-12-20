# SPDX-License-Identifier: GPL-3.0-or-later
# Compiler-free installation from a versioned, checksum-pinned release asset.
[CmdletBinding()]
param([string]$Archive,[string]$Sha256,[string]$Destination,[string]$PreviousPackage,[switch]$CheckOnly)
$ErrorActionPreference='Stop'
if (-not [Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    throw 'Use 64-bit PowerShell on x64 Windows.'
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$manifestPath=Join-Path $PSScriptRoot 'windows-release.json'
if (-not $Archive) {
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw 'No Windows binary release has been published yet. For a local candidate, provide -Archive and its verified -Sha256.' }
    $release=Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($release.tag -cnotmatch '^v(?<version>[0-9]+\.[0-9]+\.[0-9]+)-windows$') { throw 'Invalid Windows release tag.' }
    $releaseVersion = $Matches['version']
    if ($release.asset -cne "seIME-$releaseVersion-windows-x64.zip" -or $release.sha256 -notmatch '^[0-9a-fA-F]{64}$') { throw 'Invalid Windows release manifest.' }
    if ($Sha256 -and $Sha256 -ne $release.sha256) { throw 'SHA-256 does not match the tracked release manifest.' }
    $Sha256=$release.sha256
    $cache=Join-Path $PSScriptRoot 'build/release-downloads'
    New-Item -ItemType Directory -Path $cache -Force | Out-Null
    $Archive=Join-Path $cache $release.asset
    if (-not (Test-Path -LiteralPath $Archive -PathType Leaf) -or (Get-FileHash -LiteralPath $Archive).Hash -ne $Sha256) {
        $pending=$Archive+'.part'
        $url="https://github.com/klmn4117/seIME/releases/download/$($release.tag)/$($release.asset)"
        & curl.exe --fail --location --proto '=https' --silent --show-error --retry 3 --max-time 1800 $url -o $pending
        if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $pending).Hash -ne $Sha256) { throw 'Failed to download or verify seIME.' }
        Move-Item -LiteralPath $pending -Destination $Archive -Force
    }
}
if ($Sha256 -notmatch '^[0-9a-fA-F]{64}$') { throw 'Provide the independently verified SHA-256 for a local ZIP.' }
$Archive=(Resolve-Path -LiteralPath $Archive).ProviderPath
if ((Get-FileHash -LiteralPath $Archive).Hash -ne $Sha256) { throw 'seIME archive SHA-256 does not match.' }
if (-not $Destination) {
    $Destination=Join-Path $env:LOCALAPPDATA ('seIME/Packages/'+$Sha256.Substring(0,12).ToLowerInvariant())
}
$Destination=[IO.Path]::GetFullPath($Destination)
$reuse=Test-Path -LiteralPath $Destination
if ($reuse -and (-not (Test-Path -LiteralPath $Destination -PathType Container) -or ((Get-Item -LiteralPath $Destination -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -or (Get-ChildItem -LiteralPath $Destination -Recurse -Force -Attributes ReparsePoint | Select-Object -First 1))) {
    throw 'Existing install path contains a junction or is not a normal directory.'
}
$parent=Split-Path -LiteralPath $Destination
if (-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
$item=Get-Item -LiteralPath $parent -Force
while ($item) {
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Choose an install path without a junction or symbolic link.' }
    $item=$item.Parent
}
$zip=[IO.Compression.ZipFile]::OpenRead($Archive)
try {
    $seen=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach($entry in $zip.Entries) {
        $name=$entry.FullName.Replace([char]92,[char]47).TrimEnd('/')
        $parts=$name.Split('/')
        if (-not $name -or $parts[0] -cne 'seIME-windows-x64' -or @($parts | Where-Object { $_ -in @('','.','..') -or $_ -match '[:<>|?*"\x00-\x1f]' -or $_ -match '[. ]$' }).Count -or -not $seen.Add($name)) {
            throw 'Unexpected archive member; extraction refused.'
        }
        $property=$entry.PSObject.Properties['ExternalAttributes']
        if ($property -and (($property.Value -shr 16) -band 0xF000) -eq 0xA000) { throw 'Symbolic links are not allowed in seIME archives.' }
        if ($reuse -and $entry.Name) {
            $file=Join-Path $Destination $name
            if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or (Get-Item -LiteralPath $file).Length -ne $entry.Length) { throw "Existing package does not match the ZIP: $name" }
            $stream=$entry.Open()
            try { $expected=(Get-FileHash -InputStream $stream).Hash } finally { $stream.Dispose() }
            if ((Get-FileHash -LiteralPath $file).Hash -ne $expected) { throw "Existing package does not match the ZIP: $name" }
        }
    }
    if ($reuse) {
        foreach ($file in (Get-ChildItem -LiteralPath $Destination -Recurse -Force -File)) {
            $name=$file.FullName.Substring($Destination.TrimEnd([char]92).Length+1).Replace([char]92,[char]47)
            if (-not $seen.Contains($name)) { throw "Unexpected file in existing install: $name" }
        }
    }
} finally { $zip.Dispose() }
if (-not $reuse) { [IO.Compression.ZipFile]::ExtractToDirectory($Archive,$Destination) }
$package=Join-Path $Destination 'seIME-windows-x64'
$install=Join-Path $package 'Install-seIME.ps1'
if (-not (Test-Path -LiteralPath $install -PathType Leaf)) { throw 'Installer is absent from the verified package.' }
& $install -CheckOnly:$CheckOnly -PreviousPackage $PreviousPackage
Write-Host "seIME package: $package"
