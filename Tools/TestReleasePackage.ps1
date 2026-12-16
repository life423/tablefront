param([string]$ResultPath=(Join-Path $PSScriptRoot '..\TestResults\release-package-tests.json'))
$ErrorActionPreference='Stop'
$module=Import-Module (Join-Path $PSScriptRoot 'ReleasePackage.psm1') -Force -PassThru
$results=[Collections.Generic.List[object]]::new()
function Check([string]$Name,[scriptblock]$Body) {
    try {& $Body; $results.Add([pscustomobject]@{name=$Name;passed=$true})} catch {$results.Add([pscustomobject]@{name=$Name;passed=$false;error=$_.Exception.Message})}
}
function Require([bool]$Condition) {if(-not $Condition){throw 'Assertion failed.'}}
function Reject([scriptblock]$Body) {$rejected=$false; try {& $Body|Out-Null} catch {$rejected=$true}; Require $rejected}
function Copy-Record($Value) {return ($Value|ConvertTo-Json -Depth 10|ConvertFrom-Json)}
$temporary=[IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) ('TablefrontReleaseData-'+[Guid]::NewGuid().ToString('N'))))
$null=[IO.Directory]::CreateDirectory($temporary)
$rsa=[Security.Cryptography.RSACryptoServiceProvider]::new(2048); $rsa.PersistKeyInCsp=$false
try {
    $sourceCommit='a'*40; $headCommit='b'*40; $tree='100644 blob fixture Tools/source.ps1'; $digest=Get-ReleaseSHA256 ([Text.Encoding]::UTF8.GetBytes($tree))
    $key=$rsa.ToXmlString($false); $keyBytes=[Text.Encoding]::UTF8.GetBytes($key); $keyDigest=Get-ReleaseSHA256 $keyBytes
    $installer=Join-Path $temporary 'Tablefront-Setup-v0.7.2.exe'; [IO.File]::WriteAllBytes($installer,[byte[]]@(1,2,3,4))
    $hash=(Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToLowerInvariant()
    $build=[pscustomobject]@{schema=1;application='tablefront';version='0.7.2';channel='preview';sourceCommit=$sourceCommit;sourceInputsSHA256=$digest;payloadManifestSHA256=('c'*64);publicKeySHA256=$keyDigest;installerSHA256=$hash;installerBytes=4;createdUtc='2026-01-01T00:00:00Z'}
    $validation=[pscustomobject]@{schema=1;application='tablefront';version='0.7.2';channel='preview';installerSHA256=$hash;sourceInputsSHA256=$digest;passed=$true;playableVerified=$true;validatedUtc='2026-01-02T00:00:00Z';scope='packaging';checks=@('unchanged game validation: fixture-reference')}
    $package=[pscustomobject]@{Version='0.7.2';Channel='preview';Hash=$hash;Size=4;Url='https://github.com/life423/tablefront/releases/download/v0.7.2-preview.1/Tablefront-Setup-v0.7.2.exe';Installer=$installer;FeedPath='Updates/preview.json';PublicKey=$key;PrivateKeyPath=(Join-Path $temporary 'fixture-key.xml')}
    [IO.File]::WriteAllText($package.PrivateKeyPath,$rsa.ToXmlString($true))
    Check 'numeric versions normalize missing fourth component' {Require ((ConvertTo-ReleaseVersion '0.7.2') -eq (ConvertTo-ReleaseVersion '0.7.2.0'))}
    Check 'invalid and overflowing versions reject' {Reject {ConvertTo-ReleaseVersion '0.7'}; Reject {ConvertTo-ReleaseVersion '0.7.999999999999'}}
    Check 'exact package receipts pass' {Assert-ReleaseReceipts $build $validation '0.7.2' 'preview' $hash 4 $digest $keyDigest}
    foreach($field in @('version','channel','installerSHA256','sourceInputsSHA256','publicKeySHA256','installerBytes','sourceCommit','payloadManifestSHA256')){
        $currentField=$field
        Check "changed build $field rejects" {$bad=Copy-Record $build; $bad.$currentField=if($currentField -eq 'installerBytes'){5}else{'invalid'}; Reject {Assert-ReleaseReceipts $bad $validation '0.7.2' 'preview' $hash 4 $digest $keyDigest}}
    }
    Check 'empty and oversized installers reject' {Reject {Assert-ReleaseReceipts $build $validation '0.7.2' 'preview' $hash 0 $digest $keyDigest}; Reject {Assert-ReleaseReceipts $build $validation '0.7.2' 'preview' $hash (2GB+1) $digest $keyDigest}}
    foreach($field in @('passed','playableVerified','checks','validatedUtc','scope')){
        $currentField=$field
        Check "invalid validation $field rejects" {$bad=Copy-Record $validation; $bad.$currentField=if($currentField -in @('passed','playableVerified')){$false}elseif($currentField -eq 'checks'){@()}else{'invalid'}; Reject {Assert-ReleaseReceipts $build $bad '0.7.2' 'preview' $hash 4 $digest $keyDigest}}
    }
    Check 'validation predating package rejects' {$bad=Copy-Record $validation; $bad.validatedUtc='2025-01-01T00:00:00Z'; Reject {Assert-ReleaseReceipts $build $bad '0.7.2' 'preview' $hash 4 $digest $keyDigest}}
    Check 'stable requires explicit approval and human evidence' {
        $stableBuild=Copy-Record $build; $stableBuild.channel='stable'; $stableValidation=Copy-Record $validation; $stableValidation.channel='stable'
        Reject {Assert-ReleaseReceipts $stableBuild $stableValidation '0.7.2' 'stable' $hash 4 $digest $keyDigest}
        $stableValidation|Add-Member stableApproved $true; $stableValidation|Add-Member playtestNotes 'human fixture evidence'
        Assert-ReleaseReceipts $stableBuild $stableValidation '0.7.2' 'stable' $hash 4 $digest $keyDigest
    }
    Check 'signed feed writes atomically and identical retry is a no-op' {Require (Save-ReleaseFeed $temporary $package); $script:feedJson=Get-Content -LiteralPath (Join-Path $temporary $package.FeedPath) -Raw; Require (-not (Save-ReleaseFeed $temporary $package)); Require ((Get-Content -LiteralPath (Join-Path $temporary $package.FeedPath) -Raw) -ceq $script:feedJson)}
    Check 'signed feed tamper and wrong channel reject' {$bad=$script:feedJson|ConvertFrom-Json; $bad.signature=[Convert]::ToBase64String([byte[]]::new(256)); Reject {Read-ReleaseFeed ($bad|ConvertTo-Json -Compress) $key 'preview'}; Reject {Read-ReleaseFeed $script:feedJson $key 'stable'}}
    Check 'downgrades and same-version replacements reject without changing feed' {$old=Read-ReleaseFeed $script:feedJson $key 'preview'; $bad=Copy-Record $package; $bad.Version='0.7.1'; Reject {Assert-ReleaseFeedAdvance $old $bad}; $bad=Copy-Record $package; $bad.Hash='d'*64; Reject {Save-ReleaseFeed $temporary $bad}; Require ((Get-Content -LiteralPath (Join-Path $temporary $package.FeedPath) -Raw) -ceq $script:feedJson)}
    $ci=[pscustomobject]@{id=1;name='Validate Windows release';head_sha=$sourceCommit;app=[pscustomobject]@{slug='github-actions'};status='completed';conclusion='success'}
    Check 'exact source CI passes; wrong source failure and newer pending CI reject' {Assert-ReleaseCI @($ci) $sourceCommit; Reject {Assert-ReleaseCI @($ci) $headCommit}; $bad=Copy-Record $ci; $bad.id=2; $bad.conclusion='failure'; Reject {Assert-ReleaseCI @($ci,$bad) $sourceCommit}; $bad.status='in_progress'; $bad.conclusion=$null; Reject {Assert-ReleaseCI @($ci,$bad) $sourceCommit}}
    Check 'untrusted check provider rejects' {$bad=Copy-Record $ci; $bad.app.slug='other'; Reject {Assert-ReleaseCI @($bad) $sourceCommit}}
    $asset=[pscustomobject]@{isDraft=$false;isPrerelease=$true;assets=@([pscustomobject]@{name='Tablefront-Setup-v0.7.2.exe';size=4;digest=('sha256:'+$hash);url=$package.Url})}
    Check 'ready exact asset passes; draft channel and digest mismatch reject' {Assert-ReleaseAsset $asset $package; foreach($field in @('isDraft','isPrerelease','digest')){$bad=Copy-Record $asset; if($field -eq 'digest'){$bad.assets[0].digest='sha256:wrong'}else{$bad.$field=-not $bad.$field}; Reject {Assert-ReleaseAsset $bad $package}}}
    # Replace only module-local transport functions; no GitHub or external Git command runs.
    & $module {param($tree,$head,$source,$feed,$checks,$release)
        $script:fixtureTree=$tree; $script:fixtureHead=$head; $script:fixtureSource=$source; $script:fixtureFeed=$feed; $script:fixtureChecks=$checks; $script:fixtureRelease=$release; $script:fixtureTags=''; $script:fixtureDirty=''; $script:fixtureOtherDirty=''; $script:fixtureTracked=$true
        function script:Invoke-ReleaseGit([string]$RepoRoot,[string[]]$Arguments) {
            switch($Arguments[0]){
                'status' {if($Arguments -contains '--'){if($Arguments[-1] -ceq 'Updates/preview.json'){return $script:fixtureOtherDirty}; return $script:fixtureDirty}; return $script:fixtureOtherDirty}
                'rev-parse' {if($Arguments[1] -eq 'HEAD^{commit}'){return $script:fixtureHead}; return $script:fixtureSource}
                'ls-tree' {if($Arguments -contains '--name-only'){if($script:fixtureTracked){return 'Updates/preview.json'}; return ''}; return $script:fixtureTree}
                'branch' {return 'main'}
                'ls-remote' {if($Arguments[2] -eq 'refs/heads/main'){return ($script:fixtureHead+"`trefs/heads/main")}; return $script:fixtureTags}
                'merge-base' {return ''}
                'show' {return $script:fixtureFeed}
                default {throw 'Unexpected fixture Git operation.'}
            }
        }
        function script:Invoke-ReleaseGh([string[]]$Arguments) {if($Arguments[0] -eq 'release'){return ($script:fixtureRelease|ConvertTo-Json -Depth 8 -Compress)}; return (@{check_runs=@($script:fixtureChecks)}|ConvertTo-Json -Depth 8 -Compress)}
    } $tree $headCommit $sourceCommit $script:feedJson $ci $asset
    $publicDirectory=Join-Path $temporary 'Tools/Updates'; $null=[IO.Directory]::CreateDirectory($publicDirectory); [IO.File]::WriteAllBytes((Join-Path $publicDirectory 'PublicKey.xml'),$keyBytes)
    $buildPath=$installer+'.release.json'; $validationPath=Join-Path $temporary 'validation.json'; $build|ConvertTo-Json|Set-Content -LiteralPath $buildPath; $validation|ConvertTo-Json|Set-Content -LiteralPath $validationPath
    $argsForPreflight=@{RepoRoot=$temporary;InstallerPath=$installer;Version='0.7.2';Channel='preview';ReleaseTag='v0.7.2-preview.1';ValidationReceiptPath=$validationPath;PrivateKeyPath=$package.PrivateKeyPath}
    Check 'docs-only later HEAD accepts matching source tree and exact CI' {$valid=Get-ReleasePreflight @argsForPreflight; Require ($valid.SourceCommit -ceq $sourceCommit); Require $valid.AlreadyPublished}
    Check 'dirty relevant inputs reject' {& $module {$script:fixtureDirty=' M Tools/source.ps1'}; try {Reject {Get-ReleasePreflight @argsForPreflight}} finally {& $module {$script:fixtureDirty=''}}}
    Check 'resume permits only the exact signed expected feed' {& $module {$script:fixtureOtherDirty=' M Updates/preview.json'}; try {Reject {Get-ReleasePreflight @argsForPreflight}; $valid=Get-ReleasePreflight @argsForPreflight -Resume; Require $valid.AlreadyPublished; & $module {$script:fixtureOtherDirty=' M README.md'}; Reject {Get-ReleasePreflight @argsForPreflight -Resume}} finally {& $module {$script:fixtureOtherDirty=''}}}
    Check 'first untracked channel feed is detected and can resume' {& $module {$script:fixtureTracked=$false; $script:fixtureOtherDirty='?? Updates/preview.json'}; try {Require ([bool](Get-ReleaseFeedChanges $temporary 'Updates/preview.json')); $valid=Get-ReleasePreflight @argsForPreflight -Resume; Require (-not $valid.AlreadyPublished)} finally {& $module {$script:fixtureTracked=$true; $script:fixtureOtherDirty=''}}}
    Check 'unchanged tracked feed has no changes to commit' {Require (-not (Get-ReleaseFeedChanges $temporary 'Updates/preview.json'))}
    Check 'matching lightweight and peeled annotated tags permit exact release resume' {
        & $module {$script:fixtureTags=$script:fixtureSource+"`trefs/tags/v0.7.2-preview.1"}
        $remote=Get-ReleaseRemote $temporary 'v0.7.2-preview.1' $sourceCommit; Assert-ReleaseAsset $remote $package
        & $module {$script:fixtureTags=$script:fixtureHead+"`trefs/tags/v0.7.2-preview.1`n"+$script:fixtureSource+"`trefs/tags/v0.7.2-preview.1^{}"}
        $remote=Get-ReleaseRemote $temporary 'v0.7.2-preview.1' $sourceCommit; Assert-ReleaseAsset $remote $package
    }
    Check 'wrong lightweight or peeled source and missing tag reject resume' {
        & $module {$script:fixtureTags=$script:fixtureHead+"`trefs/tags/v0.7.2-preview.1"}; Reject {Get-ReleaseRemote $temporary 'v0.7.2-preview.1' $sourceCommit}
        & $module {$script:fixtureTags=$script:fixtureSource+"`trefs/tags/v0.7.2-preview.1`n"+$script:fixtureHead+"`trefs/tags/v0.7.2-preview.1^{}"}; Reject {Get-ReleaseRemote $temporary 'v0.7.2-preview.1' $sourceCommit}
        & $module {$script:fixtureTags=''}; Reject {Get-ReleaseRemote $temporary 'v0.7.2-preview.1' $sourceCommit}
    }
} finally {
    $rsa.Dispose()
    $resolved=[IO.Path]::GetFullPath($temporary); $tempBase=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
    if(-not $resolved.StartsWith($tempBase,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($resolved) -notlike 'TablefrontReleaseData-*'){throw 'Refusing cleanup outside the verified release-data fixture directory.'}
    Remove-Item -LiteralPath $resolved -Recurse -Force
    Remove-Module $module.Name -Force
}
$failed=@($results|Where-Object {-not $_.passed}).Count
$report=[ordered]@{suite='Tablefront release package preflight data tests';completedUtc=[DateTime]::UtcNow.ToString('o');passed=$results.Count-$failed;failed=$failed;tests=@($results)}
$resultFull=[IO.Path]::GetFullPath($ResultPath); $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($resultFull)); [IO.File]::WriteAllText($resultFull,($report|ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
if($failed){$results|Where-Object {-not $_.passed}|Format-Table name,error -Wrap|Out-String|Write-Output; throw "$failed release package tests failed. See $resultFull"}
Write-Output "Passed $($results.Count) release package tests. Report: $resultFull"
