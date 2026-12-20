# SPDX-License-Identifier: GPL-3.0-or-later
[CmdletBinding()]
param([switch]$CheckOnly,[switch]$NeedATL)
$ErrorActionPreference = 'Stop'
$installerDir = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer'
$vswhere = Join-Path $installerDir 'vswhere.exe'
$vsMajor = '[17.0,18.0)'
$vcComponent = 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64'
$atlComponent = 'Microsoft.VisualStudio.Component.VC.ATL'
$sdkComponent = 'Microsoft.VisualStudio.Component.Windows11SDK.26100'
function Find-Vs2022([string[]]$Options) {
    if (Test-Path -LiteralPath $vswhere -PathType Leaf) {
        & $vswhere -latest -version $vsMajor @Options -property installationPath | Select-Object -First 1
    }
}
function Get-State {
    $install = Find-Vs2022 @('-products','*','-requires',$vcComponent)
    $sdkBase = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits/10'
    $sdkReady = @(Get-ChildItem -LiteralPath (Join-Path $sdkBase 'Include') -Directory -ErrorAction SilentlyContinue | Where-Object {
        (Test-Path (Join-Path $_.FullName 'um/Windows.h') -PathType Leaf) -and
        (Test-Path (Join-Path $sdkBase "Lib/$($_.Name)/um/x64/kernel32.lib") -PathType Leaf) -and
        (Test-Path (Join-Path $sdkBase "Lib/$($_.Name)/um/x86/kernel32.lib") -PathType Leaf)
    }).Count -gt 0
    $ready = $false
    if ($install) {
        $msvc = Get-ChildItem -Path (Join-Path $install 'VC/Tools/MSVC/*') -Directory |
            Where-Object { $_.Name -match '^\d+\.\d+\.\d+$' } |
            Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
        $ready = $msvc -and (Test-Path -LiteralPath (Join-Path $msvc.FullName 'atlmfc/include/atlbase.h') -PathType Leaf)
    }
    [pscustomobject]@{ Install=$install; ATL=$ready; SDK=$sdkReady }
}
$state = Get-State
if ($state.Install -and (-not $NeedATL -or $state.ATL) -and $state.SDK) { return $state.Install }
if ($CheckOnly) {
    throw "Missing Visual Studio Build Tools dependencies: MSVC=$([bool]$state.Install), ATL=$($state.ATL), Windows SDK=$($state.SDK). Run setup without -CheckDependencies to request installation."
}
$instance = $state.Install
if (-not $instance) { $instance = Find-Vs2022 @('-products','Microsoft.VisualStudio.Product.BuildTools') }
# Microsoft documents --wait on the bootstrapper, not the installed setup.exe.
$download = Join-Path ([IO.Path]::GetTempPath()) ('seime-vs-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $download | Out-Null
$bootstrapper = Join-Path $download 'vs_BuildTools.exe'
try {
    & curl.exe --fail --location --proto '=https' --silent --show-error --retry 2 --max-time 120 'https://aka.ms/vs/17/release/vs_BuildTools.exe' -o $bootstrapper
    if ($LASTEXITCODE -ne 0) { throw 'Could not download the official Visual Studio 2022 Build Tools installer.' }
    $signature = Get-AuthenticodeSignature -LiteralPath $bootstrapper
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(?:^|,\s*)O=Microsoft Corporation(?:,|$)') {
        throw 'The Visual Studio installer signature is not a valid Microsoft signature.'
    }
    $arguments = @('--wait','--passive','--norestart')
    if ($instance) { $arguments = @('modify','--installPath',('"{0}"' -f $instance)) + $arguments }
    if (-not $state.Install) { $arguments += @('--add','Microsoft.VisualStudio.Workload.VCTools','--add',$vcComponent) }
    if ($NeedATL -and -not $state.ATL) { $arguments += @('--add',$atlComponent) }
    if (-not $state.SDK) { $arguments += @('--add',$sdkComponent) }
    Write-Host 'Windows will ask for approval to install the missing Microsoft build tools. No automatic restart.'
    $result = Start-Process -FilePath $bootstrapper -Verb RunAs -ArgumentList $arguments -WorkingDirectory $download -WindowStyle Hidden -Wait -PassThru
    if ($result.ExitCode -eq 3010) { throw 'Visual Studio requires a restart. Restart Windows and rerun this same setup command.' }
    if ($result.ExitCode -ne 0) { throw "Visual Studio installation did not finish (exit $($result.ExitCode)). Rerun setup after resolving the installer message." }
} finally {
    if (Test-Path -LiteralPath $bootstrapper -PathType Leaf) { Remove-Item -LiteralPath $bootstrapper -Force }
    Remove-Item -LiteralPath $download -ErrorAction SilentlyContinue
}
$state = Get-State
if (-not ($state.Install -and (-not $NeedATL -or $state.ATL) -and $state.SDK)) { throw 'Visual Studio reported success, but the selected toolset still lacks MSVC, ATL, or the Windows SDK. See the Visual Studio Installer.' }
return $state.Install
