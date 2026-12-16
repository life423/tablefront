Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$script:ReleaseInputs=@('Assets','Packages','ProjectSettings','Tools','Installer','SimulationTests','Training','AgentScripts','.github','.gitignore')
function Get-ReleaseSHA256([byte[]]$Bytes) {
    $sha=[Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-','').ToLowerInvariant() } finally {$sha.Dispose()}
}
function Invoke-ReleaseGit([string]$RepoRoot,[string[]]$Arguments) {
    $result=@(& git -C $RepoRoot @Arguments 2>&1)
    if($LASTEXITCODE -ne 0){throw "Git failed: $($Arguments -join ' '): $($result -join ' ')"}
    return ($result -join "`n").TrimEnd()
}
function Invoke-ReleaseGh([string[]]$Arguments) {
    $result=@(& gh @Arguments 2>&1)
    if($LASTEXITCODE -ne 0){throw "GitHub check failed: $($result -join ' ')"}
    return ($result -join "`n")
}
function ConvertTo-ReleaseVersion([string]$Value) {
    if($Value -cnotmatch '^\d+\.\d+\.\d+(\.\d+)?$'){throw 'A numeric three- or four-part version is required.'}
    $numeric=[version]$Value
    return [version]::new($numeric.Major,$numeric.Minor,$numeric.Build,[Math]::Max(0,$numeric.Revision))
}
function Get-ReleaseSource([string]$RepoRoot,[string]$Commit='HEAD') {
    $dirty=Invoke-ReleaseGit $RepoRoot (@('status','--porcelain','--untracked-files=all','--')+$script:ReleaseInputs)
    if($dirty){throw 'Commit all relevant release inputs before building/publishing; relevant untracked files are also rejected.'}
    $commitId=Invoke-ReleaseGit $RepoRoot @('rev-parse',($Commit+'^{commit}'))
    $tree=Invoke-ReleaseGit $RepoRoot (@('ls-tree','-r','--full-tree',$commitId,'--')+$script:ReleaseInputs)
    return [pscustomobject]@{Commit=$commitId;Digest=(Get-ReleaseSHA256 ([Text.Encoding]::UTF8.GetBytes($tree)))}
}
function Get-ReleasePayloadDigest([string]$BuildRoot) {
    $files=@('StartTablefront.exe','TablefrontRuntime.exe','Tablefront.exe','UnityPlayer.dll','UnityCrashHandler64.exe','dstorage.dll','dstoragecore.dll','TablefrontUpdate.json')
    foreach($folder in @('D3D12','MonoBleedingEdge','Tablefront_Data')){
        $files+=@(Get-ChildItem -LiteralPath (Join-Path $BuildRoot $folder) -File -Recurse | Where-Object {$_.Extension -notin @('.pdb','.mdb')} | ForEach-Object {$_.FullName.Substring($BuildRoot.TrimEnd('\').Length+1)})
    }
    $lines=@($files | ForEach-Object {$path=Join-Path $BuildRoot $_; $item=Get-Item -LiteralPath $path; $_.Replace('\','/')+"`t"+$item.Length+"`t"+(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()})
    [Array]::Sort($lines,[StringComparer]::Ordinal)
    return Get-ReleaseSHA256 ([Text.Encoding]::UTF8.GetBytes(($lines -join "`n")))
}
function Read-ReleaseJson([string]$Path) {
    if((Get-Item -LiteralPath $Path).Length -gt 1MB){throw 'Release receipt is too large.'}
    return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
}
function Get-ReleaseField($Record,[string]$Name) {
    if($null -eq $Record.PSObject.Properties[$Name]){throw "Release receipt is missing $Name."}
    return $Record.$Name
}
function Assert-ReleaseReceipts($Build,$Validation,[string]$Version,[string]$Channel,[string]$Hash,[long]$Size,[string]$InputsDigest,[string]$KeyDigest) {
    $null=ConvertTo-ReleaseVersion $Version
    if($Channel -cnotin @('preview','stable') -or $Size -le 0 -or $Size -gt 2GB -or $Hash -cnotmatch '^[a-f0-9]{64}$'){throw 'Invalid release channel, installer size or SHA-256.'}
    foreach($receipt in @($Build,$Validation)){
        foreach($pair in @(@('schema',1),@('application','tablefront'),@('version',$Version),@('channel',$Channel),@('installerSHA256',$Hash),@('sourceInputsSHA256',$InputsDigest))){
            if((Get-ReleaseField $receipt $pair[0]) -cne $pair[1]){throw "Release receipt does not match $($pair[0])."}
        }
    }
    if((Get-ReleaseField $Build 'installerBytes') -ne $Size -or (Get-ReleaseField $Build 'publicKeySHA256') -cne $KeyDigest){throw 'Build receipt size or pinned public key does not match.'}
    if((Get-ReleaseField $Build 'sourceCommit') -cnotmatch '^[a-f0-9]{40}$' -or (Get-ReleaseField $Build 'payloadManifestSHA256') -cnotmatch '^[a-f0-9]{64}$'){throw 'Build receipt lacks its source commit or payload manifest.'}
    if((Get-ReleaseField $Validation 'passed') -isnot [bool] -or $Validation.passed -ne $true -or (Get-ReleaseField $Validation 'playableVerified') -isnot [bool] -or $Validation.playableVerified -ne $true){throw 'A passing, playable validation attestation is required.'}
    if((Get-ReleaseField $Validation 'scope') -cnotin @('gameplay','packaging')){throw 'Declare gameplay or packaging validation scope.'}
    $checks=@(Get-ReleaseField $Validation 'checks')
    if($checks.Count -eq 0 -or @($checks | Where-Object {$_ -isnot [string] -or [string]::IsNullOrWhiteSpace($_)}).Count){throw 'Validation requires nonempty evidence references.'}
    foreach($field in @(@($Build,'createdUtc'),@($Validation,'validatedUtc'))){
        $date=[DateTimeOffset]::MinValue
        $stamp=Get-ReleaseField $field[0] $field[1]
        if($stamp -is [DateTime]){$stamp=$stamp.ToString('o')}
        if($stamp -cnotmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,7})?(Z|\+00:00)$' -or -not [DateTimeOffset]::TryParse($stamp,[ref]$date) -or $date.Offset -ne [TimeSpan]::Zero -or $date -gt [DateTimeOffset]::UtcNow.AddMinutes(5)){throw 'Receipt timestamps must be valid UTC dates, not future dates.'}
    }
    if([DateTimeOffset]$Validation.validatedUtc -lt [DateTimeOffset]$Build.createdUtc){throw 'Validate the exact package after it has been built.'}
    if($Channel -eq 'stable' -and ((Get-ReleaseField $Validation 'stableApproved') -isnot [bool] -or $Validation.stableApproved -ne $true -or [string]::IsNullOrWhiteSpace((Get-ReleaseField $Validation 'playtestNotes')))){throw 'Stable releases require explicit approval and human playtest evidence.'}
}
function Read-ReleaseFeed([string]$Json,[string]$PublicKey,[string]$Channel) {
    $envelope=$Json|ConvertFrom-Json
    $bytes=[Convert]::FromBase64String($envelope.payload)
    $rsa=[Security.Cryptography.RSACryptoServiceProvider]::new(); $rsa.PersistKeyInCsp=$false
    try {$rsa.FromXmlString($PublicKey); if(-not $rsa.VerifyData($bytes,[Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256'),[Convert]::FromBase64String($envelope.signature))){throw 'Existing channel feed has an invalid signature.'}} finally {$rsa.Dispose()}
    $feed=[Text.Encoding]::UTF8.GetString($bytes)|ConvertFrom-Json
    if($feed.schema -ne 1 -or $feed.application -cne 'tablefront' -or $feed.platform -cne 'windows-x64' -or $feed.channel -cne $Channel -or $feed.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $feed.size -le 0 -or $feed.size -gt 2GB){throw 'Invalid signed channel feed.'}
    $null=ConvertTo-ReleaseVersion $feed.version
    if($feed.installerUrl -cnotmatch ('^https://github\.com/life423/tablefront/releases/download/[A-Za-z0-9][A-Za-z0-9._-]*/Tablefront-Setup-v'+[regex]::Escape($feed.version)+'\.exe$')){throw 'Invalid signed installer URL.'}
    return $feed
}
function Assert-ReleaseFeedAdvance($Old,$Package) {
    if($null -eq $Old){return $false}
    $comparison=(ConvertTo-ReleaseVersion $Old.version).CompareTo((ConvertTo-ReleaseVersion $Package.Version))
    if($comparison -gt 0){throw 'Increase the numeric release version; feeds may not downgrade.'}
    if($comparison -eq 0){
        if($Old.version -cne $Package.Version -or $Old.sha256 -cne $Package.Hash -or $Old.size -ne $Package.Size -or $Old.installerUrl -cne $Package.Url){throw 'Increase the numeric release version for every changed installer or release URL.'}
        return $true
    }
    return $false
}
function Assert-ReleaseCI($Checks,[string]$SourceCommit) {
    $latest=@($Checks | Where-Object {$_.name -ceq 'Validate Windows release'} | Sort-Object id -Descending | Select-Object -First 1)
    if($latest.Count -ne 1 -or $latest[0].head_sha -cne $SourceCommit -or $latest[0].app.slug -cne 'github-actions' -or $latest[0].status -cne 'completed' -or $latest[0].conclusion -cne 'success'){throw 'The source commit requires a successful latest GitHub Actions check named Validate Windows release.'}
}
function Get-ReleasePreflight([string]$RepoRoot,[string]$InstallerPath,[string]$Version,[string]$Channel,[string]$ReleaseTag,[string]$BuildReceiptPath,[string]$ValidationReceiptPath,[string]$PrivateKeyPath,[switch]$Resume) {
    $null=ConvertTo-ReleaseVersion $Version
    if($Channel -cnotin @('preview','stable') -or $ReleaseTag -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$'){throw 'Invalid channel or release tag.'}
    $source=Get-ReleaseSource $RepoRoot
    if((Invoke-ReleaseGit $RepoRoot @('branch','--show-current')) -cne 'main'){throw 'Publish from main.'}
    $feedPath="Updates/$Channel.json"
    $dirty=Invoke-ReleaseGit $RepoRoot @('status','--porcelain','--untracked-files=all')
    if($dirty -and (-not $Resume -or @($dirty -split "`n" | Where-Object {$_.Substring(3) -cne $feedPath}).Count)){throw 'Use a clean checkout. -Resume permits only the exact expected signed channel feed to be dirty.'}
    $remote=Invoke-ReleaseGit $RepoRoot @('ls-remote','origin','refs/heads/main')
    if(($remote -split '\s+')[0] -cne $source.Commit){throw 'Local main must match origin/main. For an interrupted feed commit, inspect its exact feed-only diff, reconcile main, and rerun -Resume; do not reset, force-push or overwrite a newer feed.'}
    $installer=Get-Item -LiteralPath $InstallerPath
    if($installer.Name -cne "Tablefront-Setup-v$Version.exe"){throw 'Installer filename does not match the release version.'}
    if(!$BuildReceiptPath){$BuildReceiptPath=$installer.FullName+'.release.json'}
    $build=Read-ReleaseJson $BuildReceiptPath; $validation=Read-ReleaseJson $ValidationReceiptPath
    $publicPath=Join-Path $RepoRoot 'Tools/Updates/PublicKey.xml'; $public=[IO.File]::ReadAllText($publicPath)
    $hash=(Get-FileHash -LiteralPath $installer.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-ReleaseReceipts $build $validation $Version $Channel $hash $installer.Length $source.Digest (Get-ReleaseSHA256 ([IO.File]::ReadAllBytes($publicPath)))
    $builtSource=Get-ReleaseSource $RepoRoot $build.sourceCommit
    if($builtSource.Digest -cne $source.Digest){throw 'The build source differs from the current relevant release inputs.'}
    $null=Invoke-ReleaseGit $RepoRoot @('merge-base','--is-ancestor',$build.sourceCommit,'HEAD')
    $private=(Resolve-Path -LiteralPath $PrivateKeyPath).Path
    $rsa=[Security.Cryptography.RSACryptoServiceProvider]::new(); $rsa.PersistKeyInCsp=$false
    try {$rsa.FromXmlString([IO.File]::ReadAllText($private)); if($rsa.PublicOnly -or $rsa.ToXmlString($false) -cne $public){throw 'The signing key does not match the pinned updater public key.'}} finally {$rsa.Dispose()}
    $package=[pscustomobject]@{Version=$Version;Channel=$Channel;Hash=$hash;Size=$installer.Length;Installer=$installer.FullName;Url="https://github.com/life423/tablefront/releases/download/$ReleaseTag/$($installer.Name)";SourceCommit=$build.sourceCommit;FeedPath=$feedPath;PublicKey=$public;PrivateKeyPath=$private;AlreadyPublished=$false}
    $tracked=Invoke-ReleaseGit $RepoRoot @('ls-tree','--name-only','HEAD','--',$feedPath)
    if($tracked){$old=Read-ReleaseFeed (Invoke-ReleaseGit $RepoRoot @('show',('HEAD:'+$feedPath))) $public $Channel; $package.AlreadyPublished=Assert-ReleaseFeedAdvance $old $package}
    if($dirty){$pending=Read-ReleaseFeed (Get-Content -LiteralPath (Join-Path $RepoRoot $feedPath) -Raw) $public $Channel; if(-not (Assert-ReleaseFeedAdvance $pending $package)){throw 'The dirty feed is not this exact pending release.'}}
    $ci=(Invoke-ReleaseGh @('api',"repos/life423/tablefront/commits/$($build.sourceCommit)/check-runs?per_page=100"))|ConvertFrom-Json
    Assert-ReleaseCI $ci.check_runs $build.sourceCommit
    return $package
}
function Get-ReleaseRemote([string]$RepoRoot,[string]$ReleaseTag,[string]$SourceCommit) {
    $tags=Invoke-ReleaseGit $RepoRoot @('ls-remote','origin',"refs/tags/$ReleaseTag","refs/tags/$ReleaseTag^{}")
    if($tags){$peeled=@($tags -split "`n" | Where-Object {$_ -match '\^\{\}$'}); if(!$peeled){$peeled=@($tags -split "`n")}; if(($peeled[0] -split '\s+')[0] -cne $SourceCommit){throw 'The existing release tag points to a different source commit.'}}
    try {$result=Invoke-ReleaseGh @('release','view',$ReleaseTag,'--repo','life423/tablefront','--json','isPrerelease,isDraft,assets')}
    catch {if($_.Exception.Message -match 'release not found|HTTP 404'){return $null}; throw}
    if(!$tags){throw 'The existing release has no matching source tag.'}
    return $result|ConvertFrom-Json
}
function Assert-ReleaseAsset($Release,$Package) {
    if($Release.isDraft -or ($Package.Channel -eq 'preview') -ne [bool]$Release.isPrerelease){throw 'The published release status does not match the requested channel.'}
    $name=[IO.Path]::GetFileName($Package.Installer); $asset=@($Release.assets | Where-Object name -CEQ $name)
    if($asset.Count -ne 1 -or $asset[0].size -ne $Package.Size -or $asset[0].digest -cne ('sha256:'+$Package.Hash) -or $asset[0].url -cne $Package.Url){throw 'The GitHub installer asset does not match the validated package; no existing asset will be replaced.'}
}
function Get-ReleaseFeedChanges([string]$RepoRoot,[string]$FeedPath) {
    # Unlike git diff, status includes a channel's first, untracked feed.
    return Invoke-ReleaseGit $RepoRoot @('status','--porcelain','--untracked-files=all','--',$FeedPath)
}
function Save-ReleaseFeed([string]$RepoRoot,$Package) {
    $path=Join-Path $RepoRoot $Package.FeedPath
    if(Test-Path -LiteralPath $path){$old=Read-ReleaseFeed (Get-Content -LiteralPath $path -Raw) $Package.PublicKey $Package.Channel; if(Assert-ReleaseFeedAdvance $old $Package){return $false}}
    $payload=[ordered]@{schema=1;application='tablefront';platform='windows-x64';channel=$Package.Channel;version=$Package.Version;installerUrl=$Package.Url;sha256=$Package.Hash;size=$Package.Size;publishedUtc=[DateTime]::UtcNow.ToString('o')}
    $bytes=[Text.Encoding]::UTF8.GetBytes(($payload|ConvertTo-Json -Compress))
    $rsa=[Security.Cryptography.RSACryptoServiceProvider]::new(); $rsa.PersistKeyInCsp=$false
    try {$rsa.FromXmlString([IO.File]::ReadAllText($Package.PrivateKeyPath)); $envelope=[ordered]@{payload=[Convert]::ToBase64String($bytes);signature=[Convert]::ToBase64String($rsa.SignData($bytes,[Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256')))}} finally {$rsa.Dispose()}
    $null=Read-ReleaseFeed ($envelope|ConvertTo-Json -Compress) $Package.PublicKey $Package.Channel
    $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path)); $temporary=$path+'.'+[Guid]::NewGuid().ToString('N')+'.tmp'
    try {[IO.File]::WriteAllText($temporary,($envelope|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false)); if(Test-Path -LiteralPath $path){[IO.File]::Replace($temporary,$path,$null)}else{[IO.File]::Move($temporary,$path)}} finally {if(Test-Path -LiteralPath $temporary){Remove-Item -LiteralPath $temporary -Force}}
    return $true
}
Export-ModuleMember -Function *-Release*
