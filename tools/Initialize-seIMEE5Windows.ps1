# SPDX-License-Identifier: GPL-3.0-or-later
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Cache,[Parameter(Mandatory)][string]$Destination)
$ErrorActionPreference='Stop'

# Extract the needed JS and Windows x64 bindings from the exact upstream archives.
# No npm lifecycle hooks or bundled binaries for other platforms are installed.
$packages=@(
    @{Name='onnxruntime-node';Version='1.22.0';Integrity='QaAqr7PFekrmEsmu1rpw7OxJYyG+iACjNHoNtQIVt9Oh7st8WDPIIUe6KhF9l35HVJTJd9CV1rePoPmKhSV26g==';Files='^package/(?:dist/[A-Za-z0-9_./-]+\.(?:js|json)|bin/napi-v6/win32/x64/(?:onnxruntime_binding\.node|[A-Za-z0-9_.-]+\.dll)|package\.json|README\.md|LICEN[CS]E(?:\.txt)?|ThirdPartyNotices\.txt)$';Required=@('dist/index.js','bin/napi-v6/win32/x64/onnxruntime_binding.node','bin/napi-v6/win32/x64/onnxruntime.dll')},
    @{Name='onnxruntime-common';Version='1.22.0';Integrity='vcuaNWgtF2dGQu/EP5P8UI5rEPEYqXG2sPPe5j9lg2TY/biJF8eWklTMwlDO08iuXq48xJo0awqIpK5mPG+IxA==';Files='^package/(?:dist/[A-Za-z0-9_./-]+\.(?:js|json)|package\.json|README\.md|LICEN[CS]E(?:\.txt)?|ThirdPartyNotices\.txt)$';Required=@('dist/cjs/index.js','dist/cjs/package.json','dist/esm/index.js')},
    @{Name='tokenizers';Version='1.0.0';Integrity='RnXjmUj2nqnSC9ufkqzeOsKOTYITiUndUKUCgxEyHN05m5hynEnJiZRSymU2H2GpZwMrqK5sox91rHjMkKkcJQ==';Files='^package/(?:index\.js|tokenizers\.win32-x64-msvc\.node|package\.json|README\.md|LICEN[CS]E(?:\.txt)?)$';Required=@('index.js','tokenizers.win32-x64-msvc.node')}
)
$Destination=[IO.Path]::GetFullPath($Destination)
$parent=(Resolve-Path -LiteralPath (Split-Path $Destination -Parent)).ProviderPath
if ([IO.Path]::Combine($parent,'node_modules') -ne $Destination) {throw 'Expected the package-local node_modules path.'}
if(Test-Path -LiteralPath $Destination){
    throw 'A previous E5 build exists. Use a fresh build directory for a clean Windows runtime.'
}
New-Item -ItemType Directory -Path $Cache -Force | Out-Null
$temp=Join-Path $parent ('node-stage-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
foreach($pkg in $packages){
    $name=$pkg.Name
    $filename="$name-$($pkg.Version).tgz"
    $uri="https://registry.npmjs.org/$name/-/$filename"
    $archive=Join-Path $Cache $filename
    $digest=([BitConverter]::ToString([Convert]::FromBase64String($pkg.Integrity))).Replace('-','')
    if(!(Test-Path -LiteralPath $archive -PathType Leaf) -or (Get-FileHash -Algorithm SHA512 -LiteralPath $archive).Hash -cne $digest){
        $pending=$archive+'.part'
        & curl.exe --fail --location --proto '=https' --silent --show-error --retry 2 --max-time 900 $uri -o $pending
        if($LASTEXITCODE -or (Get-FileHash -Algorithm SHA512 -LiteralPath $pending).Hash -cne $digest){throw "Unverified Node dependency: $name"}
        Move-Item -LiteralPath $pending -Destination $archive -Force
    }
    $names=@(& tar.exe -tf $archive)
    if($LASTEXITCODE){throw "Failed to list $name"}
    $members=@($names | Where-Object {$_ -notmatch '(?:^|/)\.{1,2}(?:/|$)' -and $_ -cmatch $pkg.Files})
    if($members.Count -ne @($members | Sort-Object -Unique).Count -or 'package/package.json' -cnotin $members){throw "Unexpected members in $name"}
    foreach($required in $pkg.Required){if("package/$required" -cnotin $members){throw "Missing Windows runtime file in $name : $required"}}
    & tar.exe -xf $archive -C $temp -- @members
    if($LASTEXITCODE){throw "Failed to extract Windows members of $name"}
    $unpacked=Join-Path $temp 'package'
    if(Get-ChildItem -LiteralPath $unpacked -Force -Recurse -Attributes ReparsePoint | Select-Object -First 1){throw "Redirect in pinned npm package: $name"}
    Move-Item -LiteralPath $unpacked -Destination (Join-Path $temp $name)
}
Move-Item -LiteralPath $temp -Destination $Destination
