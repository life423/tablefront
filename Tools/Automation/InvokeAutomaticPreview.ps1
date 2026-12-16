#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ConfigPath,
    [switch]$VerifyPipelineOnly,
    [switch]$RetryFailed
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Import-Module (Join-Path $PSScriptRoot 'AutomaticPreviewPlan.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'PreviewCandidate.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'PreviewPackageGate.psm1') -Force
$config=Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
Assert-AutomaticPreviewConfig $config
$root=[IO.Path]::GetFullPath($config.workingRoot)
if (!(Test-Path -LiteralPath $root -PathType Container)) { throw 'Install the controller and reviewed baseline before polling.' }
$statePath=Join-Path $root 'state.json'
$script:state=$null
$mutex=[Threading.Mutex]::new($false,'Local\TablefrontAutomaticPreviewPublisher')
$locked=$false
$priorEnvironment=@{}
foreach ($entry in @(@('GIT_TERMINAL_PROMPT','0'),@('GCM_INTERACTIVE','0'),@('GH_PROMPT_DISABLED','1'))) {
    $priorEnvironment[$entry[0]]=[Environment]::GetEnvironmentVariable($entry[0],'Process')
    [Environment]::SetEnvironmentVariable($entry[0],$entry[1],'Process')
}
function Invoke-Native([string]$Program,[string[]]$Arguments) {
    $output=@(& $Program @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "$Program failed ($LASTEXITCODE): $($output -join ' ')" }
    return $output -join "`n"
}
function Save-State {
    $script:state.updatedUtc=[DateTimeOffset]::UtcNow.ToString('o')
    $temp=$statePath+'.tmp'
    [IO.File]::WriteAllText($temp,($script:state|ConvertTo-Json -Depth 12),[Text.UTF8Encoding]::new($false))
    [IO.File]::Move($temp,$statePath,$true)
}
function New-IsolatedClone([string]$Path,[string]$Commit) {
    if (Test-Path -LiteralPath $Path) { throw 'Use a new isolated clone; existing work is never reset or deleted.' }
    $null=Invoke-Native git @('clone','--quiet','--no-hardlinks','--branch','main','https://github.com/life423/tablefront.git',$Path)
    if ((Invoke-Native git @('-C',$Path,'rev-parse','HEAD')) -cne $Commit) { throw 'Main advanced while cloning; defer this candidate.' }
    $null=Invoke-Native git @('-C',$Path,'config','user.name','Tablefront Preview Publisher')
    $null=Invoke-Native git @('-C',$Path,'config','user.email','life423@users.noreply.github.com')
}
function Assert-CurrentCandidate([string]$Expected) {
    $current=Get-PreviewCandidate
    if (!$current.Ready -or $current.SourceCommit -cne $Expected) { throw "Candidate is no longer the latest validated main: $($current.Reason)" }
}
function Assert-BuildInputsClean([string]$Source,[string]$ExpectedCommit) {
    if ((Invoke-Native git @('-C',$Source,'rev-parse','HEAD')) -cne $ExpectedCommit) { throw 'The build checkout no longer matches its committed source.' }
    $paths=@('Assets','Packages','ProjectSettings','Tools/TablefrontBootstrap.cs','Tools/TablefrontLauncher.cs',
        'Tools/Updates/UpdateClient.cs','Tools/Updates/UpdateEnvironment.cs','Tools/Updates/TablefrontUpdater.cs','Tools/Updates/PublicKey.xml','Installer/Tablefront.iss',
        ':(top,exclude)Assets/Editor',':(top,exclude)Assets/Editor.meta')
    # Unity rewrites YAML with LF on Windows. Compare canonical Git content,
    # then check untracked inputs separately; status can report EOL-only dirt.
    $changed=Invoke-Native git (@('-C',$Source,'-c','core.safecrlf=false','diff','--name-only','HEAD','--')+$paths)
    $untracked=Invoke-Native git (@('-C',$Source,'ls-files','--others','--exclude-standard','--')+$paths)
    $dirty=($changed+"`n"+$untracked).Trim()
    if ($dirty) { throw "Unity validation/build changed committed shipping inputs; no package can attest this source. Inspect the isolated checkout: $dirty" }
}
function Write-Json([string]$Path,$Value) {
    [IO.File]::WriteAllText($Path,($Value|ConvertTo-Json -Depth 12),[Text.UTF8Encoding]::new($false))
}
function Complete-PublishedState($Pending,[string]$RunUrl) {
    $state.baselineCommit=$Pending.sourceCommit; $state.baselineVersion=$Pending.version
    $state.lastPublished=$Pending.Clone(); $state.lastPublished.runUrl=$RunUrl
    $state.pending=$null; $state.blockedCommit=''; $state.lastError=''; Save-State
}
function Test-PublicationStarted($Pending) {
    return $null -ne $Pending -and ($Pending.stage -cin @('Publishing','Published','FeedPublishing') -or
        ($Pending.Contains('publicationStarted') -and $Pending.publicationStarted -eq $true))
}
function Test-CompletedRemoteFeed($Pending,[string]$Catalog) {
    if (!(Test-PublicationStarted $Pending)) { return $false }
    # A push can succeed just before this process stops. Recover that fact from
    # the signed remote feed and exact public asset, without resetting a clone,
    # moving a tag, re-signing anything, or depending on the new feed commit's CI.
    Import-Module (Join-Path $Pending.sourceRoot 'Tools/ReleasePackage.psm1') -Force
    $public=Invoke-Native git @('-C',$Catalog,'show','origin/main:Tools/Updates/PublicKey.xml')
    $feed=Read-ReleaseFeed (Invoke-Native git @('-C',$Catalog,'show','origin/main:Updates/preview.json')) $public 'preview'
    $installer=Get-Item -LiteralPath $Pending.installerPath
    $hash=(Get-FileHash -LiteralPath $installer.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    if (!(Test-AutomaticPreviewFeedMatch $feed $Pending.version $Pending.releaseTag $hash $installer.Length)) { return $false }
    $build=Read-ReleaseJson $Pending.buildReceiptPath; $validation=Read-ReleaseJson $Pending.validationPath
    if ($build.sourceCommit -cne $Pending.sourceCommit -or $validation.sourceCommit -cne $Pending.sourceCommit) { throw 'Interrupted publication receipts belong to different source.' }
    $keyPath=Join-Path $Pending.sourceRoot 'Tools/Updates/PublicKey.xml'
    Assert-ReleaseReceipts $build $validation $Pending.version 'preview' $hash $installer.Length $build.sourceInputsSHA256 (Get-ReleaseSHA256 ([IO.File]::ReadAllBytes($keyPath)))
    $release=Get-ReleaseRemote $Pending.sourceRoot $Pending.releaseTag $Pending.sourceCommit
    if ($null -eq $release) { throw 'The signed remote feed references a missing public release; reconcile the interrupted publication.' }
    Assert-ReleaseAsset $release ([pscustomobject]@{Version=$Pending.version;Channel='preview';Hash=$hash;Size=$installer.Length;Url=$feed.installerUrl;Installer=$installer.FullName})
    return $true
}
try {
    try { $locked=$mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked=$true }
    if (!$locked) { Write-Output 'Another preview check is already running.'; return }
    if (!(Test-Path -LiteralPath $statePath)) { throw 'Install the controller and its reviewed baseline before starting automatic publication.' }
    $script:state=Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
    if ($state.schema -ne 1 -or $state.repository -cne 'life423/tablefront' -or $state.channel -cne 'preview') { throw 'Invalid preview state.' }
    if ($state.baselineCommit -cnotmatch '^[a-f0-9]{40}$') { throw 'Preview state needs a reviewed canonical baseline commit.' }
    foreach ($entry in @(@('pending',$null),@('blockedCommit',''),@('lastError',''),@('abandonedCandidates',@()),@('lastVerification',$null))) {
        if (!$state.Contains($entry[0])) { $state[$entry[0]]=$entry[1] }
    }
    $candidate=Get-PreviewCandidate
    $readOnlyRecovery=(!$candidate.Ready -and (Test-PublicationStarted $state.pending) -and $candidate.SourceCommit -cmatch '^[a-f0-9]{40}$')
    if (!$candidate.Ready -and !$readOnlyRecovery) { Write-Output "Waiting: $($candidate.Reason)"; return }
    $commit=$candidate.SourceCommit
    $reconciliationAlreadyChecked=$null -ne $state.pending -and $state.pending.Contains('recoveryCheckedCommit') -and $state.pending.recoveryCheckedCommit -ceq $commit
    if (!$RetryFailed -and (($state.blockedCommit -ceq $commit -and !(Test-PublicationStarted $state.pending)) -or $reconciliationAlreadyChecked)) {
        Write-Output "This source is blocked after a failed attempt: $commit. Inspect the saved evidence, then retry explicitly. $($state.lastError)"; return
    }
    $catalog=Join-Path $root 'catalog'
    if (!(Test-Path -LiteralPath $catalog)) {
        $null=Invoke-Native git @('clone','--quiet','--no-checkout','https://github.com/life423/tablefront.git',$catalog)
    }
    if ((Invoke-Native git @('-C',$catalog,'remote','get-url','origin')) -cne 'https://github.com/life423/tablefront.git') { throw 'Unexpected catalog origin.' }
    $null=Invoke-Native git @('-C',$catalog,'fetch','--quiet','origin','main','--tags')
    if ((Invoke-Native git @('-C',$catalog,'rev-parse','origin/main')) -cne $commit) { throw 'Main advanced while fetching; defer this candidate.' }
    $pending=$state.pending
    if (Test-CompletedRemoteFeed $pending $catalog) {
        $runUrl=if ($pending.Contains('runUrl')) {$pending.runUrl} else {"https://github.com/life423/tablefront/actions/runs/$($pending.runId)"}
        Complete-PublishedState $pending $runUrl
        Write-Output "Recovered the completed signed preview feed for $($pending.releaseTag); no release assets or source were changed."; return
    }
    if (!$candidate.Ready) { Write-Output "Waiting: $($candidate.Reason)"; return }
    $pendingAction=Get-AutomaticPreviewPendingAction $pending $commit -RetryFailed:$RetryFailed
    if ($pendingAction -ceq 'ReconcilePublic') {
        if (!$pending.Contains('manualReconciliationRequired') -or !$pending.manualReconciliationRequired) {
            $pending.manualReconciliationRequired=$true
            $pending.recoveryCheckedCommit=$commit
            $state.lastError='Main advanced after preview publication started. Inspect the saved publisher clone, public release and signed feed; reconcile normally without reset or force-push.'
            Save-State
        }
        Write-Output $state.lastError; return
    }
    if ($pendingAction -ceq 'Blocked') {
        Write-Output "The pending $($pending.stage) attempt requires review and an explicit -RetryFailed. $($state.lastError)"; return
    }
    if ($pendingAction -cin @('Abandon','RestartBuild')) {
        $state.abandonedCandidates=@($state.abandonedCandidates)+$pending
        $state.pending=$null; $pending=$null; $state.blockedCommit=''; Save-State
    }
    $kind=Get-PreviewChangeKind -RepoRoot $catalog -BaseCommit $state.baselineCommit -Commit $commit
    $decision=Get-AutomaticPreviewDecision -Ready $candidate.Ready -ChangeKind $kind -SourceCommit $commit -BlockedCommit ([string]$state.blockedCommit) -RetryFailed:$RetryFailed -VerifyPipelineOnly:$VerifyPipelineOnly
    if ($decision -ceq 'NoShippingChanges') {
        if (!$state.Contains('lastCheckedCommit') -or $state.lastCheckedCommit -cne $commit) { $state.lastCheckedCommit=$commit; Save-State }
        Write-Output "No shipping changes since the last reviewed preview; no release or player download ($commit)."; return
    }
    if ($decision -ceq 'Blocked') { Write-Output "This source previously failed validation and is blocked: $commit. Fix the source or inspect evidence before an explicit retry."; return }
    if ($null -eq $pending -and $null -ne $state.lastVerification -and $state.lastVerification.sourceCommit -ceq $commit) {
        # Promote the exact privately validated bytes instead of rebuilding a
        # different installer with the same reserved numeric version and tag.
        $pending=$state.lastVerification.Clone(); $pending.verifyOnly=[bool]$VerifyPipelineOnly
        $pending.manualReconciliationRequired=$false; $state.pending=$pending; Save-State
    }
    if ($null -eq $pending) {
        $source=Join-Path $root ('c/p-'+$commit.Substring(0,12)+'-'+[Guid]::NewGuid().ToString('N').Substring(0,8))
        New-IsolatedClone $source $commit
        Import-Module (Join-Path $source 'Tools/ReleasePackage.psm1') -Force
        $feed=Read-ReleaseFeed (Get-Content -LiteralPath (Join-Path $source 'Updates/preview.json') -Raw) (Get-Content -LiteralPath (Join-Path $source 'Tools/Updates/PublicKey.xml') -Raw) 'preview'
        $version=Get-NextPreviewVersion $feed.version -ReservedVersions @($state.abandonedCandidates | ForEach-Object { $_.version })
        if ($null -ne $state.lastVerification -and $state.lastVerification.version -ceq $version) {
            throw 'A private verification draft reserves this next version for different source. Reconcile that owned proof draft and its state before building another package; it will not be overwritten.'
        }
        $id=$commit.Substring(0,12)+'-'+[Guid]::NewGuid().ToString('N').Substring(0,8)
        $job=Join-Path $root ('c/'+$id)
        $null=[IO.Directory]::CreateDirectory($job)
        $pending=@{sourceCommit=$commit;version=$version;releaseTag="v$version-preview.1";scope=$(if($kind -ceq 'Packaging'){'packaging'}else{'gameplay'});stage='Building';jobRoot=$job;sourceRoot=$source;verifyOnly=[bool]$VerifyPipelineOnly;runId=0;runAttempt=0;validationPath=''}
        $state.pending=$pending; Save-State
        $validationSource=Join-Path $job 's'
        New-IsolatedClone $validationSource $commit
        $pwsh=Join-Path $PSHOME 'pwsh.exe'
        if (!(Test-Path -LiteralPath $pwsh -PathType Leaf)) { throw 'The running PowerShell installation has no pwsh.exe.' }
        $simEvidence=@()
        foreach ($suite in @('Mechanics','Neural','Tactics','FrozenTactics','ExpandedSkirmish','BridgeMission','TacticalMission')) {
            $log=Join-Path $job ("simulation-$suite.log")
            $result=Invoke-Native $pwsh @('-NoProfile','-NonInteractive','-File',(Join-Path $validationSource "SimulationTests/Run-$suite.ps1"))
            [IO.File]::WriteAllText($log,$result)
            $simEvidence+=@{suite=$suite;passed=$true;log=$log}
        }
        Write-Json (Join-Path $job 'simulation-validation.json') @{schema=1;sourceCommit=$commit;passed=$true;checks=$simEvidence;validatedUtc=[DateTimeOffset]::UtcNow.ToString('o')}
        Assert-CurrentCandidate $commit
        Assert-BuildInputsClean $validationSource $commit
        $buildOutput=Join-Path $job 'player'
        $build=& (Join-Path $PSScriptRoot 'BuildPreviewPlayer.ps1') -ProjectPath $validationSource -OutputDirectory $buildOutput -CandidateId $id -Version $version -UnityCliPath $config.unityCliPath
        if (!$build.passed -or $build.localQaPerformed -or $build.playerVersion -cne $version) { throw 'The production-only build evidence is invalid.' }
        Assert-BuildInputsClean $validationSource $commit
        $player=$build.productionPlayerRoot
        $null=& (Join-Path $source 'Tools/BuildLauncher.ps1') -BuildDirectory $player
        $packages=Join-Path $job 'package'
        $null=& (Join-Path $source 'Installer/BuildInstaller.ps1') -BuildDirectory $player -OutputDirectory $packages -CompilerPath $config.compilerPath -Version $version -Channel preview -PlayerBuildSource $commit
        $pending.installerPath=Join-Path $packages "Tablefront-Setup-v$version.exe"
        $pending.buildReceiptPath=$pending.installerPath+'.release.json'
        $receipt=Get-Content -LiteralPath $pending.buildReceiptPath -Raw|ConvertFrom-Json -AsHashtable
        $receipt.declaredPlayerVersion=$build.playerVersion
        Write-Json $pending.buildReceiptPath $receipt
        $manifest=@(Get-AutomaticPreviewPayloadManifest -BuildRoot $player)
        $lines=[string[]]@($manifest | ForEach-Object {$_.path+"`t"+$_.bytes+"`t"+$_.sha256})
        [Array]::Sort($lines,[StringComparer]::Ordinal)
        if ((Get-ReleaseSHA256 ([Text.Encoding]::UTF8.GetBytes(($lines -join "`n")))) -cne $receipt.payloadManifestSHA256) { throw 'The hosted manifest does not match the installer build receipt payload.' }
        $pending.payloadManifestPath=Join-Path $packages 'payload-manifest.json'
        Write-Json $pending.payloadManifestPath $manifest
        $pending.notesFile=Join-Path $packages 'release-notes.md'
        $url="https://github.com/life423/tablefront/releases/download/$($pending.releaseTag)/Tablefront-Setup-v$version.exe"
        $notes="[Download Tablefront for Windows (.exe)]($url)`n`nThis preview contains the latest validated game changes. Installed preview copies update automatically after the game closes.`n`n## Changes`n`n"
        $changes=Invoke-Native git @('-C',$catalog,'log','--format=- %s',"$($state.baselineCommit)..$commit",'--','Assets','Packages','ProjectSettings','Installer/Tablefront.iss','Tools/TablefrontBootstrap.cs','Tools/TablefrontLauncher.cs','Tools/Updates')
        $notes+=$changes+"`n`n## Validation`n`nSource checks, seven simulation suites, a production Unity build, and an isolated Windows installer/game check. Visual quality and game feel still need human playtesting before a stable release.`n"
        [IO.File]::WriteAllText($pending.notesFile,$notes,[Text.UTF8Encoding]::new($false))
        $pending.stage='Built'; Save-State
    } elseif ($pending.stage -ceq 'Building') {
        throw 'An interrupted build has no passing package evidence. Inspect it and retry explicitly with a fresh candidate directory.'
    }
    if ([bool]$pending.verifyOnly -ne [bool]$VerifyPipelineOnly) { throw 'Resume the pending candidate using its original verification-only mode.' }
    if ($RetryFailed) { $pending.manualReconciliationRequired=$false }
    $source=$pending.sourceRoot
    Import-Module (Join-Path $source 'Tools/ReleasePackage.psm1') -Force
    $packageArgs=@{SourceRoot=$source;SourceCommit=$commit;Version=$pending.version;ReleaseTag=$pending.releaseTag;InstallerPath=$pending.installerPath;BuildReceiptPath=$pending.buildReceiptPath;PayloadManifestPath=$pending.payloadManifestPath;NotesFile=$pending.notesFile}
    Assert-CurrentCandidate $commit
    $package=New-PreviewDraft @packageArgs
    if (!$pending.Contains('publicationStarted') -or !$pending.publicationStarted) { $pending.stage='Draft' }; Save-State
    $validationArgs=@{SourceCommit=$commit;Version=$pending.version;ReleaseTag=$pending.releaseTag;InstallerSHA256=$package.InstallerSHA256;SourceInputsSHA256=$package.SourceInputsSHA256;PayloadManifestSHA256=$package.PayloadManifestSHA256;PayloadManifestFileSHA256=$package.PayloadManifestFileSHA256;ValidationScope=$pending.scope}
    $run=Start-PreviewPackageValidation @validationArgs -Retry:$RetryFailed
    $pending.runId=$run.RunId; $pending.runAttempt=$run.RunAttempt; $pending.stage='Validating'; Save-State
    $run=Wait-PreviewPackageValidation @validationArgs -RunId $run.RunId -TimeoutSeconds 2400 -PollSeconds 20
    $pending.runAttempt=$run.RunAttempt; $pending.runUrl=$run.RunUrl
    $download=Join-Path $pending.jobRoot ('hosted-validation-'+[Guid]::NewGuid().ToString('N'))
    $validation=Get-PreviewValidationReceipt @validationArgs -RunId $run.RunId -RunAttempt $run.RunAttempt -Destination $download
    $pending.validationPath=$validation.Path; $pending.stage='Validated'; Save-State
    Assert-CurrentCandidate $commit
    $preflight=@{RepoRoot=$source;InstallerPath=$pending.installerPath;Version=$pending.version;Channel='preview';ReleaseTag=$pending.releaseTag;BuildReceiptPath=$pending.buildReceiptPath;ValidationReceiptPath=$validation.Path;PrivateKeyPath=$config.privateKeyPath;Resume=$true}
    $null=Get-ReleasePreflight @preflight
    if ($VerifyPipelineOnly) {
        if ($package.ExistingPublic) { throw 'Verification-only mode requires a private draft; an existing public release is not private pipeline proof.' }
        $state.lastVerification=$pending.Clone(); $state.lastVerification.runUrl=$validation.RunUrl
        $state.pending=$null; $state.blockedCommit=''; $state.lastError=''; Save-State
        Write-Output "Pipeline verified with a private draft; no public release or signed feed changed. Evidence: $($validation.RunUrl)"; return
    }
    $pending.publicationStarted=$true; $pending.stage='Publishing'; Save-State
    $null=Complete-PreviewDraft @packageArgs -ValidationReceiptPath $validation.Path -RunId $run.RunId -RunAttempt $run.RunAttempt -ValidationScope $pending.scope
    $pending.stage='Published'; Save-State
    $pending.stage='FeedPublishing'; Save-State
    $null=& (Join-Path $source 'Tools/PublishWindowsUpdate.ps1') -InstallerPath $pending.installerPath -Version $pending.version -Channel preview -ReleaseTag $pending.releaseTag -NotesFile $pending.notesFile -BuildReceiptPath $pending.buildReceiptPath -ValidationReceiptPath $validation.Path -PrivateKeyPath $config.privateKeyPath -Resume
    Complete-PublishedState $pending $validation.RunUrl
    Write-Output "Published automatic preview $($pending.releaseTag). Stable was not changed. Validation: $($validation.RunUrl)"
} catch {
    if ($null -ne $script:state) {
        $state.lastError=$_.Exception.Message
        if ($null -ne $state.pending) {
            $state.blockedCommit=$state.pending.sourceCommit
            $state.pending.manualReconciliationRequired=$true
            if ((Test-PublicationStarted $state.pending) -and (Get-Variable -Name commit -ErrorAction SilentlyContinue)) { $state.pending.recoveryCheckedCommit=$commit }
        } elseif (Get-Variable -Name commit -ErrorAction SilentlyContinue) { $state.blockedCommit=$commit }
        Save-State
    }
    throw
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
    foreach ($name in $priorEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name,$priorEnvironment[$name],'Process') }
}
