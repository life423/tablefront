param(
    [Parameter(Mandatory=$true)][string]$InstallerPath,
    [Parameter(Mandatory=$true)][ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')][string]$Version,
    [Parameter(Mandatory=$true)][ValidateSet('preview','stable')][string]$Channel,
    [Parameter(Mandatory=$true)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]*$')][string]$ReleaseTag,
    [Parameter(Mandatory=$true)][string]$NotesFile,
    [Parameter(Mandatory=$true)][string]$ValidationReceiptPath,
    [string]$BuildReceiptPath,
    [string]$Title,
    [switch]$Resume,
    [string]$PrivateKeyPath=(Join-Path $env:LOCALAPPDATA 'Codex\Signing\Tablefront-Updates\private-key.xml')
)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'ReleasePackage.psm1') -Force
$repoRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$preflight=@{RepoRoot=$repoRoot;InstallerPath=$InstallerPath;Version=$Version;Channel=$Channel;ReleaseTag=$ReleaseTag;BuildReceiptPath=$BuildReceiptPath;ValidationReceiptPath=$ValidationReceiptPath;PrivateKeyPath=$PrivateKeyPath;Resume=$Resume}
# All local receipt, version, source, key, remote-main and CI gates precede GitHub mutation.
$package=Get-ReleasePreflight @preflight
$notes=(Resolve-Path -LiteralPath $NotesFile).Path
$notesText=Get-Content -LiteralPath $notes -Raw
if($notesText -match '(?m)^#\s+'){throw 'GitHub supplies the release title. Remove H1 headings from the release notes body; use H2 subsections.'}
$downloadLinks=[regex]::Matches($notesText,'https://github\.com/life423/tablefront/releases/download/[^\s)<>]+')
if($downloadLinks.Count -ne 1 -or $downloadLinks[0].Value -cne $package.Url){throw 'Release notes must contain exactly one download link, pointing to this release installer.'}
if([string]::IsNullOrWhiteSpace($Title)){$Title="Tablefront $Version"}
$release=Get-ReleaseRemote $repoRoot $ReleaseTag $package.SourceCommit
$checksum=Join-Path ([IO.Path]::GetDirectoryName($package.Installer)) "SHA256SUMS-v$Version.txt"
$checksumText=$package.Hash+' *'+[IO.Path]::GetFileName($package.Installer)+[Environment]::NewLine
if($null -ne $release){
    if(-not $Resume){throw 'The release already exists. Inspect it and rerun with -Resume; existing assets are never replaced.'}
    Assert-ReleaseAsset $release $package
    $sum=@($release.assets|Where-Object name -CEQ ([IO.Path]::GetFileName($checksum)))
    $sumBytes=[Text.Encoding]::ASCII.GetBytes($checksumText)
    if($sum.Count -ne 1 -or $sum[0].size -ne $sumBytes.Length -or $sum[0].digest -cne ('sha256:'+(Get-ReleaseSHA256 $sumBytes))){throw 'Existing checksum asset does not match. Reconcile the interrupted release manually; no assets were replaced.'}
}else{
    if($Resume){throw 'No matching published release exists to resume. Review the state and publish normally.'}
    [IO.File]::WriteAllText($checksum,$checksumText,[Text.Encoding]::ASCII)
    $arguments=@('release','create',$ReleaseTag,($package.Installer+'#Windows app installer (.exe) - automatic updates'),($checksum+'#Installer checksum'),'--repo','life423/tablefront','--target',$package.SourceCommit,'--title',$Title,'--notes-file',$notes)
    if($Channel -eq 'preview'){$arguments+=@('--prerelease','--latest=false')}else{$arguments+='--latest'}
    $null=Invoke-ReleaseGh $arguments
}
# Revalidate unchanged local bytes, remote assets/tag/source, CI and feed before signing.
& (Join-Path $PSScriptRoot 'Updates\WriteUpdateFeed.ps1') -InstallerPath $package.Installer -Version $Version -Channel $Channel -ReleaseTag $ReleaseTag -BuildReceiptPath $BuildReceiptPath -ValidationReceiptPath $ValidationReceiptPath -PrivateKeyPath $PrivateKeyPath -Resume:$Resume
$diff=Get-ReleaseFeedChanges $repoRoot $package.FeedPath
if(-not $diff){Write-Output 'The exact signed release feed is already published; no feed commit or download version change was made.'; return}
$dirty=Invoke-ReleaseGit $repoRoot @('status','--porcelain','--untracked-files=all')
if(@($dirty -split "`n" | Where-Object {$_.Substring(3) -cne $package.FeedPath}).Count){throw 'Other work changed during publication. Leave it intact and resume from a checkout containing only the expected signed feed change.'}
$null=Invoke-ReleaseGit $repoRoot @('add','--',$package.FeedPath)
$null=Invoke-ReleaseGit $repoRoot @('commit','-m',"Publish signed $Channel update feed for $Version")
try {$null=Invoke-ReleaseGit $repoRoot @('push','origin','main')} catch {throw 'The verified release and local feed commit exist, but push failed. Inspect the feed-only commit and origin/main, reconcile any newer feed, then push normally; do not force-push or reset.'}
Write-Output "Published $ReleaseTag and enabled the signed $Channel update feed."
