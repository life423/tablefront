param(
    [Parameter(Mandatory=$true)][string]$InstallerPath,
    [Parameter(Mandatory=$true)][ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')][string]$Version,
    [Parameter(Mandatory=$true)][ValidateSet('preview','stable')][string]$Channel,
    [Parameter(Mandatory=$true)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]*$')][string]$ReleaseTag,
    [Parameter(Mandatory=$true)][string]$ValidationReceiptPath,
    [string]$BuildReceiptPath,
    [switch]$Resume,
    [string]$PrivateKeyPath=(Join-Path $env:LOCALAPPDATA 'Codex\Signing\Tablefront-Updates\private-key.xml')
)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot '..\ReleasePackage.psm1') -Force
$repoRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$package=Get-ReleasePreflight -RepoRoot $repoRoot -InstallerPath $InstallerPath -Version $Version -Channel $Channel -ReleaseTag $ReleaseTag -BuildReceiptPath $BuildReceiptPath -ValidationReceiptPath $ValidationReceiptPath -PrivateKeyPath $PrivateKeyPath -Resume:$Resume
$release=Get-ReleaseRemote $repoRoot $ReleaseTag $package.SourceCommit
if($null -eq $release){throw 'Publish the verified release and installer before signing its feed.'}
Assert-ReleaseAsset $release $package
$changed=Save-ReleaseFeed $repoRoot $package
[pscustomobject]@{Channel=$Channel;Version=$Version;Feed=(Join-Path $repoRoot $package.FeedPath);InstallerSHA256=$package.Hash;SignatureVerified=$true;Changed=$changed}
