#requires -Version 7.0
[CmdletBinding()]
param(
    [string]$RepositoryRoot=([IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))),
    [string]$InstallationRoot=(Join-Path $env:LOCALAPPDATA 'TablefrontPreviewPublisher'),
    [string]$WorkingRoot=(Join-Path $env:USERPROFILE '.tfp'),
    [string]$PrivateKeyPath=(Join-Path $env:LOCALAPPDATA 'Codex\Signing\Tablefront-Updates\private-key.xml'),
    [string]$UnityCliPath,
    [string]$CompilerPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if (!$IsWindows) { throw 'The local preview publisher requires Windows.' }

function Assert-InstallOutsideRepository([string]$Path,[string]$Repository) {
    if (![IO.Path]::IsPathFullyQualified($Path)) { throw 'Publisher installation and key paths must be absolute.' }
    $full=[IO.Path]::GetFullPath($Path).TrimEnd('\')
    $repo=[IO.Path]::GetFullPath($Repository).TrimEnd('\')
    if ($full.Equals($repo,[StringComparison]::OrdinalIgnoreCase) -or
        $full.StartsWith($repo+'\',[StringComparison]::OrdinalIgnoreCase) -or
        $repo.StartsWith($full+'\',[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Keep the publisher installation and signing key outside the source repository.'
    }
    return $full
}
function Invoke-InstallGit([string[]]$Arguments) {
    $output=@(& git -C $repoRoot @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw ('Publisher installation Git check failed: '+($output -join ' ')) }
    return ($output -join "`n").TrimEnd()
}
function Get-InstallGitHubJson([string]$Path) {
    $output=@(& gh api --method GET $Path 2>&1)
    if ($LASTEXITCODE -ne 0) { throw ('Publisher installation GitHub read failed: '+($output -join ' ')) }
    return ($output -join "`n")|ConvertFrom-Json
}
function Resolve-InstallTool([string]$Path,[string]$Command,[string[]]$Candidates) {
    if ([string]::IsNullOrWhiteSpace($Path)) {
        $found=Get-Command $Command -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { $Path=$found.Source }
        else { $Path=$Candidates|Where-Object {Test-Path -LiteralPath $_ -PathType Leaf}|Select-Object -First 1 }
    }
    if ([string]::IsNullOrWhiteSpace($Path) -or !(Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Required local tool is missing: $Command. Supply its absolute path." }
    return (Resolve-Path -LiteralPath $Path).Path
}
function Write-InstallJson([string]$Path,$Value) {
    [IO.File]::WriteAllText($Path,($Value|ConvertTo-Json -Depth 10),[Text.UTF8Encoding]::new($false))
}

$repoRoot=(Resolve-Path -LiteralPath $RepositoryRoot).Path.TrimEnd('\')
$installRoot=Assert-InstallOutsideRepository $InstallationRoot $repoRoot
$private=Assert-InstallOutsideRepository $PrivateKeyPath $repoRoot
if (!(Test-Path -LiteralPath $private -PathType Leaf)) { throw 'The existing update signing key is missing; restore it securely before installing automatic publication. A new key is not generated.' }
$requiredModules=@('Tools/ReleasePackage.psm1','Tools/Automation/AutomaticPreviewPlan.psm1','Tools/Automation/PreviewCandidate.psm1','Tools/Automation/PreviewPackageGate.psm1')
$bundleFiles=@('InvokeAutomaticPreview.ps1','AutomaticPreviewPlan.psm1','PreviewCandidate.psm1','PreviewPackageGate.psm1','BuildPreviewPlayer.ps1')
foreach ($relative in @($requiredModules+@($bundleFiles|ForEach-Object {'Tools/Automation/'+$_})+'Tools/Updates/PublicKey.xml')) {
    if (!(Test-Path -LiteralPath (Join-Path $repoRoot $relative) -PathType Leaf)) { throw ('Required reviewed publisher module/tool is missing: '+$relative) }
}
$workingRoot=Assert-InstallOutsideRepository $WorkingRoot $repoRoot
$controllerRoot=Join-Path $installRoot 'controller'
$configPath=Join-Path $installRoot 'config.json'
$statePath=Join-Path $workingRoot 'state.json'
foreach ($existing in @($controllerRoot,$configPath,$statePath)) {
    if (Test-Path -LiteralPath $existing) { throw 'A controller/configuration or publication state already exists. Preserve it and use a separately reviewed controller upgrade; this installer never resets a release baseline or pending work.' }
}
$UnityCliPath=Resolve-InstallTool $UnityCliPath 'unity' @()
$CompilerPath=Resolve-InstallTool $CompilerPath 'ISCC.exe' @(
    (Join-Path $env:LOCALAPPDATA 'Codex\BuildTools\InnoSetup-7.1.1\Compiler\ISCC.exe'),
    (Join-Path $env:ProgramFiles 'Inno Setup 7\ISCC.exe'),
    (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 7\ISCC.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
)
Import-Module (Join-Path $repoRoot 'Tools/ReleasePackage.psm1') -Force
Import-Module (Join-Path $repoRoot 'Tools/Automation/PreviewCandidate.psm1') -Force
Import-Module (Join-Path $repoRoot 'Tools/Automation/AutomaticPreviewPlan.psm1') -Force
$actualRepoRoot=[IO.Path]::GetFullPath((Invoke-InstallGit @('rev-parse','--show-toplevel'))).TrimEnd('\')
if (!$actualRepoRoot.Equals($repoRoot,[StringComparison]::OrdinalIgnoreCase) -or (Invoke-InstallGit @('branch','--show-current')) -cne 'main') { throw 'Install the reviewed publisher from the root of its main checkout.' }
if (Invoke-InstallGit @('status','--porcelain','--untracked-files=all')) { throw 'Commit and review the controller inputs first; installation requires a clean source checkout.' }
$source=Get-ReleaseSource $repoRoot
$main=Get-InstallGitHubJson 'repos/life423/tablefront/git/ref/heads/main'
if ($main.ref -cne 'refs/heads/main' -or $main.object.type -cne 'commit' -or $main.object.sha -cne $source.Commit) { throw 'The reviewed local main must match canonical GitHub main before controller installation.' }
$publicPath=Join-Path $repoRoot 'Tools/Updates/PublicKey.xml'
$public=[IO.File]::ReadAllText($publicPath)
$rsa=[Security.Cryptography.RSACryptoServiceProvider]::new(); $rsa.PersistKeyInCsp=$false
try {
    $rsa.FromXmlString([IO.File]::ReadAllText($private))
    if ($rsa.PublicOnly -or $rsa.ToXmlString($false) -cne $public) { throw 'The existing signing key does not match the reviewed pinned updater public key.' }
} finally { $rsa.Dispose() }
$feed=Read-ReleaseFeed (Invoke-InstallGit @('show','HEAD:Updates/preview.json')) $public 'preview'
if ($feed.installerUrl -cnotmatch '^https://github\.com/life423/tablefront/releases/download/(v[0-9.]+-preview\.[1-9][0-9]*)/Tablefront-Setup-v[0-9.]+\.exe$') { throw 'The signed preview feed does not identify a canonical preview release.' }
$baselineTag=$Matches[1]
$release=Get-InstallGitHubJson ('repos/life423/tablefront/releases/tags/'+$baselineTag)
if ($release.draft -or !$release.prerelease -or $release.tag_name -cne $baselineTag) { throw 'The baseline must be an existing published preview release.' }
$asset=@($release.assets|Where-Object browser_download_url -CEQ $feed.installerUrl)
if ($asset.Count -ne 1 -or $asset[0].size -ne $feed.size -or $asset[0].digest -cne ('sha256:'+$feed.sha256)) { throw 'The published preview asset does not match its signed feed; baseline adoption is refused.' }
$tagRef=Get-InstallGitHubJson ('repos/life423/tablefront/git/ref/tags/'+$baselineTag)
if ($tagRef.ref -cne ('refs/tags/'+$baselineTag)) { throw 'The baseline tag reference is not canonical.' }
$tagObject=$tagRef.object
for ($depth=0;$tagObject.type -ceq 'tag' -and $depth -lt 8;$depth++) { $tagObject=(Get-InstallGitHubJson ('repos/life423/tablefront/git/tags/'+$tagObject.sha)).object }
if ($tagObject.type -cne 'commit' -or $tagObject.sha -cnotmatch '^[a-f0-9]{40}$') { throw 'The baseline preview tag does not resolve to a commit.' }
$baselineCommit=$tagObject.sha
$null=& git -C $repoRoot cat-file -e ($baselineCommit+'^{commit}') 2>$null
if ($LASTEXITCODE -ne 0) { $null=Invoke-InstallGit @('fetch','--no-tags','https://github.com/life423/tablefront.git',$baselineCommit) }
$null=Invoke-InstallGit @('merge-base','--is-ancestor',$baselineCommit,$source.Commit)
$baselineFingerprint=Get-PreviewPayloadFingerprint -RepoRoot $repoRoot -Commit $baselineCommit
$currentFingerprint=Get-PreviewPayloadFingerprint -RepoRoot $repoRoot -Commit $source.Commit
if ($baselineFingerprint -cne $currentFingerprint) { throw 'Current main has unshipped game/package changes. Do not adopt them as an already-published baseline; validate and release them first.' }

$config=[ordered]@{schema=1;repository='life423/tablefront';branch='main';channel='preview';workingRoot=$workingRoot;privateKeyPath=$private;unityCliPath=$UnityCliPath;compilerPath=$CompilerPath;sourceRepoRoot=$repoRoot;installedSourceCommit=$source.Commit;installedUtc=[DateTimeOffset]::UtcNow.ToString('o')}
Assert-AutomaticPreviewConfig ([pscustomobject]$config)
$state=[ordered]@{schema=1;repository='life423/tablefront';channel='preview';baselineCommit=$baselineCommit;baselineVersion=$feed.version;baselineTag=$baselineTag;baselineInstallerSHA256=$feed.sha256;baselinePayloadFingerprint=$baselineFingerprint;reviewedSourceCommit=$source.Commit;blockedCommit='';pending=$null;abandonedCandidates=@();lastError='';updatedUtc=[DateTimeOffset]::UtcNow.ToString('o')}

# Stage a fixed copy, then make it visible once complete. Never run a freshly
# pulled controller script directly from a moving development checkout.
$null=New-Item -ItemType Directory -Path $installRoot -Force
$staging=Join-Path $installRoot ('controller-stage-'+[Guid]::NewGuid().ToString('N'))
$stagedTools=Join-Path $staging 'Tools\Automation'
$null=New-Item -ItemType Directory -Path $stagedTools -Force
$bundleManifest=@(foreach ($name in $bundleFiles) {
    $sourcePath=Join-Path $repoRoot ('Tools/Automation/'+$name)
    $destination=Join-Path $stagedTools $name
    Copy-Item -LiteralPath $sourcePath -Destination $destination
    $hash=(Get-FileHash -LiteralPath $sourcePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ((Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash.ToLowerInvariant() -cne $hash) { throw 'Trusted controller copy did not match its reviewed source.' }
    @{path=('Tools/Automation/'+$name);sha256=$hash}
})
Write-InstallJson (Join-Path $staging 'bundle.json') @{schema=1;sourceCommit=$source.Commit;files=$bundleManifest;createdUtc=[DateTimeOffset]::UtcNow.ToString('o')}
Move-Item -LiteralPath $staging -Destination $controllerRoot
$null=New-Item -ItemType Directory -Path $workingRoot -Force
Write-InstallJson $statePath $state
Write-InstallJson $configPath $config
# Scheduling is intentionally external. Installing files is not activation.
return [pscustomobject]@{installed=$true;activated=$false;configPath=$configPath;controllerPath=(Join-Path $controllerRoot 'Tools\Automation\InvokeAutomaticPreview.ps1');statePath=$statePath;baselineTag=$baselineTag;baselineVersion=$feed.version;baselineCommit=$baselineCommit;schedulerCreated=$false}
