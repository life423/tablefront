#requires -Version 7.0
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$script:PackageRepository='life423/tablefront'
$script:PackageWorkflow='.github/workflows/validate-preview-package.yml'

# The delegate receives one string[] gh argument vector and returns raw stdout.
# Tests replace this boundary; production uses the maintainer's existing gh login.
function Invoke-PackageGh([scriptblock]$GitHub,[string[]]$Arguments) {
    if ($null -ne $GitHub) { return & $GitHub -Arguments $Arguments }
    $response=@(& gh @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "GitHub package operation failed: $($response -join ' ')" }
    return $response -join "`n"
}
function Read-PackageApi([scriptblock]$GitHub,[string]$Path) {
    return (Invoke-PackageGh $GitHub @('api','--method','GET',$Path)) | ConvertFrom-Json
}
function Get-PackageField($Record,[string]$Name) {
    if ($null -eq $Record -or $null -eq $Record.PSObject.Properties[$Name]) { throw "Package evidence is missing $Name." }
    return $Record.$Name
}
function Get-PackageId($Value) {
    $id=0L
    if ([string]$Value -cnotmatch '^[1-9][0-9]*$' -or -not [long]::TryParse([string]$Value,[ref]$id)) { throw 'Invalid GitHub evidence ID or attempt.' }
    return $id
}
function Read-PackageJson([string]$Path) {
    $file=Get-Item -LiteralPath $Path
    if ($file.Length -le 0 -or $file.Length -gt 1MB) { throw 'Package JSON evidence must contain 1 byte to 1 MB.' }
    return Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
}
function Get-PackageHash([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Assert-PackageTuple([string]$SourceCommit,[string]$Version,[string]$ReleaseTag,[string]$InstallerSHA256,[string]$SourceInputsSHA256,[string]$PayloadManifestSHA256) {
    if ($SourceCommit -cnotmatch '^[a-f0-9]{40}$' -or $Version -cnotmatch '^\d+\.\d+\.\d+(\.\d+)?$' -or
        $ReleaseTag -cnotmatch ('^v'+[regex]::Escape($Version)+'-preview\.[1-9][0-9]*$')) { throw 'A canonical source SHA, numeric version and matching preview tag are required.' }
    $null=[version]$Version
    foreach ($hash in @($InstallerSHA256,$SourceInputsSHA256,$PayloadManifestSHA256)) {
        if ($hash -cnotmatch '^[a-f0-9]{64}$') { throw 'Package evidence requires lowercase SHA256 digests.' }
    }
}
function Assert-PackageMain([scriptblock]$GitHub,[string]$SourceCommit) {
    $reference=Read-PackageApi $GitHub 'repos/life423/tablefront/git/ref/heads/main'
    $target=Get-PackageField $reference 'object'
    if ((Get-PackageField $reference 'ref') -cne 'refs/heads/main' -or (Get-PackageField $target 'type') -cne 'commit' -or
        (Get-PackageField $target 'sha') -cne $SourceCommit) { throw 'Main no longer matches the package source; wait for the current source to validate.' }
}
function Get-PackageLocal([string]$SourceRoot,[string]$SourceCommit,[string]$Version,[string]$ReleaseTag,[string]$InstallerPath,[string]$BuildReceiptPath,[string]$PayloadManifestPath,[string]$NotesFile) {
    if (-not (Test-Path -LiteralPath $SourceRoot -PathType Container)) { throw 'SourceRoot must be an existing source checkout.' }
    $installer=Get-Item -LiteralPath $InstallerPath
    if ($installer.PSIsContainer -or $installer.Name -cne "Tablefront-Setup-v$Version.exe" -or $installer.Length -le 0 -or $installer.Length -gt 2GB) { throw 'Installer filename or size does not match the preview package.' }
    $build=Read-PackageJson $BuildReceiptPath
    $null=Read-PackageJson $PayloadManifestPath
    $hash=Get-PackageHash $installer.FullName
    $inputs=[string](Get-PackageField $build 'sourceInputsSHA256')
    $payload=[string](Get-PackageField $build 'payloadManifestSHA256')
    Assert-PackageTuple $SourceCommit $Version $ReleaseTag $hash $inputs $payload
    foreach ($pair in @(@('schema',1),@('application','tablefront'),@('sourceCommit',$SourceCommit),@('version',$Version),@('channel','preview'),@('installerSHA256',$hash),@('installerBytes',$installer.Length))) {
        if ((Get-PackageField $build $pair[0]) -cne $pair[1]) { throw "Build receipt does not match $($pair[0])." }
    }
    $notes=Get-Item -LiteralPath $NotesFile
    if ($notes.PSIsContainer -or $notes.Length -le 0 -or $notes.Length -gt 1MB) { throw 'A nonempty release notes file is required.' }
    $notesText=Get-Content -LiteralPath $notes.FullName -Raw
    if ($notesText -match '(?m)^#\s+') { throw 'Release notes must not repeat the GitHub title as an H1.' }
    $url="https://github.com/life423/tablefront/releases/download/$ReleaseTag/$($installer.Name)"
    $links=[regex]::Matches($notesText,'https://github\.com/life423/tablefront/releases/download/[^\s)<>]+')
    if ($links.Count -ne 1 -or $links[0].Value -cne $url) { throw 'Release notes must have one installer link for this exact preview.' }
    return [pscustomobject]@{
        SourceCommit=$SourceCommit;Version=$Version;ReleaseTag=$ReleaseTag;InstallerPath=$installer.FullName
        InstallerSHA256=$hash;InstallerBytes=$installer.Length;SourceInputsSHA256=$inputs;PayloadManifestSHA256=$payload;PayloadManifestFileSHA256=(Get-PackageHash $PayloadManifestPath)
        BuildReceiptPath=(Get-Item -LiteralPath $BuildReceiptPath).FullName;PayloadManifestPath=(Get-Item -LiteralPath $PayloadManifestPath).FullName;NotesFile=$notes.FullName
    }
}
function Set-PackageExactFile([string]$Path,[byte[]]$Bytes) {
    if (Test-Path -LiteralPath $Path) {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf) -or
            -not [Linq.Enumerable]::SequenceEqual[byte]([byte[]][IO.File]::ReadAllBytes($Path),$Bytes)) { throw "Existing staging file differs: $Path" }
    } else { [IO.File]::WriteAllBytes($Path,$Bytes) }
}
function Get-PackageAssets($Package,[switch]$Stage) {
    $directory=Join-Path ([IO.Path]::GetDirectoryName($Package.InstallerPath)) ('.preview-draft-assets-'+$Package.ReleaseTag)
    if ($Stage) { $null=[IO.Directory]::CreateDirectory($directory) }
    $checksum=[Text.Encoding]::ASCII.GetBytes($Package.InstallerSHA256+' *'+[IO.Path]::GetFileName($Package.InstallerPath)+"`r`n")
    $definitions=@(
        @([IO.Path]::GetFileName($Package.InstallerPath),$Package.InstallerPath,$null),
        @('build-receipt.json',(Join-Path $directory 'build-receipt.json'),[IO.File]::ReadAllBytes($Package.BuildReceiptPath)),
        @('payload-manifest.json',(Join-Path $directory 'payload-manifest.json'),[IO.File]::ReadAllBytes($Package.PayloadManifestPath)),
        @("SHA256SUMS-v$($Package.Version).txt",(Join-Path $directory "SHA256SUMS-v$($Package.Version).txt"),$checksum)
    )
    foreach ($definition in $definitions) {
        if ($null -ne $definition[2] -and $Stage) { Set-PackageExactFile $definition[1] $definition[2] }
        if ($null -eq $definition[2]) { $length=$Package.InstallerBytes; $digest=$Package.InstallerSHA256 }
        else {
            $length=$definition[2].Length
            $sha=[Security.Cryptography.SHA256]::Create()
            try { $digest=[BitConverter]::ToString($sha.ComputeHash($definition[2])).Replace('-','').ToLowerInvariant() } finally { $sha.Dispose() }
        }
        [pscustomobject]@{Name=$definition[0];Path=$definition[1];Size=$length;SHA256=$digest}
    }
}
function Get-PackageRelease([scriptblock]$GitHub,[string]$ReleaseTag) {
    try { return Read-PackageApi $GitHub "repos/life423/tablefront/releases/tags/$ReleaseTag" }
    catch { if ($_.Exception.Message -notmatch 'HTTP 404|Not Found.*404|release not found') { throw } }
    # GitHub's by-tag endpoint omits private drafts even for an authorized
    # maintainer. Enumerate complete pages, then refresh the unique release ID.
    # Never interpret a truncated or ambiguous listing as permission to create.
    $matches=[Collections.Generic.List[object]]::new()
    $complete=$false
    for ($page=1;$page -le 100;$page++) {
        $releases=@(Read-PackageApi $GitHub "repos/life423/tablefront/releases?per_page=100&page=$page")
        if ($releases.Count -gt 100) { throw 'Release listing exceeded its requested page size.' }
        foreach ($release in $releases) {
            if ((Get-PackageField $release 'tag_name') -ceq $ReleaseTag) {
                $null=Get-PackageId (Get-PackageField $release 'id')
                $matches.Add($release)
                if ($matches.Count -gt 1) { throw 'Multiple release records match the preview tag; reconcile them without replacing assets.' }
            }
        }
        if ($releases.Count -lt 100) { $complete=$true; break }
    }
    if (!$complete) { throw 'Release listing exceeded its pagination bound; no draft can be created safely.' }
    if ($matches.Count -eq 0) { return $null }
    $id=Get-PackageId $matches[0].id
    $release=Read-PackageApi $GitHub "repos/life423/tablefront/releases/$id"
    if ((Get-PackageId (Get-PackageField $release 'id')) -ne $id -or (Get-PackageField $release 'tag_name') -cne $ReleaseTag) {
        throw 'The listed preview release changed identity during lookup.'
    }
    return $release
}
function Assert-PackageTag([scriptblock]$GitHub,[string]$ReleaseTag,[string]$SourceCommit,[bool]$AllowMissing) {
    try { $reference=Read-PackageApi $GitHub "repos/life423/tablefront/git/ref/tags/$ReleaseTag" }
    catch { if ($AllowMissing -and $_.Exception.Message -match 'HTTP 404|Not Found.*404') { return }; throw }
    if ((Get-PackageField $reference 'ref') -cne "refs/tags/$ReleaseTag") { throw 'Release tag reference differs.' }
    $target=Get-PackageField $reference 'object'
    for ($depth=0;$depth -lt 5;$depth++) {
        $sha=[string](Get-PackageField $target 'sha')
        if ($sha -cnotmatch '^[a-f0-9]{40}$') { throw 'Release tag has an invalid target.' }
        if ((Get-PackageField $target 'type') -ceq 'commit') {
            if ($sha -cne $SourceCommit) { throw 'Release tag already points to different source; it will not be moved.' }
            return
        }
        if ((Get-PackageField $target 'type') -cne 'tag') { throw 'Release tag does not resolve to a commit.' }
        $tag=Read-PackageApi $GitHub "repos/life423/tablefront/git/tags/$sha"
        $target=Get-PackageField $tag 'object'
    }
    throw 'Release tag nesting exceeds its validation bound.'
}
function Assert-PackageRelease($Release,$Package,$Assets,[bool]$AllowMissingAssets) {
    $null=Get-PackageId (Get-PackageField $Release 'id')
    if ((Get-PackageField $Release 'tag_name') -cne $Package.ReleaseTag -or
        (Get-PackageField $Release 'target_commitish') -cne $Package.SourceCommit -or
        (Get-PackageField $Release 'prerelease') -isnot [bool] -or $Release.prerelease -ne $true -or
        (Get-PackageField $Release 'draft') -isnot [bool]) { throw 'Existing release is not the exact source-bound preview.' }
    $remoteAssets=@(Get-PackageField $Release 'assets')
    $knownNames=@($Assets | ForEach-Object Name)
    if (@($remoteAssets | Where-Object { (Get-PackageField $_ 'name') -cnotin $knownNames }).Count) { throw 'The preview contains unexpected assets; none will be removed or replaced.' }
    foreach ($asset in $Assets) {
        $matches=@($remoteAssets | Where-Object { (Get-PackageField $_ 'name') -ceq $asset.Name })
        if ($matches.Count -eq 0 -and $AllowMissingAssets) { continue }
        if ($matches.Count -ne 1 -or (Get-PackageField $matches[0] 'state') -cne 'uploaded' -or
            (Get-PackageField $matches[0] 'size') -ne $asset.Size -or
            (Get-PackageField $matches[0] 'digest') -cne ('sha256:'+$asset.SHA256)) { throw "Existing preview asset differs or is missing: $($asset.Name). Assets are never overwritten." }
    }
}
function New-PreviewDraft {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceRoot,[Parameter(Mandatory)][string]$SourceCommit,
        [Parameter(Mandatory)][string]$Version,[Parameter(Mandatory)][string]$ReleaseTag,
        [Parameter(Mandatory)][string]$InstallerPath,[Parameter(Mandatory)][string]$BuildReceiptPath,
        [Parameter(Mandatory)][string]$PayloadManifestPath,[Parameter(Mandatory)][string]$NotesFile,[scriptblock]$GitHub,
        [ValidateRange(0,30)][int]$DraftConfirmationTimeoutSeconds=30,
        [ValidateRange(0,5)][int]$DraftPollSeconds=2
    )
    $package=Get-PackageLocal $SourceRoot $SourceCommit $Version $ReleaseTag $InstallerPath $BuildReceiptPath $PayloadManifestPath $NotesFile
    $assets=@(Get-PackageAssets $package -Stage)
    Assert-PackageMain $GitHub $SourceCommit
    $release=Get-PackageRelease $GitHub $ReleaseTag
    if ($null -eq $release) {
        Assert-PackageTag $GitHub $ReleaseTag $SourceCommit $true
        $null=Invoke-PackageGh $GitHub @('release','create',$ReleaseTag,'--repo',$script:PackageRepository,'--target',$SourceCommit,'--title',"Tablefront $Version preview",'--notes-file',$package.NotesFile,'--draft','--prerelease','--latest=false')
        # Creation can succeed before the authenticated release listing sees
        # the draft. Re-read only; never create a second release to retry it.
        $confirmation=[Diagnostics.Stopwatch]::StartNew()
        do {
            Assert-PackageMain $GitHub $SourceCommit
            $release=Get-PackageRelease $GitHub $ReleaseTag
            if ($null -ne $release) {
                if ((Get-PackageField $release 'draft') -ne $true) { throw 'The newly created preview is not a private draft.' }
                Assert-PackageRelease $release $package $assets $true
                Assert-PackageMain $GitHub $SourceCommit
                break
            }
            if ($confirmation.Elapsed.TotalSeconds -ge $DraftConfirmationTimeoutSeconds) {
                throw 'Preview draft creation was not confirmed within its time bound. The draft was not recreated or published; inspect and resume its exact source and assets.'
            }
            if ($DraftPollSeconds -gt 0) {
                $remaining=[Math]::Max(0,($DraftConfirmationTimeoutSeconds-$confirmation.Elapsed.TotalSeconds))
                Start-Sleep -Milliseconds ([int][Math]::Min(($DraftPollSeconds*1000),($remaining*1000)))
            }
        } while ($true)
    }
    $draft=[bool](Get-PackageField $release 'draft')
    Assert-PackageRelease $release $package $assets $draft
    Assert-PackageTag $GitHub $ReleaseTag $SourceCommit $draft
    if ($draft) {
        foreach ($asset in $assets) {
            $release=Get-PackageRelease $GitHub $ReleaseTag
            Assert-PackageRelease $release $package $assets $true
            if ($release.draft -ne $true) { throw 'The draft became public during staging; no more assets will be uploaded.' }
            if (@($release.assets | Where-Object { $_.name -ceq $asset.Name }).Count) { continue }
            Assert-PackageMain $GitHub $SourceCommit
            $null=Invoke-PackageGh $GitHub @('release','upload',$ReleaseTag,$asset.Path,'--repo',$script:PackageRepository)
            $release=Get-PackageRelease $GitHub $ReleaseTag
            Assert-PackageRelease $release $package $assets $true
            if ($release.draft -ne $true) { throw 'The draft became public during staging; publication must be reconciled.' }
            $uploaded=@($release.assets | Where-Object { $_.name -ceq $asset.Name })
            if ($uploaded.Count -ne 1) { throw 'Uploaded draft asset was not confirmed.' }
        }
    }
    Assert-PackageRelease $release $package $assets $false
    Assert-PackageMain $GitHub $SourceCommit
    $package | Add-Member -NotePropertyName ExistingPublic -NotePropertyValue (-not $draft)
    $package | Add-Member -NotePropertyName ReleaseId -NotePropertyValue ([long]$release.id)
    return $package
}
function Get-PackageWorkflow([scriptblock]$GitHub) {
    $workflow=Read-PackageApi $GitHub 'repos/life423/tablefront/actions/workflows/validate-preview-package.yml'
    if ((Get-PackageField $workflow 'path') -cne $script:PackageWorkflow -or (Get-PackageField $workflow 'state') -cne 'active') { throw 'Canonical package-validation workflow is unavailable.' }
    return Get-PackageId (Get-PackageField $workflow 'id')
}
function Get-PackageRunList([scriptblock]$GitHub,[long]$WorkflowId,[string]$SourceCommit,[string]$Title) {
    $page=Read-PackageApi $GitHub "repos/life423/tablefront/actions/workflows/$WorkflowId/runs?branch=main&event=workflow_dispatch&head_sha=$SourceCommit&per_page=100"
    $runs=@(Get-PackageField $page 'workflow_runs')
    if ((Get-PackageField $page 'total_count') -ne $runs.Count -or $runs.Count -gt 100) { throw 'Package-validation run listing is incomplete.' }
    $matching=@($runs | Where-Object { (Get-PackageField $_ 'display_title') -ceq $Title })
    foreach ($run in $matching) { $null=Get-PackageId (Get-PackageField $run 'id') }
    return $matching | Sort-Object { [long]$_.id } -Descending | Select-Object -First 1
}
function Assert-PackageRun($Run,[long]$WorkflowId,[string]$SourceCommit,[string]$Title,[long]$RunId=0,[long]$Attempt=0,[switch]$RequireSuccess) {
    $id=Get-PackageId (Get-PackageField $Run 'id')
    $currentAttempt=Get-PackageId (Get-PackageField $Run 'run_attempt')
    $repository=Get-PackageField $Run 'repository'; $headRepository=Get-PackageField $Run 'head_repository'
    if ((Get-PackageField $repository 'full_name') -cne $script:PackageRepository -or
        (Get-PackageField $headRepository 'full_name') -cne $script:PackageRepository -or
        (Get-PackageId (Get-PackageField $repository 'id')) -ne (Get-PackageId (Get-PackageField $headRepository 'id')) -or
        (Get-PackageId (Get-PackageField $Run 'workflow_id')) -ne $WorkflowId -or
        (Get-PackageField $Run 'path') -cne $script:PackageWorkflow -or
        (Get-PackageField $Run 'event') -cne 'workflow_dispatch' -or (Get-PackageField $Run 'head_branch') -cne 'main' -or
        (Get-PackageField $Run 'head_sha') -cne $SourceCommit -or (Get-PackageField $Run 'display_title') -cne $Title -or
        (Get-PackageField $Run 'html_url') -cne "https://github.com/life423/tablefront/actions/runs/$id" -or
        ($RunId -gt 0 -and $RunId -ne $id) -or ($Attempt -gt 0 -and $Attempt -ne $currentAttempt)) { throw 'Package-validation run provenance or latest attempt differs.' }
    if ($RequireSuccess -and ((Get-PackageField $Run 'status') -cne 'completed' -or (Get-PackageField $Run 'conclusion') -cne 'success')) { throw 'Latest package-validation attempt has not passed.' }
}
function ConvertTo-PackageRunResult($Run,[bool]$Reused) {
    return [pscustomobject]@{RunId=[long]$Run.id;RunAttempt=[long]$Run.run_attempt;RunUrl=[string]$Run.html_url;SourceCommit=[string]$Run.head_sha;Reused=$Reused}
}
function Start-PreviewPackageValidation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceCommit,[Parameter(Mandatory)][string]$Version,[Parameter(Mandatory)][string]$ReleaseTag,
        [Parameter(Mandatory)][string]$InstallerSHA256,[Parameter(Mandatory)][string]$SourceInputsSHA256,[Parameter(Mandatory)][string]$PayloadManifestSHA256,[Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{64}$')][string]$PayloadManifestFileSHA256,
        [Parameter(Mandatory)][ValidateSet('gameplay','packaging')][string]$ValidationScope,
        [switch]$Retry,[ValidateRange(0,120)][int]$DiscoveryTimeoutSeconds=60,[ValidateRange(0,60)][int]$PollSeconds=2,[scriptblock]$GitHub
    )
    Assert-PackageTuple $SourceCommit $Version $ReleaseTag $InstallerSHA256 $SourceInputsSHA256 $PayloadManifestSHA256
    Assert-PackageMain $GitHub $SourceCommit
    $workflowId=Get-PackageWorkflow $GitHub
    $title="Validate preview package - $ReleaseTag - $InstallerSHA256"
    $existing=Get-PackageRunList $GitHub $workflowId $SourceCommit $title
    if ($null -ne $existing) {
        Assert-PackageRun $existing $workflowId $SourceCommit $title
        $existingId=[long]$existing.id
        $existing=Read-PackageApi $GitHub "repos/life423/tablefront/actions/runs/$existingId"
        Assert-PackageRun $existing $workflowId $SourceCommit $title $existingId
        if (-not $Retry) {
            if ($existing.status -ceq 'completed' -and $existing.conclusion -cne 'success') { throw 'Latest matching package validation failed. Review it before an explicit retry.' }
            Assert-PackageMain $GitHub $SourceCommit
            return ConvertTo-PackageRunResult $existing $true
        }
        if ($existing.status -cne 'completed') { throw 'An existing package validation is still running; wait rather than dispatching another.' }
    }
    $requested=[DateTimeOffset]::UtcNow
    $null=Invoke-PackageGh $GitHub @('workflow','run','validate-preview-package.yml','--repo',$script:PackageRepository,'--ref','main',
        '-f',"source_commit=$SourceCommit",'-f',"version=$Version",'-f',"tag=$ReleaseTag",'-f',"installer_sha256=$InstallerSHA256",'-f',"source_inputs_sha256=$SourceInputsSHA256",'-f',"payload_manifest_sha256=$PayloadManifestFileSHA256",'-f',"validation_scope=$ValidationScope")
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        Assert-PackageMain $GitHub $SourceCommit
        $run=Get-PackageRunList $GitHub $workflowId $SourceCommit $title
        if ($null -ne $run -and ($null -eq $existing -or [long]$run.id -gt [long]$existing.id)) {
            Assert-PackageRun $run $workflowId $SourceCommit $title
            $created=[DateTimeOffset]::MinValue
            if (-not [DateTimeOffset]::TryParse([string](Get-PackageField $run 'created_at'),[ref]$created) -or $created -lt $requested.AddSeconds(-2)) { throw 'Dispatched package validation could not be bound to this request time.' }
            Assert-PackageMain $GitHub $SourceCommit
            return ConvertTo-PackageRunResult $run $false
        }
        if ($timer.Elapsed.TotalSeconds -ge $DiscoveryTimeoutSeconds) { throw 'Timed out discovering the exact dispatched package-validation run.' }
        if ($PollSeconds -gt 0) { Start-Sleep -Seconds $PollSeconds }
    } while ($true)
}
function Wait-PreviewPackageValidation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceCommit,[Parameter(Mandatory)][string]$Version,[Parameter(Mandatory)][string]$ReleaseTag,
        [Parameter(Mandatory)][string]$InstallerSHA256,[Parameter(Mandatory)][string]$SourceInputsSHA256,[Parameter(Mandatory)][string]$PayloadManifestSHA256,[Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{64}$')][string]$PayloadManifestFileSHA256,
        [Parameter(Mandatory)][ValidateSet('gameplay','packaging')][string]$ValidationScope,[Parameter(Mandatory)][long]$RunId,
        [ValidateRange(0,7200)][int]$TimeoutSeconds=1800,[ValidateRange(0,60)][int]$PollSeconds=10,[scriptblock]$GitHub
    )
    Assert-PackageTuple $SourceCommit $Version $ReleaseTag $InstallerSHA256 $SourceInputsSHA256 $PayloadManifestSHA256
    $null=Get-PackageId $RunId
    $workflowId=Get-PackageWorkflow $GitHub; $title="Validate preview package - $ReleaseTag - $InstallerSHA256"
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        Assert-PackageMain $GitHub $SourceCommit
        $latest=Get-PackageRunList $GitHub $workflowId $SourceCommit $title
        Assert-PackageRun $latest $workflowId $SourceCommit $title $RunId
        $runPath="repos/life423/tablefront/actions/runs/$RunId"
        $run=Read-PackageApi $GitHub $runPath
        Assert-PackageRun $run $workflowId $SourceCommit $title $RunId
        if ((Get-PackageField $run 'status') -ceq 'completed') {
            Assert-PackageRun $run $workflowId $SourceCommit $title $RunId 0 -RequireSuccess
            $attempt=[long]$run.run_attempt
            $page=Read-PackageApi $GitHub "$runPath/attempts/$attempt/jobs?per_page=100"
            $jobs=@(Get-PackageField $page 'jobs')
            if ((Get-PackageField $page 'total_count') -ne $jobs.Count -or $jobs.Count -gt 100) { throw 'Package-validation jobs are incomplete.' }
            $required=@($jobs | Where-Object { (Get-PackageField $_ 'name') -ceq 'Validate preview package' })
            if ($required.Count -ne 1) { throw 'Exactly one Validate preview package job is required.' }
            $job=$required[0]
            if ((Get-PackageId (Get-PackageField $job 'run_id')) -ne $RunId -or (Get-PackageId (Get-PackageField $job 'run_attempt')) -ne $attempt -or
                (Get-PackageField $job 'head_sha') -cne $SourceCommit -or (Get-PackageField $job 'status') -cne 'completed' -or (Get-PackageField $job 'conclusion') -cne 'success') { throw 'The current attempt package-validation job did not pass.' }
            $run=Read-PackageApi $GitHub $runPath
            Assert-PackageRun $run $workflowId $SourceCommit $title $RunId $attempt -RequireSuccess
            $latest=Get-PackageRunList $GitHub $workflowId $SourceCommit $title
            Assert-PackageRun $latest $workflowId $SourceCommit $title $RunId $attempt -RequireSuccess
            Assert-PackageMain $GitHub $SourceCommit
            return ConvertTo-PackageRunResult $run $true
        }
        Write-Verbose "Waiting for package validation $RunId, attempt $($run.run_attempt): $($run.status)."
        if ($timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) { throw 'Timed out waiting for exact package validation; the draft remains private.' }
        if ($PollSeconds -gt 0) { Start-Sleep -Seconds $PollSeconds }
    } while ($true)
}
function Assert-PackageValidation($Receipt,[string]$SourceCommit,[string]$Version,[string]$InstallerSHA256,[string]$SourceInputsSHA256,[string]$PayloadManifestSHA256,[string]$PayloadManifestFileSHA256,[string]$ValidationScope,[long]$RunId,[long]$RunAttempt) {
    foreach ($pair in @(@('schema',1),@('application','tablefront'),@('sourceCommit',$SourceCommit),@('version',$Version),@('channel','preview'),@('installerSHA256',$InstallerSHA256),@('sourceInputsSHA256',$SourceInputsSHA256),@('payloadManifestSHA256',$PayloadManifestSHA256),@('payloadManifestFileSHA256',$PayloadManifestFileSHA256),@('scope',$ValidationScope),@('validationMode','automated-preview'),@('ciRunId',$RunId),@('ciRunAttempt',$RunAttempt),@('runId',$RunId),@('runAttempt',$RunAttempt))) {
        if ((Get-PackageField $Receipt $pair[0]) -cne $pair[1]) { throw "Validation receipt differs from $($pair[0])." }
    }
    foreach ($field in @('passed','playableVerified')) {
        if ((Get-PackageField $Receipt $field) -isnot [bool] -or $Receipt.$field -ne $true) { throw 'Package validation did not attest successful playable checks.' }
    }
    $checks=@(Get-PackageField $Receipt 'checks')
    if ($checks.Count -eq 0 -or @($checks | Where-Object { $_ -isnot [string] -or [string]::IsNullOrWhiteSpace($_) }).Count) { throw 'Package validation needs real evidence references.' }
    $stamp=Get-PackageField $Receipt 'validatedUtc'
    if ($stamp -is [DateTime]) { $stamp=$stamp.ToString('o') }
    $date=[DateTimeOffset]::MinValue
    if ([string]$stamp -cnotmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,7})?(Z|\+00:00)$' -or
        -not [DateTimeOffset]::TryParse([string]$stamp,[ref]$date) -or $date.Offset -ne [TimeSpan]::Zero -or $date -gt [DateTimeOffset]::UtcNow.AddMinutes(5)) { throw 'Validation receipt requires a valid nonfuture UTC timestamp.' }
}
function Get-PreviewValidationReceipt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceCommit,[Parameter(Mandatory)][string]$Version,[Parameter(Mandatory)][string]$ReleaseTag,
        [Parameter(Mandatory)][string]$InstallerSHA256,[Parameter(Mandatory)][string]$SourceInputsSHA256,[Parameter(Mandatory)][string]$PayloadManifestSHA256,[Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{64}$')][string]$PayloadManifestFileSHA256,
        [Parameter(Mandatory)][ValidateSet('gameplay','packaging')][string]$ValidationScope,[Parameter(Mandatory)][long]$RunId,
        [Parameter(Mandatory)][long]$RunAttempt,[Parameter(Mandatory)][string]$Destination,[scriptblock]$GitHub
    )
    $arguments=@{SourceCommit=$SourceCommit;Version=$Version;ReleaseTag=$ReleaseTag;InstallerSHA256=$InstallerSHA256;SourceInputsSHA256=$SourceInputsSHA256;PayloadManifestSHA256=$PayloadManifestSHA256;PayloadManifestFileSHA256=$PayloadManifestFileSHA256;ValidationScope=$ValidationScope;RunId=$RunId;TimeoutSeconds=0;PollSeconds=0;GitHub=$GitHub}
    $run=Wait-PreviewPackageValidation @arguments
    if ($run.RunAttempt -ne (Get-PackageId $RunAttempt)) { throw 'The requested artifact belongs to a superseded validation attempt.' }
    $destinationFull=[IO.Path]::GetFullPath($Destination)
    if (Test-Path -LiteralPath $destinationFull) { throw 'Validation download requires a fresh destination; existing files are never reused.' }
    $null=[IO.Directory]::CreateDirectory($destinationFull)
    [IO.File]::WriteAllText((Join-Path $destinationFull '.preview-validation-owned'),"$RunId/$RunAttempt")
    $null=Invoke-PackageGh $GitHub @('run','download',[string]$RunId,'--repo',$script:PackageRepository,'--name',"preview-package-validation-$RunId-$RunAttempt",'--dir',$destinationFull)
    $path=Join-Path $destinationFull 'validation.json'
    $receipt=Read-PackageJson $path
    Assert-PackageValidation $receipt $SourceCommit $Version $InstallerSHA256 $SourceInputsSHA256 $PayloadManifestSHA256 $PayloadManifestFileSHA256 $ValidationScope $RunId $RunAttempt
    $run=Wait-PreviewPackageValidation @arguments
    if ($run.RunAttempt -ne $RunAttempt) { throw 'Validation was rerun while downloading the receipt.' }
    return [pscustomobject]@{Path=$path;Receipt=$receipt;RunId=$RunId;RunAttempt=$RunAttempt;RunUrl=$run.RunUrl}
}
function Complete-PreviewDraft {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceRoot,[Parameter(Mandatory)][string]$SourceCommit,
        [Parameter(Mandatory)][string]$Version,[Parameter(Mandatory)][string]$ReleaseTag,
        [Parameter(Mandatory)][string]$InstallerPath,[Parameter(Mandatory)][string]$BuildReceiptPath,
        [Parameter(Mandatory)][string]$PayloadManifestPath,[Parameter(Mandatory)][string]$NotesFile,
        [Parameter(Mandatory)][string]$ValidationReceiptPath,[Parameter(Mandatory)][long]$RunId,[Parameter(Mandatory)][long]$RunAttempt,
        [Parameter(Mandatory)][ValidateSet('gameplay','packaging')][string]$ValidationScope,[scriptblock]$GitHub
    )
    $package=Get-PackageLocal $SourceRoot $SourceCommit $Version $ReleaseTag $InstallerPath $BuildReceiptPath $PayloadManifestPath $NotesFile
    $receipt=Read-PackageJson $ValidationReceiptPath
    Assert-PackageValidation $receipt $SourceCommit $Version $package.InstallerSHA256 $package.SourceInputsSHA256 $package.PayloadManifestSHA256 $package.PayloadManifestFileSHA256 $ValidationScope $RunId $RunAttempt
    $run=Wait-PreviewPackageValidation -SourceCommit $SourceCommit -Version $Version -ReleaseTag $ReleaseTag -InstallerSHA256 $package.InstallerSHA256 -SourceInputsSHA256 $package.SourceInputsSHA256 -PayloadManifestSHA256 $package.PayloadManifestSHA256 -PayloadManifestFileSHA256 $package.PayloadManifestFileSHA256 -ValidationScope $ValidationScope -RunId $RunId -TimeoutSeconds 0 -PollSeconds 0 -GitHub $GitHub
    if ($run.RunAttempt -ne (Get-PackageId $RunAttempt)) { throw 'The publication receipt belongs to a superseded run attempt.' }
    $assets=@(Get-PackageAssets $package)
    $release=Get-PackageRelease $GitHub $ReleaseTag
    Assert-PackageRelease $release $package $assets $false
    $draft=[bool]$release.draft
    Assert-PackageTag $GitHub $ReleaseTag $SourceCommit $draft
    Assert-PackageMain $GitHub $SourceCommit
    if ($draft) {
        $null=Invoke-PackageGh $GitHub @('release','edit',$ReleaseTag,'--repo',$script:PackageRepository,'--draft=false','--prerelease','--latest=false')
        $release=Get-PackageRelease $GitHub $ReleaseTag
        Assert-PackageRelease $release $package $assets $false
        if ($release.draft -ne $false) { throw 'Preview publication was not confirmed.' }
    }
    Assert-PackageTag $GitHub $ReleaseTag $SourceCommit $false
    return [pscustomobject]@{ExistingPublic=(-not $draft);ReleaseTag=$ReleaseTag;SourceCommit=$SourceCommit;RunId=$RunId;RunAttempt=$RunAttempt;RunUrl=$run.RunUrl}
}

Export-ModuleMember -Function New-PreviewDraft, Start-PreviewPackageValidation, Wait-PreviewPackageValidation, Get-PreviewValidationReceipt, Complete-PreviewDraft
