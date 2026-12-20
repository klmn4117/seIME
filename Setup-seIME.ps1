# SPDX-License-Identifier: GPL-3.0-or-later
# Run as the ordinary user. This builds locally and never selects an input source.
[CmdletBinding()]
param([switch]$Register, [string]$Python, [string]$Bazelisk, [string]$MozcBuildRoot, [switch]$CheckDependencies, [switch]$BuildMozcFromSource)
$ErrorActionPreference = 'Stop'
if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -ne 'X64' -or -not [Environment]::Is64BitProcess) {
    throw 'Use 64-bit PowerShell on Windows x64.'
}
$root = $PSScriptRoot
$package = Join-Path $root 'build/seIME-windows-x64'
$vsInstall = & (Join-Path $root 'tools/Initialize-seIMEVisualStudio.ps1') -CheckOnly:$CheckDependencies -NeedATL:$BuildMozcFromSource
if ($CheckDependencies) { Write-Host 'Visual Studio Build Tools prerequisites are installed.'; return }
if ($BuildMozcFromSource) {
if ($MozcBuildRoot) {
    if (-not (Test-Path -LiteralPath $MozcBuildRoot -PathType Container)) { throw 'The -MozcBuildRoot directory must exist.' }
    $MozcBuildRoot = (Resolve-Path -LiteralPath $MozcBuildRoot).ProviderPath
    if ($MozcBuildRoot -match '[^\x20-\x7e]') { throw 'Pass a private ASCII directory for -MozcBuildRoot.' }
} else {
    $MozcBuildRoot = & (Join-Path $root 'tools/Resolve-seIMEMozcWorkspace.ps1') -BuildRoot (Join-Path $root 'build')
}
}
$tools = & (Join-Path $root 'tools/Initialize-seIMEWindowsTools.ps1') -ToolRoot (Join-Path $root 'build/toolchain') -Python $Python -Bazelisk $Bazelisk -NeedMozcTools:$BuildMozcFromSource
$node=$tools.Node
$dotnet=$tools.Dotnet
$Python=$tools.Python
$Bazelisk=$tools.Bazelisk
$env:PATH=(Split-Path -Parent $node)+';'+(Split-Path -Parent $dotnet)+';'+$env:PATH
$env:DOTNET_CLI_TELEMETRY_OPTOUT='1'
$env:DOTNET_GENERATE_ASPNET_CERTIFICATE='false'
$env:DOTNET_CLI_HOME=Join-Path $root 'build/toolchain/dotnet-home'
$mozc = Join-Path $package 'mozc'
$e5 = Join-Path $mozc 'e5'
$assets = Join-Path $e5 'assets'
New-Item -ItemType Directory -Force -Path $assets | Out-Null
$runtimeSource = Join-Path $root 'runtime/e5'
foreach ($file in @('worker.mjs')) {
    Copy-Item -LiteralPath (Join-Path $runtimeSource $file) -Destination $e5 -Force
}
Copy-Item -LiteralPath $node -Destination (Join-Path $e5 'node.exe') -Force
$revision = 'https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3'
$assetList = @(
    @('onnx/model.onnx','model.onnx','CA456C06B3A9505DDFD9131408916DD79290368331E7D76BB621F1CBA6BC8665'),
    @('tokenizer.json','tokenizer.json','0B44A9D7B51C3C62626640CDA0E2C2F70FDACDC25BBBD68038369D14EBDF4C39'),
    @('tokenizer_config.json','tokenizer_config.json','A1D6BC8734A6F635DC158508BEF000F8E2E5A759C7D92F984B2C86E5FF53425B'),
    @('README.md','README.md','0038DE97AEE16258CECBAD7FFDA4B4FEBD6953E747A00E0DDBC8E6ED241E9C1C')
)
foreach ($asset in $assetList) {
    $target = Join-Path $assets $asset[1]
    if ((Test-Path -LiteralPath $target) -and (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -eq $asset[2]) { continue }
    if ($asset[1] -eq 'model.onnx') {
        & (Join-Path $root 'tools/Fetch-seIMELargeAsset.ps1') -Url "$revision/$($asset[0])" -Target $target -Size 470268510 -Hash $asset[2]
        continue
    }
    $pending = $target + '.download'
    curl.exe --fail --location --silent --show-error --retry 2 --max-time 900 "$revision/$($asset[0])" -o $pending
    if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $pending -Algorithm SHA256).Hash -ne $asset[2]) {
        throw "Could not download and verify $($asset[1])."
    }
    Move-Item -LiteralPath $pending -Destination $target -Force
}
& (Join-Path $root 'tools/Initialize-seIMEE5Windows.ps1') -Cache (Join-Path $root 'build/toolchain/downloads') -Destination (Join-Path $e5 'node_modules')
$readiness = '{"id":"probe","op":"ping"}' | & (Join-Path $e5 'node.exe') (Join-Path $e5 'worker.mjs')
if ($LASTEXITCODE -ne 0 -or -not (($readiness | ConvertFrom-Json).ready)) {
    throw 'The offline E5 worker did not initialize.'
}

if ($BuildMozcFromSource) {
$oldExtraDictionary = $env:MELTYPE_UT_DICTIONARY
try {
    $env:MELTYPE_UT_DICTIONARY = $null
    & (Join-Path $root 'native/mozc/Build-MozcHelper.ps1') -MozcSource (Join-Path $MozcBuildRoot 'mozc-source') -BazelOutputUserRoot (Join-Path $MozcBuildRoot 'bazel') -Python $Python -Bazelisk $Bazelisk -VcPath (Join-Path $vsInstall 'VC')
} finally {
    $env:MELTYPE_UT_DICTIONARY = $oldExtraDictionary
}
if (-not $?) { throw 'Mozc helper build failed.' }
Get-ChildItem -LiteralPath (Join-Path $root 'native/mozc/bin') -File | Where-Object { $_.Name -notmatch '\.(pdb|log)$' } |
    Copy-Item -Destination $mozc -Force
} else {
    & (Join-Path $root 'tools/Initialize-seIMEPrebuiltMozc.ps1') -Cache (Join-Path $root 'build/toolchain/downloads') -Destination $mozc
}
if (-not (Test-Path -LiteralPath (Join-Path $mozc 'meltype_mozc_helper.exe'))) { throw 'Missing compiled Mozc helper.' }
& $dotnet publish (Join-Path $root 'src/Meltype.Windows/Meltype.Windows.csproj') -c Release -r win-x64 --self-contained true -p:DebugType=None -p:Version=1.0.0 -p:IncludeSourceRevisionInInformationalVersion=false -o $package
if ($LASTEXITCODE -ne 0) { throw 'Windows companion build failed.' }
& (Join-Path $root 'native/tip/build.ps1') -Architectures x64,x86 -OriginalImeStrictTrial
if (-not $?) { throw 'TSF bridge build failed.' }
$tip = Join-Path $package 'tip'
foreach ($arch in @('x64','x86')) {
    $out = Join-Path $tip $arch
    New-Item -ItemType Directory -Force -Path $out | Out-Null
    foreach ($file in @('MeltypeTip.dll','MeltypeTipImpl.dll','MeltypeTip.dll.sha256','MeltypeTipImpl.dll.sha256')) {
        Copy-Item -LiteralPath (Join-Path $root "native/tip/bin-originalime/$arch/$file") -Destination $out -Force
    }
}
New-Item -ItemType File -Path (Join-Path $tip 'OriginalIME.StrictTip') -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $root 'LICENSE'),(Join-Path $root 'NOTICE.md'),(Join-Path $root 'THIRD-PARTY-NOTICES.md'),(Join-Path $root 'docs/SEIME_SEED_VOCABULARY.md'),(Join-Path $root 'docs/WINDOWS_BUILD_PROVENANCE.md') -Destination $package -Force
Copy-Item -LiteralPath (Join-Path $runtimeSource 'licenses') -Destination $e5 -Recurse -Force
Copy-Item -LiteralPath (Join-Path $root 'tools/Install-Prebuilt-seIME.ps1') -Destination (Join-Path $package 'Install-seIME.ps1') -Force
Copy-Item -LiteralPath (Join-Path $root 'tools/register-originalime-native-trial.ps1') -Destination $package -Force
Set-Content -LiteralPath (Join-Path $package 'Start-seIME.cmd') -Encoding Ascii -Value @('@echo off','start "" "%~dp0Meltype.exe" --originalime-native --e5-monitor')
Copy-Item -LiteralPath (Join-Path $root 'runtime/windows-notices') -Destination $package -Recurse -Force
Write-Host "Built seIME at $package"
if ($Register) {
    & (Join-Path $package 'Install-seIME.ps1')
}
Write-Host 'Start Meltype.exe --originalime-native --e5-monitor as the ordinary user. Select the new input method manually.'
