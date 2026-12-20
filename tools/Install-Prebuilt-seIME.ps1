# SPDX-License-Identifier: GPL-3.0-or-later
[CmdletBinding()]
param([switch]$CheckOnly,[string]$PreviousPackage)
$ErrorActionPreference='Stop'
$package=(Resolve-Path -LiteralPath $PSScriptRoot).ProviderPath
if (-not [Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    throw 'This package needs x64 Windows and 64-bit PowerShell.'
}
foreach ($file in 'Meltype.exe','mozc/meltype_mozc_helper.exe','mozc/e5/node.exe','mozc/e5/assets/model.onnx','tip/x64/MeltypeTip.dll','tip/x86/MeltypeTip.dll','register-originalime-native-trial.ps1') {
    if (-not (Test-Path -LiteralPath (Join-Path $package $file) -PathType Leaf)) { throw "Incomplete distribution package: $file." }
}

function Test-SeIMEVCRuntime {
    foreach ($name in 'msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll') {
        $path=Join-Path ([Environment]::SystemDirectory) $name
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-Item -LiteralPath $path).VersionInfo.FileVersionRaw -lt [version]'14.44.35211.0') { return $false }
    }
    return $true
}
function Install-SeIMEVCRuntime {
    if (Test-SeIMEVCRuntime) { return }
    $temp=Join-Path ([IO.Path]::GetTempPath()) ('seime-vcredist-'+[Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temp | Out-Null
    $file=Join-Path $temp 'vc_redist.x64.exe'
    try {
        & curl.exe --fail --location --proto '=https' --silent --show-error --retry 2 --max-time 300 'https://aka.ms/vc14/vc_redist.x64.exe' -o $file
        if ($LASTEXITCODE) { throw 'Could not download the Microsoft Visual C++ Redistributable.' }
        $sig=Get-AuthenticodeSignature -LiteralPath $file
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '(?:^|,\s*)O=Microsoft Corporation(?:,|$)') { throw 'Microsoft runtime installer signature verification failed.' }
        Write-Host 'Windows will ask for approval to install the official Microsoft Visual C++ runtime, not the compiler.'
        $result=Start-Process -FilePath $file -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ArgumentList '/install','/passive','/norestart'
        if ($result.ExitCode -in @(1641,3010)) { throw 'Microsoft Visual C++ runtime requests a restart. Rerun the seIME installer after restarting.' }
        if (-not (Test-SeIMEVCRuntime)) { throw "Compatible Microsoft Visual C++ runtime missing after setup (exit $($result.ExitCode))." }
    } finally {
        if (Test-Path -LiteralPath $file -PathType Leaf) { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
        Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue
    }
}

if ($CheckOnly) { Write-Host 'Windows seIME package layout verified. No changes made.'; return }
Install-SeIMEVCRuntime
$reg = Join-Path $package 'register-originalime-native-trial.ps1'
$shell = Join-Path $PSHOME $(if($PSVersionTable.PSEdition -eq 'Core'){'pwsh.exe'}else{'powershell.exe'})
$arguments = @('-NoProfile','-File',('"{0}"' -f $reg),'-Package',('"{0}"' -f $package))
if ($PreviousPackage) {
    $prior = (Resolve-Path -LiteralPath $PreviousPackage).ProviderPath
    $arguments += @('-PreviousPackage',('"{0}"' -f $prior))
}
$r = Start-Process -FilePath $shell -Verb RunAs -WindowStyle Hidden -ArgumentList $arguments -Wait -PassThru
if ($r.ExitCode -ne 0) { throw "TSF registration failed ($($r.ExitCode)). Existing settings were not selected by this script." }
Write-Host 'Registration complete. Launch Start-seIME.cmd as your normal user, then select seIME in the Windows input menu.'
