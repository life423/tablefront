#requires -Version 7.0
param([string]$ResultPath=(Join-Path $PSScriptRoot '..\..\TestResults\automatic-preview-plan-tests.json'))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AutomaticPreviewPlan.psm1') -Force
$results=[Collections.Generic.List[object]]::new()
function Check([string]$Name,[scriptblock]$Body) {
    try { & $Body; $results.Add([pscustomobject]@{name=$Name;passed=$true}) }
    catch { $results.Add([pscustomobject]@{name=$Name;passed=$false;error=$_.Exception.Message}) }
}
function Require([bool]$Condition) { if (-not $Condition) { throw 'Assertion failed.' } }
function Reject([scriptblock]$Body) {
    $rejected=$false
    try { & $Body | Out-Null } catch { $rejected=$true }
    Require $rejected
}
function New-PlanConfig {
    # Only path strings are inspected. No signing key, tool or work directory
    # is created or opened by these pure policy tests.
    $fixtureRoot=Join-Path ([IO.Path]::GetTempPath()) 'TablefrontPreviewPlanFixture'
    return [pscustomobject]@{
        schema=1;repository='life423/tablefront';branch='main';channel='preview'
        workingRoot=(Join-Path $fixtureRoot 'jobs');privateKeyPath=(Join-Path $fixtureRoot 'not-a-real-key.xml')
        unityCliPath=(Join-Path $fixtureRoot 'not-a-real-unity.exe');compilerPath=(Join-Path $fixtureRoot 'not-a-real-iscc.exe')
    }
}
$source='a'*40
$other='b'*40
Check 'canonical preview configuration is accepted without opening paths' { Assert-AutomaticPreviewConfig (New-PlanConfig) }
foreach ($case in @(
    @('schema',2),@('repository','other/tablefront'),@('repository','life423/Tablefront'),
    @('branch','feature/test'),@('branch','Main'),@('channel','stable'),@('channel','Preview')
)) {
    $field=$case[0];$value=$case[1]
    Check "configuration rejects $field=$value" {
        $config=New-PlanConfig;$config.$field=$value
        Reject { Assert-AutomaticPreviewConfig $config }
    }
}
foreach ($name in @('workingRoot','privateKeyPath','unityCliPath','compilerPath')) {
    $field=$name
    Check "configuration rejects relative $name" {
        $config=New-PlanConfig;$config.$field='relative/fixture'
        Reject { Assert-AutomaticPreviewConfig $config }
    }
    Check "configuration rejects missing $name" {
        $config=New-PlanConfig;$config.PSObject.Properties.Remove($field)
        Reject { Assert-AutomaticPreviewConfig $config }
    }
}
Check 'configuration rejects absent metadata' { Reject { Assert-AutomaticPreviewConfig $null } }
Check 'ordinary preview advances its numeric patch' { Require ((Get-NextPreviewVersion '0.7.1') -ceq '0.7.2') }
Check 'patch increment does not roll over at an arbitrary decimal boundary' { Require ((Get-NextPreviewVersion '0.7.999') -ceq '0.7.1000') }
Check 'four-part hotfix feed advances its revision' { Require ((Get-NextPreviewVersion '0.7.1.4') -ceq '0.7.1.5') }
Check 'new three-part version compares greater using updater numeric semantics' { Require ([version](Get-NextPreviewVersion '1.2.3') -gt [version]'1.2.3.0') }
Check 'new four-part version compares greater using updater numeric semantics' { Require ([version](Get-NextPreviewVersion '1.2.3.0') -gt [version]'1.2.3.0') }
Check 'abandoned draft versions reserve a greater patch before another preview is built' {
    Require ((Get-NextPreviewVersion '0.7.1' -ReservedVersions @('0.7.2','0.7.9')) -ceq '0.7.10')
}
Check 'abandoned four-part draft reserves a greater numeric revision' {
    Require ((Get-NextPreviewVersion '0.7.1' -ReservedVersions @('0.7.2.3')) -ceq '0.7.2.4')
}
Check 'numerically equivalent reserved versions preserve current three-part progression' {
    Require ((Get-NextPreviewVersion '0.7.1' -ReservedVersions @('0.7.1.0')) -ceq '0.7.2')
}
foreach ($value in @('0.7','0.7.1-preview.1','v0.7.1','0.7.-1','0.7.1.2.3','0.7.2147483647','0.7.1.2147483647','0.7.999999999999999999')) {
    $invalidVersion=$value
    Check "version refuses invalid or overflowing $value" { Reject { Get-NextPreviewVersion $invalidVersion } }
}
foreach ($kind in @('None','Gameplay','Packaging')) {
    $changeKind=$kind
    Check "unready $kind candidate waits without publication" {
        Require ((Get-AutomaticPreviewDecision -Ready $false -ChangeKind $changeKind -SourceCommit $source -BlockedCommit '') -ceq 'WaitForChecks')
    }
    Check "unready $kind candidate remains gated under explicit verification and retry" {
        Require ((Get-AutomaticPreviewDecision -Ready $false -ChangeKind $changeKind -SourceCommit $source -BlockedCommit $source -RetryFailed -VerifyPipelineOnly) -ceq 'WaitForChecks')
    }
}
Check 'documentation and feed-only candidate causes no download' {
    Require ((Get-AutomaticPreviewDecision -Ready $true -ChangeKind None -SourceCommit $source -BlockedCommit '') -ceq 'NoShippingChanges')
}
foreach ($kind in @('Gameplay','Packaging')) {
    $changeKind=$kind
    Check "ready $kind candidate must validate its actual package" {
        Require ((Get-AutomaticPreviewDecision -Ready $true -ChangeKind $changeKind -SourceCommit $source -BlockedCommit '') -ceq 'ValidatePackage')
    }
    Check "failed $kind source is blocked on subsequent heartbeats" {
        Require ((Get-AutomaticPreviewDecision -Ready $true -ChangeKind $changeKind -SourceCommit $source -BlockedCommit $source) -ceq 'Blocked')
    }
    Check "explicit retry releases the block for $kind validation" {
        Require ((Get-AutomaticPreviewDecision -Ready $true -ChangeKind $changeKind -SourceCommit $source -BlockedCommit $source -RetryFailed) -ceq 'ValidatePackage')
    }
    Check "failure of another SHA does not block new $kind source" {
        Require ((Get-AutomaticPreviewDecision -Ready $true -ChangeKind $changeKind -SourceCommit $source -BlockedCommit $other) -ceq 'ValidatePackage')
    }
}
Check 'pipeline-only proof validates unchanged payload without allowing publication' {
    Require ((Get-AutomaticPreviewDecision -Ready $true -ChangeKind None -SourceCommit $source -BlockedCommit '' -VerifyPipelineOnly) -ceq 'ValidatePackage')
}
Check 'retry flag alone cannot turn an unchanged payload into a release' {
    Require ((Get-AutomaticPreviewDecision -Ready $true -ChangeKind None -SourceCommit $source -BlockedCommit $source -RetryFailed) -ceq 'NoShippingChanges')
}
Check 'pipeline-only mode cannot silently retry a failed source' {
    Require ((Get-AutomaticPreviewDecision -Ready $true -ChangeKind Gameplay -SourceCommit $source -BlockedCommit $source -VerifyPipelineOnly) -ceq 'Blocked')
}
foreach ($commit in @('',('A'*40),('a'*39),'refs/heads/main')) {
    $invalidCommit=$commit
    Check "ready candidate rejects noncanonical commit [$commit]" {
        Reject { Get-AutomaticPreviewDecision -Ready $true -ChangeKind Gameplay -SourceCommit $invalidCommit -BlockedCommit '' }
    }
}
Check 'unknown shipping classification fails closed' {
    Reject { Get-AutomaticPreviewDecision -Ready $true -ChangeKind Unknown -SourceCommit $source -BlockedCommit '' }
}

Check 'no pending package has no recovery action' { Require ((Get-AutomaticPreviewPendingAction -Pending $null -CurrentCommit $source) -ceq 'None') }
foreach ($stage in @('Built','Draft','Validating','Validated','Publishing','Published','FeedPublishing')) {
    $currentStage=$stage
    Check "same-source $stage package resumes its immutable candidate" {
        Require ((Get-AutomaticPreviewPendingAction -Pending @{sourceCommit=$source;stage=$currentStage} -CurrentCommit $source) -ceq 'Resume')
    }
}
Check 'interrupted build requires an explicit retry' {
    Require ((Get-AutomaticPreviewPendingAction -Pending @{sourceCommit=$source;stage='Building'} -CurrentCommit $source) -ceq 'Blocked')
}
Check 'explicit build retry starts with fresh artifacts' {
    Require ((Get-AutomaticPreviewPendingAction -Pending @{sourceCommit=$source;stage='Building'} -CurrentCommit $source -RetryFailed) -ceq 'RestartBuild')
}
foreach ($stage in @('Building','Built','Draft','Validating','Validated')) {
    $currentStage=$stage
    Check "new source abandons private $stage candidate without publishing it" {
        Require ((Get-AutomaticPreviewPendingAction -Pending @{sourceCommit=$other;stage=$currentStage} -CurrentCommit $source) -ceq 'Abandon')
    }
}
foreach ($stage in @('Publishing','Published','FeedPublishing')) {
    $currentStage=$stage
    Check "new source preserves $stage candidate for public reconciliation" {
        Require ((Get-AutomaticPreviewPendingAction -Pending @{sourceCommit=$other;stage=$currentStage} -CurrentCommit $source -RetryFailed) -ceq 'ReconcilePublic')
    }
}
Check 'publication intent survives an interrupted stage transition' {
    Require ((Get-AutomaticPreviewPendingAction -Pending @{sourceCommit=$other;stage='Validated';publicationStarted=$true} -CurrentCommit $source) -ceq 'ReconcilePublic')
}
Check 'manual reconciliation requirement blocks same-source automatic resume' {
    Require ((Get-AutomaticPreviewPendingAction -Pending @{sourceCommit=$source;stage='Published';manualReconciliationRequired=$true} -CurrentCommit $source) -ceq 'Blocked')
}
Check 'explicit retry can resume inspected reconciliation state' {
    Require ((Get-AutomaticPreviewPendingAction -Pending @{sourceCommit=$source;stage='Published';manualReconciliationRequired=$true} -CurrentCommit $source -RetryFailed) -ceq 'Resume')
}
foreach ($pending in @(@{sourceCommit='invalid';stage='Built'},@{sourceCommit=$source;stage='Unknown'})) {
    $invalidPending=$pending
    Check "invalid pending state rejects [$($pending.sourceCommit)/$($pending.stage)]" {
        Reject { Get-AutomaticPreviewPendingAction -Pending $invalidPending -CurrentCommit $source }
    }
}
Check 'pending recovery rejects a noncanonical current source' {
    Reject { Get-AutomaticPreviewPendingAction -Pending @{sourceCommit=$source;stage='Built'} -CurrentCommit 'main' }
}

$feed=[pscustomobject]@{
    schema=1;application='tablefront';platform='windows-x64';channel='preview';version='0.8.0';sha256=('c'*64);size=42
    installerUrl='https://github.com/life423/tablefront/releases/download/v0.8.0-preview.1/Tablefront-Setup-v0.8.0.exe'
}
$feedArgs=@{Version='0.8.0';ReleaseTag='v0.8.0-preview.1';InstallerSHA256=('c'*64);InstallerBytes=42}
Check 'matching verified public feed completes interrupted publication' { Require (Test-AutomaticPreviewFeedMatch -Feed $feed @feedArgs) }
Check 'absent public feed cannot complete publication' { Require (-not (Test-AutomaticPreviewFeedMatch -Feed $null @feedArgs)) }
foreach ($case in @(
    @('schema',2),@('application','other'),@('platform','linux-x64'),@('channel','stable'),
    @('version','0.8.0.0'),@('sha256',('d'*64)),@('size',43),
    @('installerUrl','https://github.com/life423/tablefront/releases/download/v0.8.0-preview.2/Tablefront-Setup-v0.8.0.exe')
)) {
    $field=$case[0];$value=$case[1]
    Check "public feed $field mismatch cannot complete publication" {
        $changed=$feed | ConvertTo-Json | ConvertFrom-Json;$changed.$field=$value
        Require (-not (Test-AutomaticPreviewFeedMatch -Feed $changed @feedArgs))
    }
}

# Inert payload fixtures verify the manifest boundary. Nothing is launched.
$temporary=[IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) ('TablefrontPreviewPlan-'+[Guid]::NewGuid().ToString('N'))))
$null=[IO.Directory]::CreateDirectory($temporary)
[IO.File]::WriteAllText((Join-Path $temporary '.fixture-owned'),'Tablefront automatic preview plan fixture')
function Write-PlanFixture([string]$RelativePath,[string]$Content) {
    $path=[IO.Path]::GetFullPath((Join-Path $temporary $RelativePath))
    if (-not $path.StartsWith($temporary+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'Fixture path escaped its owned directory.' }
    $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path,$Content,[Text.UTF8Encoding]::new($false))
}
try {
    $shipping=@('StartTablefront.exe','TablefrontRuntime.exe','Tablefront.exe','UnityPlayer.dll','UnityCrashHandler64.exe','dstorage.dll','dstoragecore.dll','TablefrontUpdate.json',
        'D3D12/runtime.dll','MonoBleedingEdge/EmbedRuntime/mono.dll','Tablefront_Data/Managed/Game.dll','Tablefront_Data/resources.assets')
    foreach ($path in $shipping) { Write-PlanFixture $path ('fixture '+$path) }
    foreach ($path in @('extra-root.dll','build-report.json','Backup/game.dll','Tablefront_Data/Managed/Game.pdb','Tablefront_Data/Managed/Game.MDB','D3D12/runtime.pdb')) { Write-PlanFixture $path 'excluded fixture' }
    Check 'manifest includes every shipping runtime file and excludes root extras, backups and debug symbols' {
        $actual=@(Get-AutomaticPreviewPayloadManifest -BuildRoot $temporary)
        Require ($actual.Count -eq $shipping.Count)
        foreach ($path in $shipping) { Require (@($actual | Where-Object { $_.path -ceq $path }).Count -eq 1) }
    }
    Check 'manifest uses ordinal forward-slash paths, exact lengths and actual SHA256 bytes' {
        $actual=@(Get-AutomaticPreviewPayloadManifest -BuildRoot $temporary)
        $expectedPaths=[string[]]$shipping.Clone();[Array]::Sort($expectedPaths,[StringComparer]::Ordinal)
        Require (($actual.path -join "`n") -ceq ($expectedPaths -join "`n"))
        foreach ($entry in $actual) {
            $file=Join-Path $temporary $entry.path
            Require ($entry.bytes -eq (Get-Item -LiteralPath $file).Length)
            Require ($entry.sha256 -ceq (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant())
        }
    }
    Check 'manifest canonical digest matches the release publisher build-receipt contract' {
        Import-Module (Join-Path $PSScriptRoot '..\ReleasePackage.psm1') -Force
        $entries=@(Get-AutomaticPreviewPayloadManifest -BuildRoot $temporary)
        $text=($entries | ForEach-Object { $_.path+"`t"+$_.bytes+"`t"+$_.sha256 }) -join "`n"
        $sha=[Security.Cryptography.SHA256]::Create()
        try { $digest=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))).Replace('-','').ToLowerInvariant() }
        finally { $sha.Dispose() }
        Require ($digest -ceq (Get-ReleasePayloadDigest $temporary))
    }
    Check 'missing required launcher fails instead of emitting partial payload evidence' {
        Remove-Item -LiteralPath (Join-Path $temporary 'StartTablefront.exe') -Force
        Reject { @(Get-AutomaticPreviewPayloadManifest -BuildRoot $temporary) }
        Write-PlanFixture 'StartTablefront.exe' 'fixture StartTablefront.exe'
    }
    # Exercise the actual controller's recovery functions without invoking its
    # entry point. The only native/GitHub boundary is replaced in local scope.
    $parseErrors=$null
    $controllerAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'InvokeAutomaticPreview.ps1'),[ref]$null,[ref]$parseErrors)
    if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
    $buildDefinitions=@($controllerAst.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -cin @('Invoke-Native','Assert-BuildInputsClean')},$true))
    if ($buildDefinitions.Count -ne 2) { throw 'The trusted build continuity helpers were not found.' }
    . ([scriptblock]::Create(($buildDefinitions.Extent.Text -join "`n")))
    $buildSource=Join-Path $temporary 'build-source'
    Write-PlanFixture 'build-source/Assets/data.txt' "committed input`n"
    $null=Invoke-Native git @('-C',$buildSource,'init','--quiet','--initial-branch=main')
    $null=Invoke-Native git @('-C',$buildSource,'config','core.autocrlf','true')
    $null=Invoke-Native git @('-C',$buildSource,'add','Assets/data.txt')
    $null=Invoke-Native git @('-C',$buildSource,'-c','user.name=Fixture','-c','user.email=fixture@example.invalid','commit','--quiet','-m','Committed build input')
    $buildCommit=Invoke-Native git @('-C',$buildSource,'rev-parse','HEAD')
    $null=Invoke-Native git @('-C',$buildSource,'config','core.safecrlf','warn')
    Check 'actual build continuity allows canonical Git-equivalent Windows line endings' {
        Write-PlanFixture 'build-source/Assets/data.txt' "committed input`r`n"
        Assert-BuildInputsClean $buildSource $buildCommit
        Write-PlanFixture 'build-source/Assets/data.txt' "committed input`n"
        Assert-BuildInputsClean $buildSource $buildCommit
    }
    Check 'actual build continuity rejects changed committed game input' {
        Write-PlanFixture 'build-source/Assets/data.txt' "changed game input`n"
        Reject { Assert-BuildInputsClean $buildSource $buildCommit }
        Write-PlanFixture 'build-source/Assets/data.txt' "committed input`n"
    }
    Check 'actual build continuity rejects untracked shipping input' {
        Write-PlanFixture 'build-source/Assets/new.txt' 'uncommitted game input'
        Reject { Assert-BuildInputsClean $buildSource $buildCommit }
        Remove-Item -LiteralPath (Join-Path $buildSource 'Assets/new.txt')
    }
    Check 'actual build continuity excludes Editor-only generated files' {
        Write-PlanFixture 'build-source/Assets/Editor/probe.cs' 'editor fixture'
        Write-PlanFixture 'build-source/Assets/Editor.meta' 'editor metadata fixture'
        Assert-BuildInputsClean $buildSource $buildCommit
    }
    Check 'actual build continuity rejects a different source commit' { Reject { Assert-BuildInputsClean $buildSource ('f'*40) } }
    $definitions=@($controllerAst.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -cin @('Test-PublicationStarted','Test-CompletedRemoteFeed')},$true))
    if ($definitions.Count -ne 2) { throw 'The trusted controller recovery helpers were not found.' }
    $recoveryHelpers=[scriptblock]::Create(($definitions.Extent.Text -join "`n"))
    function Invoke-RecoveryFixture([bool]$FeedMatches,[bool]$ReceiptPasses) {
        . $recoveryHelpers
        function Import-Module { param([string]$Name,[switch]$Force) }
        function Invoke-Native([string]$Program,[string[]]$Arguments) {
            if ($Program -cne 'git' -or $Arguments -notcontains 'show') { throw 'Unexpected native recovery operation.' }
            if ($Arguments[-1] -ceq 'origin/main:Tools/Updates/PublicKey.xml') { return 'fixture public key' }
            if ($Arguments[-1] -ceq 'origin/main:Updates/preview.json') { return 'fixture signed envelope' }
            throw 'Unexpected recovery Git read.'
        }
        function Read-ReleaseFeed([string]$Json,[string]$PublicKey,[string]$Channel) {
            if ($Json -cne 'fixture signed envelope' -or $Channel -cne 'preview') { throw 'Unexpected recovery feed input.' }
            return $fixtureFeed
        }
        function Get-ReleaseRemote([string]$RepoRoot,[string]$ReleaseTag,[string]$SourceCommit) { return $fixtureRelease }
        Write-PlanFixture 'recovery/Tablefront-Setup-v0.8.0.exe' 'inert installer fixture'
        Write-PlanFixture 'Tools/Updates/PublicKey.xml' 'fixture public key'
        $installer=Join-Path $temporary 'recovery/Tablefront-Setup-v0.8.0.exe'
        $key=Join-Path $temporary 'Tools/Updates/PublicKey.xml'
        $hash=(Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToLowerInvariant()
        $length=(Get-Item -LiteralPath $installer).Length
        $url='https://github.com/life423/tablefront/releases/download/v0.8.0-preview.1/Tablefront-Setup-v0.8.0.exe'
        $fixtureFeed=[pscustomobject]@{schema=1;application='tablefront';platform='windows-x64';channel='preview';version='0.8.0';sha256=$hash;size=$length;installerUrl=$url}
        if (!$FeedMatches) { $fixtureFeed.sha256='f'*64 }
        $fixtureRelease=[pscustomobject]@{isDraft=$false;isPrerelease=$true;assets=@([pscustomobject]@{name='Tablefront-Setup-v0.8.0.exe';size=$length;digest=('sha256:'+$hash);url=$url})}
        $build=[ordered]@{schema=1;application='tablefront';version='0.8.0';channel='preview';installerSHA256=$hash;installerBytes=$length;sourceInputsSHA256=('c'*64);sourceCommit=$source;payloadManifestSHA256=('d'*64);publicKeySHA256=(Get-FileHash -LiteralPath $key -Algorithm SHA256).Hash.ToLowerInvariant();createdUtc=[DateTime]::UtcNow.AddMinutes(-1).ToString('o')}
        $validation=[ordered]@{schema=1;application='tablefront';version='0.8.0';channel='preview';sourceCommit=$source;installerSHA256=$hash;sourceInputsSHA256=('c'*64);scope='gameplay';passed=$ReceiptPasses;playableVerified=$true;checks=@('fixture hosted package evidence');validatedUtc=[DateTime]::UtcNow.ToString('o')}
        Write-PlanFixture 'recovery/build.json' ($build | ConvertTo-Json)
        Write-PlanFixture 'recovery/validation.json' ($validation | ConvertTo-Json)
        $pending=@{sourceRoot=$temporary;sourceCommit=$source;stage='FeedPublishing';version='0.8.0';releaseTag='v0.8.0-preview.1';installerPath=$installer;buildReceiptPath=(Join-Path $temporary 'recovery/build.json');validationPath=(Join-Path $temporary 'recovery/validation.json')}
        return Test-CompletedRemoteFeed $pending $temporary
    }
    Check 'actual controller recovers a completed remote feed with the full public-asset package contract' { Require (Invoke-RecoveryFixture $true $true) }
    Check 'actual controller leaves a mismatching remote feed pending' { Require (-not (Invoke-RecoveryFixture $false $true)) }
    Check 'actual controller cannot finalize recovery from an invalid package receipt' { Reject { Invoke-RecoveryFixture $true $false } }
} finally {
    $resolved=[IO.Path]::GetFullPath($temporary)
    $tempBase=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
    if (-not $resolved.StartsWith($tempBase,[StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetFileName($resolved) -notlike 'TablefrontPreviewPlan-*' -or
        -not (Test-Path -LiteralPath (Join-Path $resolved '.fixture-owned') -PathType Leaf)) { throw 'Refusing cleanup outside the verified plan fixture directory.' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}

$failed=@($results | Where-Object { -not $_.passed }).Count
$report=[ordered]@{suite='Tablefront automatic preview plan policy tests';completedUtc=[DateTime]::UtcNow.ToString('o');passed=$results.Count-$failed;failed=$failed;tests=@($results)}
$resultFull=[IO.Path]::GetFullPath($ResultPath)
$null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($resultFull))
[IO.File]::WriteAllText($resultFull,($report | ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
if ($failed) {
    $results | Where-Object { -not $_.passed } | Format-Table name,error -Wrap | Out-String | Write-Output
    throw "$failed automatic preview plan tests failed. See $resultFull"
}
Write-Output "Passed $($results.Count) automatic preview plan tests. Report: $resultFull"
