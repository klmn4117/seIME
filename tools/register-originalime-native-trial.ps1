# SPDX-License-Identifier: GPL-3.0-or-later
# Run elevated only to register/unregister the distinct, verified OriginalIME TIP.
# Does not edit the current user's language list, default IME, upstream Meltype, or startup.
param([string]$Package, [switch]$Unregister, [string]$AuditLog, [string]$PreviousPackage)
$ErrorActionPreference='Stop'
$clsid='{EE7DA425-D9FA-428E-8398-DB5D0E6AE1C5}'
if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne [Runtime.InteropServices.Architecture]::X64 -or -not [Environment]::Is64BitProcess) {
    throw 'Run from a 64-bit shell on x64 Windows.'
}
$principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'This registration requires Windows UAC.' }
$base=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine,[Microsoft.Win32.RegistryView]::Registry64)
try {
    $key=$base.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion')
    try { $programFiles=[string]$key.GetValue('ProgramFilesDir') } finally {$key.Dispose()}
} finally {$base.Dispose()}
if ([string]::IsNullOrWhiteSpace($programFiles)) { throw 'Could not resolve protected Program Files.' }
$root=[IO.Path]::GetFullPath((Join-Path $programFiles 'OriginalIME\NativeTrial\tip'))
$windows=[Environment]::GetFolderPath('Windows')
$commands=@{x64=(Join-Path $windows 'System32\regsvr32.exe'); x86=(Join-Path $windows 'SysWOW64\regsvr32.exe')}
$views=@{x64=[Microsoft.Win32.RegistryView]::Registry64; x86=[Microsoft.Win32.RegistryView]::Registry32}

function LogResult([string]$message) {
    Write-Output $message
    if ($AuditLog) { try { Add-Content -LiteralPath $AuditLog -Value $message -Encoding UTF8 } catch { } }
}
function Read-Registration([string]$arch) {
    $machine=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine,$views[$arch])
    try {
        $entry=$machine.OpenSubKey("SOFTWARE\Classes\CLSID\$clsid\InprocServer32")
        if ($entry) { try { return [string]$entry.GetValue('') } finally {$entry.Dispose()} }
    } finally {$machine.Dispose()}
    return ''
}
function Invoke-Registration([string]$arch,[string]$dll,[bool]$remove) {
    $argsForRegister=@('/s')
    if ($remove) {$argsForRegister+='/u'}
    $argsForRegister+=('"' + $dll + '"')
    $process=Start-Process -FilePath $commands[$arch] -WindowStyle Hidden -ArgumentList $argsForRegister -PassThru -Wait
    if ($process.ExitCode -ne 0) { throw "OriginalIME registration failed for $arch, exit $($process.ExitCode)." }
}
function Require-NoRedirect([string]$path) {
    if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path -Force).Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
        throw 'The protected OriginalIME location unexpectedly contains a junction or symlink.'
    }
}
Require-NoRedirect (Join-Path $programFiles 'OriginalIME')
Require-NoRedirect (Split-Path $root -Parent)
Require-NoRedirect $root
if ($Unregister -and $PreviousPackage) { throw 'Choose either update or unregister, not both.' }
if ($Unregister) {
    foreach ($arch in 'x64','x86') {
        $expected=Join-Path $root "$arch\MeltypeTip.dll"
        $actual=Read-Registration $arch
        if ($actual -and -not [string]::Equals($actual,$expected,[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Refusing to unregister a DLL outside the known OriginalIME location.'
        }
        if ($actual) { Require-NoRedirect (Split-Path $expected -Parent); Require-NoRedirect $expected; Invoke-Registration $arch $expected $true }
    }
    LogResult 'Unregistered only the OriginalIME trial. The protected binaries were left in place.'
    exit 0
}
if ([string]::IsNullOrWhiteSpace($Package)) { throw 'Pass the verified native trial package.' }
$reuseUnregistered = -not $PreviousPackage -and (Test-Path -LiteralPath $root)
if (-not $PreviousPackage -and ((Read-Registration 'x64') -or (Read-Registration 'x86'))) {
    throw 'An OriginalIME registration already exists. Unregister it first, or supply the verified previous package for an update.'
}
$src=Join-Path (Resolve-Path -LiteralPath $Package).Path 'tip'
if (-not (Test-Path -LiteralPath (Join-Path $src 'OriginalIME.StrictTip') -PathType Leaf)) {
    throw 'This is not an OriginalIME strict native trial package.'
}
$hashes=@{}
foreach ($arch in 'x64','x86') {
    foreach ($file in 'MeltypeTip.dll','MeltypeTipImpl.dll') {
        $name="$arch\$file"
        $dll=Join-Path $src $name
        $sidecar="$dll.sha256"
        Require-NoRedirect $dll
        Require-NoRedirect $sidecar
        $expected=([IO.File]::ReadAllText($sidecar)).Trim()
        if ($expected -notmatch '^[A-Fa-f0-9]{64}$' -or
            (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash -ne $expected) {
            throw "Hash mismatch: $name."
        }
        $hashes[$name]=$expected.ToUpperInvariant()
    }
}
if ($PreviousPackage) {
    # Existing installations use an architecture-specific hash pointer. Check both
    # before staging, then swap only the pointers; never replace a loaded stub.
    $previous=Join-Path (Resolve-Path -LiteralPath $PreviousPackage).Path 'tip'
    $entries=@{}
    foreach ($arch in 'x64','x86') {
        $dir=Join-Path $root $arch
        $stub=Join-Path $dir 'MeltypeTip.dll'
        $pointer=Join-Path $dir 'MeltypeTipImpl.dll.sha256'
        $implRoot=Join-Path $dir 'impl'
        foreach ($path in @($dir,$stub,$pointer,$implRoot)) { Require-NoRedirect $path }
        if (-not [string]::Equals((Read-Registration $arch),$stub,[StringComparison]::OrdinalIgnoreCase)) {
            throw "Missing or unexpected protected registration: $arch."
        }
        $old=[IO.File]::ReadAllText($pointer).Trim().ToUpperInvariant()
        $oldManifest=Join-Path $previous "$arch\MeltypeTipImpl.dll.sha256"
        if ($old -notmatch '^[A-F0-9]{64}$' -or [IO.File]::ReadAllText($oldManifest).Trim().ToUpperInvariant() -ne $old) {
            throw "Installed build does not match PreviousPackage for $arch."
        }
        $oldDir=Join-Path $implRoot $old
        $oldDll=Join-Path $oldDir 'MeltypeTipImpl.dll'
        Require-NoRedirect $oldDir
        Require-NoRedirect $oldDll
        if ((Get-FileHash -LiteralPath $oldDll -Algorithm SHA256).Hash -ne $old -or
            (Get-FileHash -LiteralPath $stub -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath (Join-Path $previous "$arch\MeltypeTip.dll") -Algorithm SHA256).Hash) {
            throw "Installed binaries do not match PreviousPackage for $arch."
        }
        $hash=$hashes["$arch\MeltypeTipImpl.dll"]
        $newDir=Join-Path $implRoot $hash
        $newDll=Join-Path $newDir 'MeltypeTipImpl.dll'
        Require-NoRedirect $newDir
        Require-NoRedirect $newDll
        $entries[$arch]=@{ Pointer=$pointer; Old=$old; New=$hash; NewDir=$newDir; NewDll=$newDll }
    }
    foreach ($arch in 'x64','x86') {
        $entry=$entries[$arch]
        [IO.Directory]::CreateDirectory($entry.NewDir) | Out-Null
        if (-not (Test-Path -LiteralPath $entry.NewDll)) {
            [IO.File]::Copy((Join-Path $src "$arch\MeltypeTipImpl.dll"),$entry.NewDll,$false)
        }
        if ((Get-FileHash -LiteralPath $entry.NewDll -Algorithm SHA256).Hash -ne $entry.New) {
            throw "Protected updated binary does not match the validated package for $arch."
        }
    }
    function Set-Pointer([string]$pointer,[string]$hash) {
        $tmp=$pointer+'.'+[Guid]::NewGuid().ToString('N')+'.staged'
        try {
            [IO.File]::WriteAllText($tmp,$hash)
            # Windows PowerShell turns a null backup string into an empty path.
            # Use a unique temporary backup. The old DLL remains available for rollback.
            $backup=$tmp+'.bak'
            [IO.File]::Replace($tmp,$pointer,$backup)
            Remove-Item -LiteralPath $backup -ErrorAction SilentlyContinue
        } finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
        }
    }
    $advanced=[Collections.Generic.List[string]]::new()
    try {
        foreach ($arch in 'x64','x86') {
            $entry=$entries[$arch]
            if ([IO.File]::ReadAllText($entry.Pointer).Trim().ToUpperInvariant() -ne $entry.Old) {
                throw "Build pointer changed during update for $arch."
            }
            Set-Pointer $entry.Pointer $entry.New
            $advanced.Add($arch)
            if ([IO.File]::ReadAllText($entry.Pointer).Trim().ToUpperInvariant() -ne $entry.New) {
                throw "Could not verify updated pointer for $arch."
            }
        }
    } catch {
        foreach ($arch in $advanced) {
            $entry=$entries[$arch]
            try { Set-Pointer $entry.Pointer $entry.Old } catch { LogResult "Could not restore OriginalIME $arch pointer." }
        }
        throw
    }
    LogResult 'Updated both OriginalIME implementation pointers. Old builds and user settings were retained.'
    exit 0
}

if ($reuseUnregistered) {
    # Re-register only the byte-identical package; never replace a potentially loaded DLL.
    $retained = @{}
    foreach ($arch in 'x64','x86') {
        $dir = Join-Path $root $arch
        $stub = Join-Path $dir 'MeltypeTip.dll'
        $pointer = Join-Path $dir 'MeltypeTipImpl.dll.sha256'
        $implRoot = Join-Path $dir 'impl'
        $hash = $hashes["$arch\MeltypeTipImpl.dll"]
        $implDir = Join-Path $implRoot $hash
        $impl = Join-Path $implDir 'MeltypeTipImpl.dll'
        foreach ($path in @($dir,$stub,$pointer,$implRoot,$implDir,$impl)) { Require-NoRedirect $path }
        if (-not (Test-Path -LiteralPath $stub -PathType Leaf) -or
            -not (Test-Path -LiteralPath $pointer -PathType Leaf) -or
            -not (Test-Path -LiteralPath $impl -PathType Leaf) -or
            ([IO.File]::ReadAllText($pointer)).Trim().ToUpperInvariant() -cne $hash -or
            (Get-FileHash -LiteralPath $stub).Hash -cne $hashes["$arch\MeltypeTip.dll"] -or
            (Get-FileHash -LiteralPath $impl).Hash -cne $hash) {
            throw 'Retained seIME binaries differ from this package. Reinstall the matching version first; no protected files were changed.'
        }
        $retained[$arch] = $stub
    }
    $attempted = [Collections.Generic.List[string]]::new()
    try {
        foreach ($arch in 'x64','x86') {
            if (Read-Registration $arch) { throw "Registration changed during reinstall: $arch." }
            $attempted.Add($arch)
            Invoke-Registration $arch $retained[$arch] $false
            if (-not [string]::Equals((Read-Registration $arch),$retained[$arch],[StringComparison]::OrdinalIgnoreCase)) {
                throw "Windows did not enroll the retained $arch DLL."
            }
        }
    } catch {
        foreach ($arch in $attempted) {
            if ([string]::Equals((Read-Registration $arch),$retained[$arch],[StringComparison]::OrdinalIgnoreCase)) {
                try { Invoke-Registration $arch $retained[$arch] $true } catch { LogResult "Could not roll back the $arch registration." }
            }
        }
        throw
    }
    LogResult 'Re-registered the matching seIME binaries. User settings and protected files were not changed.'
    exit 0
}

$registered=[Collections.Generic.List[string]]::new()
try {
    # Native DLLs use the protected location only. Never install a system TIP pointing into Dev.
    foreach ($arch in 'x64','x86') {
        $dst=Join-Path $root $arch
        $hash=$hashes["$arch\MeltypeTipImpl.dll"]
        $to=Join-Path $dst "impl\$hash"
        [IO.Directory]::CreateDirectory($to) | Out-Null
        $stub=Join-Path $dst 'MeltypeTip.dll'
        $impl=Join-Path $to 'MeltypeTipImpl.dll'
        Copy-Item -LiteralPath (Join-Path $src "$arch\MeltypeTip.dll") -Destination $stub
        Copy-Item -LiteralPath (Join-Path $src "$arch\MeltypeTipImpl.dll") -Destination $impl
        if ((Get-FileHash -LiteralPath $stub -Algorithm SHA256).Hash -ne $hashes["$arch\MeltypeTip.dll"] -or
            (Get-FileHash -LiteralPath $impl -Algorithm SHA256).Hash -ne $hash) {
            throw 'Copied native binaries are not identical to the tested package.'
        }
        [IO.File]::WriteAllText((Join-Path $dst 'MeltypeTipImpl.dll.sha256'),$hash)
        $registered.Add($arch)
        Invoke-Registration $arch $stub $false
        if (-not [string]::Equals((Read-Registration $arch),$stub,[StringComparison]::OrdinalIgnoreCase)) {
            throw "Windows did not enroll the expected protected $arch DLL."
        }
    }
    LogResult 'OriginalIME registered side by side. User language list and defaults were not changed.'
} catch {
    foreach ($arch in $registered) {
        try { Invoke-Registration $arch (Join-Path $root "$arch\MeltypeTip.dll") $true } catch { LogResult "Could not roll back OriginalIME $arch registration." }
    }
    throw
}
