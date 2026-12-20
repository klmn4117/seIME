# SPDX-License-Identifier: GPL-3.0-or-later
param([Parameter(Mandatory)][string]$Cache,[Parameter(Mandatory)][string]$Destination)
$ErrorActionPreference = 'Stop'
$archive = Join-Path $Cache 'Meltype-1.8.0-windows-portable.zip'
$hash = '607BE1B3E37466115D98C334BE7EF37991C48A2DF3CB9287DEBB899326AD201E'
if (-not (Test-Path -LiteralPath $archive -PathType Leaf) -or (Get-FileHash -LiteralPath $archive).Hash -ne $hash) {
    New-Item -ItemType Directory -Path $Cache -Force | Out-Null
    $temp = $archive + '.part'
    & curl.exe --fail --location --proto '=https' --silent --show-error --retry 3 --max-time 900 'https://github.com/meltype/Meltype/releases/download/v1.8.0/Meltype-1.8.0-windows-portable.zip' -o $temp
    if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $temp).Hash -ne $hash) { throw 'Could not download and verify the upstream Meltype archive.' }
    Move-Item -LiteralPath $temp -Destination $archive -Force
}
New-Item -ItemType Directory -Path $Destination -Force | Out-Null
$zip = [IO.Compression.ZipFile]::OpenRead($archive)
try {
    foreach($name in 'meltype_mozc_helper.exe','MOZC-CREDITS.html','MOZC-LICENSE.txt') {
        $entries = @($zip.Entries | Where-Object { $_.FullName.Replace([char]92,[char]47) -ceq "mozc/$name" })
        if ($entries.Count -ne 1) { throw "Expected exactly one mozc/$name in the upstream archive." }
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entries[0],(Join-Path $Destination $name),$true)
    }
} finally { $zip.Dispose() }
if ((Get-FileHash -LiteralPath (Join-Path $Destination 'meltype_mozc_helper.exe')).Hash -ne '24EB89D1D99A9A9BBAC9C4A1EF686EE648FD2531EEAF592956742D7352DAC4AB') { throw 'Could not verify Mozc helper.' }
Write-Host 'Using verified Mozc from the Meltype v1.8.0 portable release.'
