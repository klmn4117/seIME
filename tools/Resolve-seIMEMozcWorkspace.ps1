# SPDX-License-Identifier: GPL-3.0-or-later
param([Parameter(Mandatory)][string]$BuildRoot)
$ErrorActionPreference = 'Stop'
if ($BuildRoot -notmatch '[^\x20-\x7e]') { return $BuildRoot }
$parent = [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
if (-not $parent -or $parent -match '[^\x20-\x7e]') { throw 'Pass -MozcBuildRoot with a short private ASCII path for Bazel.' }
$parent = (Resolve-Path -LiteralPath $parent).ProviderPath
$owner = [Security.Principal.WindowsIdentity]::GetCurrent().User
$system = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
$admins = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
$allowed = @($owner.Value,$system.Value,$admins.Value)
New-Item -ItemType Directory -Path $BuildRoot -Force | Out-Null
$pointer = Join-Path $BuildRoot 'mozc-workspace.txt'
if (Test-Path -LiteralPath $pointer -PathType Leaf) {
    $name = (Get-Content -LiteralPath $pointer -Raw).Trim()
    if ($name -notmatch '^seime-mozc-[0-9a-f]{32}$') { throw 'Invalid saved Mozc workspace name.' }
} else {
    $name = 'seime-mozc-' + [Guid]::NewGuid().ToString('N')
}
$work = Join-Path $parent $name
if (-not (Test-Path -LiteralPath $work)) {
    New-Item -ItemType Directory -Path $work | Out-Null
    $acl = Get-Acl -LiteralPath $work
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($rule in @($acl.Access)) { $acl.RemoveAccessRuleAll($rule) }
    foreach ($sid in @($owner,$system,$admins)) {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    }
    Set-Acl -LiteralPath $work -AclObject $acl
}
$item = Get-Item -LiteralPath $work -Force
if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'The Mozc workspace is not a normal directory.' }
$acl = Get-Acl -LiteralPath $work
$unsafe = @($acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]) | Where-Object { $_.IdentityReference.Value -notin $allowed })
if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $owner.Value -or -not $acl.AreAccessRulesProtected -or $unsafe.Count) {
    throw 'The saved Mozc workspace is not private to this Windows account. Use a separate private directory via -MozcBuildRoot.'
}
Set-Content -LiteralPath $pointer -Value $name -Encoding ascii
return $work
