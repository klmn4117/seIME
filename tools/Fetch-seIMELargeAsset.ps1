# SPDX-License-Identifier: GPL-3.0-or-later
# Checksum-pinned, resumable downloads for packages that exceed proxy body limits.
param([string]$Url,[string]$Target,[long]$Size,[string]$Hash,[string]$Algorithm='SHA256')
$ErrorActionPreference='Stop'
if ((Test-Path -LiteralPath $Target) -and (Get-Item -LiteralPath $Target).Length -eq $Size -and (Get-FileHash -LiteralPath $Target -Algorithm $Algorithm).Hash -eq $Hash) { return }
$dir=$Target+'.ranges'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$block=8MB
$count=[int][Math]::Ceiling($Size/$block)
$parts=@(0..($count-1) | ForEach-Object -ThrottleLimit 6 -Parallel {
    $ErrorActionPreference='Stop'
    $i=$_
    $start=[long]$i*$using:block
    $total=$using:Size
    $end=[Math]::Min($total-1,$start+$using:block-1)
    $length=$end-$start+1
    $segment=Join-Path $using:dir ('{0:D5}.bin' -f $i)
    $headers=$segment+'.headers'
    $pattern='^Content-Range:\s*bytes '+$start+'-'+$end+'/'+$total+'\s*$'
    if (-not ((Test-Path -LiteralPath $segment) -and (Get-Item -LiteralPath $segment).Length -eq $length -and (Test-Path -LiteralPath $headers) -and (Select-String -LiteralPath $headers -Pattern $pattern -Quiet))) {
        $pending=$segment+'.part'
        $requestUrl=$using:Url
        & curl.exe --fail --location --silent --show-error --connect-timeout 12 --max-time 90 --retry 2 --range "$start-$end" -D $headers $requestUrl -o $pending
        if ($LASTEXITCODE -ne 0 -or (Get-Item -LiteralPath $pending).Length -ne $length -or -not (Select-String -LiteralPath $headers -Pattern $pattern -Quiet)) { throw "Range $i failed." }
        Move-Item -LiteralPath $pending -Destination $segment -Force
    }
    [pscustomobject]@{Index=$i;Path=$segment}
})
if ($parts.Count -ne $count) { throw 'Incomplete download. Rerun setup to resume verified chunks.' }
$combined=$Target+'.part'
$out=[IO.File]::Create($combined)
try {
    foreach ($piece in ($parts | Sort-Object Index)) {
        $inputStream=[IO.File]::OpenRead($piece.Path)
        try { $inputStream.CopyTo($out) } finally { $inputStream.Dispose() }
    }
} finally { $out.Dispose() }
if ((Get-Item -LiteralPath $combined).Length -ne $Size -or (Get-FileHash -LiteralPath $combined -Algorithm $Algorithm).Hash -ne $Hash) { throw 'Combined asset hash failed. Check or remove the indicated asset range cache before retrying.' }
Move-Item -LiteralPath $combined -Destination $Target -Force
