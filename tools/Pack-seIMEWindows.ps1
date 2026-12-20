# SPDX-License-Identifier: GPL-3.0-or-later
# Pack the runtime produced by Setup-seIME.ps1 without build-only artifacts.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Package,[Parameter(Mandatory)][string]$Archive)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$root=(Resolve-Path -LiteralPath $Package).ProviderPath
$item=Get-Item -LiteralPath $root -Force
while ($item) {
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'Cannot pack runtime through a junction or symbolic link.'}
    $item=$item.Parent
}
$target=[IO.Path]::GetFullPath($Archive)
if (Test-Path -LiteralPath $target) {throw 'Choose a new ZIP output path.'}
if ($target.StartsWith($root+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'The output archive must be outside the runtime directory.'
}
foreach ($required in 'Meltype.exe','Install-seIME.ps1','Start-seIME.cmd','LICENSE','THIRD-PARTY-NOTICES.md',
    'mozc/meltype_mozc_helper.exe','mozc/e5/assets/model.onnx','tip/x64/MeltypeTip.dll','tip/x86/MeltypeTip.dll') {
    if (-not (Test-Path -LiteralPath (Join-Path $root $required) -PathType Leaf)) {throw "Missing runtime file: $required"}
}
$out=[IO.Compression.ZipFile]::Open($target,[IO.Compression.ZipArchiveMode]::Create)
try {
    $dirs=[Collections.Generic.Stack[string]]::new()
    $dirs.Push($root)
    while($dirs.Count) {
        foreach($f in Get-ChildItem -LiteralPath ($dirs.Pop()) -Force) {
            $rel=$f.FullName.Substring($root.Length+1).Replace([char]92,[char]47)
            if ($rel -match '^mozc/e5/node_modules/(?:\.bin|\.pnpm)(?:/|$)' -or
                $rel -match '^mozc/e5/node_modules/.*\.(?:gitattributes|gitignore|travis\.yml|editorconfig|eslintrc(?:\.json)?|npmignore|nycrc|flowconfig|npmpackagejsonlintrc\.json|releaserc\.json)$' -or
                $rel -match '^mozc/e5/node_modules/\.(?:modules\.yaml|pnpm-workspace-state-v1\.json)$' -or
                $rel -match '^mozc/e5/node_modules/.*/(?:test|tests|__tests__|\.github)(?:/|$)') { continue }
            if ($f.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw "Unexpected runtime redirect: $rel"}
            if ($rel -match '(?:^|/)(?:\.git|\.env|__pycache__)(?:/|$)|\.(?:pdb|log|sqlite|db|bak|pfx|key)$' -or
                $rel -match '^mozc/(?:msvcp140|vcruntime140(?:_1)?)\.dll$' -or
                $rel -match '^mozc/e5/node_modules/onnxruntime-node/bin/napi-v6/(?:darwin|linux|win32/arm64)(?:/|$)' -or
                ($rel -match '^mozc/e5/node_modules/tokenizers/.*\.node$' -and $f.Name -cne 'tokenizers.win32-x64-msvc.node')) {
                throw "Unexpected non-distribution file: $rel"
            }
            if($f.PSIsContainer){$dirs.Push($f.FullName); continue}
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($out,$f.FullName,
                ('seIME-windows-x64/'+$rel),[IO.Compression.CompressionLevel]::Optimal)
        }
    }
} catch {
    $out.Dispose()
    Remove-Item -LiteralPath $target -Force
    throw
} finally { $out.Dispose() }
Get-FileHash -LiteralPath $target -Algorithm SHA256
