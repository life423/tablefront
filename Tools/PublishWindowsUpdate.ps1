param(
    [Parameter(Mandatory=$true)][string]$InstallerPath,
    [Parameter(Mandatory=$true)][ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')][string]$Version,
    [Parameter(Mandatory=$true)][ValidateSet('preview','stable')][string]$Channel,
    [Parameter(Mandatory=$true)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]*$')][string]$ReleaseTag,
    [Parameter(Mandatory=$true)][string]$NotesFile,
    [string]$Title,
    [string]$PrivateKeyPath=(Join-Path $env:LOCALAPPDATA 'Codex\Signing\Tablefront-Updates\private-key.xml')
)
$ErrorActionPreference='Stop'
$repoRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
Push-Location $repoRoot
try {
    if((git branch --show-current).Trim() -ne 'main' -or (git status --porcelain)){throw 'Commit and push the tested release source on a clean main checkout first.'}
    $commit=(git rev-parse HEAD).Trim()
    $remote=(git ls-remote origin refs/heads/main)
    if($LASTEXITCODE -ne 0 -or ($remote -split '\s+')[0] -ne $commit){throw 'Local main must match GitHub main before publishing.'}
    $installer=Get-Item -LiteralPath $InstallerPath
    if($installer.Name -cne "Tablefront-Setup-v$Version.exe"){throw 'Installer filename does not match the release version.'}
    $notes=(Resolve-Path -LiteralPath $NotesFile).Path
    $notesText=Get-Content -LiteralPath $notes -Raw
    if($notesText -match '(?m)^#\s+'){throw 'GitHub supplies the release title. Remove H1 headings from the release notes body; use H2 subsections.'}
    $downloadLinks=[regex]::Matches($notesText,'https://github\.com/life423/tablefront/releases/download/[^\s)<>]+')
    $expectedDownload="https://github.com/life423/tablefront/releases/download/$ReleaseTag/$($installer.Name)"
    if($downloadLinks.Count -ne 1 -or $downloadLinks[0].Value -cne $expectedDownload){throw 'Release notes must contain exactly one download link, pointing to this release installer.'}
    if([string]::IsNullOrWhiteSpace($Title)){$Title="Tablefront $Version"}
    $private=(Resolve-Path -LiteralPath $PrivateKeyPath).Path
    # Fail before publication if the durable release key is unavailable or wrong.
    $rsa=[Security.Cryptography.RSACryptoServiceProvider]::new()
    $rsa.PersistKeyInCsp=$false
    try {
        $rsa.FromXmlString([IO.File]::ReadAllText($private))
        if($rsa.PublicOnly -or $rsa.ToXmlString($false) -cne [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Updates\PublicKey.xml'))){throw 'The signing key does not match the installed updater trust key.'}
    } finally {$rsa.Dispose()}
    $hash=(Get-FileHash -LiteralPath $installer.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $checksum=Join-Path $installer.DirectoryName "SHA256SUMS-v$Version.txt"
    [IO.File]::WriteAllText($checksum,($hash+' *'+$installer.Name+[Environment]::NewLine),[Text.Encoding]::ASCII)
    $arguments=@('release','create',$ReleaseTag,($installer.FullName+'#Windows app installer (.exe) - automatic updates'),($checksum+'#Installer checksum'),'--repo','life423/tablefront','--target',$commit,'--title',$Title,'--notes-file',$notes)
    if($Channel -eq 'preview'){$arguments+=@('--prerelease','--latest=false')}else{$arguments+='--latest'}
    & gh @arguments
    if($LASTEXITCODE -ne 0){throw 'Release publication failed; the existing update feed was not changed.'}
    & (Join-Path $PSScriptRoot 'Updates\WriteUpdateFeed.ps1') -InstallerPath $installer.FullName -Version $Version -Channel $Channel -ReleaseTag $ReleaseTag -PrivateKeyPath $private
    $feed="Updates/$Channel.json"
    git add -- $feed
    if($LASTEXITCODE -ne 0){throw 'Could not stage the signed update feed.'}
    git commit -m "Publish signed $Channel update feed for $Version"
    if($LASTEXITCODE -ne 0){throw 'Could not commit the signed update feed.'}
    git push origin main
    if($LASTEXITCODE -ne 0){throw 'The release is published; push the signed feed commit to enable automatic delivery.'}
    Write-Output "Published $ReleaseTag and enabled the signed $Channel update feed."
} finally {Pop-Location}
