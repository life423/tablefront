Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# This module only reads GitHub metadata and committed Git trees. It never builds,
# signs, publishes, checks out source, or reads the update signing key.
$script:PreviewWorkflowPath = '.github/workflows/validate-windows-release.yml'
$script:PreviewRuntimeInputs = @(
    'Tools/TablefrontBootstrap.cs',
    'Tools/TablefrontLauncher.cs',
    'Tools/Updates/UpdateClient.cs',
    'Tools/Updates/UpdateEnvironment.cs',
    'Tools/Updates/TablefrontUpdater.cs',
    'Tools/Updates/PublicKey.xml',
    'Installer/Tablefront.iss'
)

function Get-PreviewField($Record, [string]$Name) {
    if ($null -eq $Record -or $null -eq $Record.PSObject.Properties[$Name]) {
        throw "GitHub metadata is missing $Name."
    }
    return $Record.$Name
}

function Get-PreviewPositiveInteger($Value, [string]$Name) {
    $number = 0L
    if ([string]$Value -cnotmatch '^[1-9][0-9]*$' -or -not [long]::TryParse([string]$Value, [ref]$number)) {
        throw "GitHub metadata has an invalid $Name."
    }
    return $number
}

function Invoke-PreviewApi([scriptblock]$Api, [string]$Path) {
    if ($null -ne $Api) { return & $Api $Path }
    $response = @(& gh api --method GET $Path 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "GitHub metadata request failed: $($response -join ' ')" }
    return ($response -join "`n") | ConvertFrom-Json
}

function Get-PreviewMainCommit([scriptblock]$Api, [string]$Prefix) {
    $reference = Invoke-PreviewApi $Api "$Prefix/git/ref/heads/main"
    $target = Get-PreviewField $reference 'object'
    $sha = [string](Get-PreviewField $target 'sha')
    if ((Get-PreviewField $reference 'ref') -cne 'refs/heads/main' -or
        (Get-PreviewField $target 'type') -cne 'commit' -or $sha -cnotmatch '^[a-f0-9]{40}$') {
        throw 'GitHub main reference is not a canonical commit.'
    }
    return $sha
}

function Assert-PreviewRun($Run, [long]$RepositoryId, [long]$WorkflowId, [string]$Commit, [long]$RunId = 0, [long]$Attempt = 0) {
    $id = Get-PreviewPositiveInteger (Get-PreviewField $Run 'id') 'run ID'
    $currentAttempt = Get-PreviewPositiveInteger (Get-PreviewField $Run 'run_attempt') 'run attempt'
    $repository = Get-PreviewField $Run 'repository'
    $headRepository = Get-PreviewField $Run 'head_repository'
    if ((Get-PreviewField $repository 'full_name') -cne 'life423/tablefront' -or
        (Get-PreviewPositiveInteger (Get-PreviewField $repository 'id') 'repository ID') -ne $RepositoryId -or
        (Get-PreviewField $headRepository 'full_name') -cne 'life423/tablefront' -or
        (Get-PreviewPositiveInteger (Get-PreviewField $headRepository 'id') 'head repository ID') -ne $RepositoryId -or
        (Get-PreviewPositiveInteger (Get-PreviewField $Run 'workflow_id') 'workflow ID') -ne $WorkflowId -or
        (Get-PreviewField $Run 'path') -cne $script:PreviewWorkflowPath -or
        (Get-PreviewField $Run 'event') -cne 'push' -or
        (Get-PreviewField $Run 'head_branch') -cne 'main' -or
        (Get-PreviewField $Run 'head_sha') -cne $Commit -or
        (Get-PreviewField $Run 'html_url') -cne "https://github.com/life423/tablefront/actions/runs/$id") {
        throw 'Validation run does not belong to the current canonical main push and workflow.'
    }
    if (($RunId -gt 0 -and $id -ne $RunId) -or ($Attempt -gt 0 -and $currentAttempt -ne $Attempt)) {
        throw 'The validation run or its latest attempt changed during readiness checks.'
    }
    if ((Get-PreviewField $Run 'status') -cne 'completed' -or (Get-PreviewField $Run 'conclusion') -cne 'success') {
        throw 'The latest main-push validation attempt has not completed successfully.'
    }
}

function Get-PreviewLatestRun([scriptblock]$Api, [string]$Path) {
    $page = Invoke-PreviewApi $Api $Path
    $runs = @(Get-PreviewField $page 'workflow_runs')
    # The endpoint is filtered to one commit, branch and event, never success.
    # Refuse a truncated list rather than overlooking a newer failed run.
    if ((Get-PreviewField $page 'total_count') -ne $runs.Count -or $runs.Count -gt 100) {
        throw 'Validation run metadata is incomplete; readiness cannot be established.'
    }
    if ($runs.Count -eq 0) { throw 'The current main commit has no push validation run.' }
    foreach ($run in $runs) { $null = Get-PreviewPositiveInteger (Get-PreviewField $run 'id') 'run ID' }
    return $runs | Sort-Object { [long]$_.id } -Descending | Select-Object -First 1
}

function Get-PreviewCandidate {
    [CmdletBinding()]
    param(
        [string]$Repository = 'life423/tablefront',
        [string]$Branch = 'main',
        [scriptblock]$Api
    )
    $result = [ordered]@{ Ready = $false; Reason = ''; SourceCommit = $null; RunId = $null; RunAttempt = $null; RunUrl = $null }
    try {
        if ($Repository -cne 'life423/tablefront' -or $Branch -cne 'main') {
            throw 'Automatic preview candidates are restricted to life423/tablefront main.'
        }
        $prefix = "repos/$Repository"
        $repositoryMetadata = Invoke-PreviewApi $Api $prefix
        if ((Get-PreviewField $repositoryMetadata 'full_name') -cne $Repository) {
            throw 'GitHub returned a different canonical repository.'
        }
        $repositoryId = Get-PreviewPositiveInteger (Get-PreviewField $repositoryMetadata 'id') 'repository ID'
        $commit = Get-PreviewMainCommit $Api $prefix
        $result.SourceCommit = $commit
        $workflow = Invoke-PreviewApi $Api "$prefix/actions/workflows/validate-windows-release.yml"
        if ((Get-PreviewField $workflow 'path') -cne $script:PreviewWorkflowPath -or
            (Get-PreviewField $workflow 'state') -cne 'active') {
            throw 'The canonical Windows validation workflow is unavailable or inactive.'
        }
        $workflowId = Get-PreviewPositiveInteger (Get-PreviewField $workflow 'id') 'workflow ID'
        $runsPath = "$prefix/actions/workflows/$workflowId/runs?branch=main&event=push&head_sha=$commit&per_page=100"
        $latest = Get-PreviewLatestRun $Api $runsPath
        Assert-PreviewRun $latest $repositoryId $workflowId $commit
        $runId = [long]$latest.id
        $attempt = [long]$latest.run_attempt
        $result.RunId = $runId
        $result.RunAttempt = $attempt
        $result.RunUrl = [string]$latest.html_url
        $runPath = "$prefix/actions/runs/$runId"
        $run = Invoke-PreviewApi $Api $runPath
        Assert-PreviewRun $run $repositoryId $workflowId $commit $runId $attempt
        $jobsPage = Invoke-PreviewApi $Api "$runPath/attempts/$attempt/jobs?per_page=100"
        $jobs = @(Get-PreviewField $jobsPage 'jobs')
        if ((Get-PreviewField $jobsPage 'total_count') -ne $jobs.Count -or $jobs.Count -gt 100) {
            throw 'Validation job metadata is incomplete.'
        }
        $requiredJobs = @($jobs | Where-Object { (Get-PreviewField $_ 'name') -ceq 'Validate Windows release' })
        if ($requiredJobs.Count -ne 1) { throw 'The latest attempt must contain exactly one Validate Windows release job.' }
        $job = $requiredJobs[0]
        $null = Get-PreviewPositiveInteger (Get-PreviewField $job 'id') 'job ID'
        if ((Get-PreviewField $job 'head_sha') -cne $commit -or
            (Get-PreviewPositiveInteger (Get-PreviewField $job 'run_id') 'job run ID') -ne $runId -or
            (Get-PreviewPositiveInteger (Get-PreviewField $job 'run_attempt') 'job attempt') -ne $attempt -or
            (Get-PreviewField $job 'status') -cne 'completed' -or
            (Get-PreviewField $job 'conclusion') -cne 'success') {
            throw 'The required job did not succeed for the current run attempt and commit.'
        }
        # An old successful attempt remains queryable after a rerun starts.
        # Recheck both the current attempt and latest push run before the final ref.
        $run = Invoke-PreviewApi $Api $runPath
        Assert-PreviewRun $run $repositoryId $workflowId $commit $runId $attempt
        $latest = Get-PreviewLatestRun $Api $runsPath
        Assert-PreviewRun $latest $repositoryId $workflowId $commit $runId $attempt
        if ((Get-PreviewMainCommit $Api $prefix) -cne $commit) {
            throw 'Main advanced during readiness checks; wait for its own validation.'
        }
        $result.Ready = $true
        $result.Reason = 'The latest canonical main-push Windows validation and its required job passed.'
    } catch {
        $result.Reason = $_.Exception.Message
    }
    return [pscustomobject]$result
}

function Invoke-PreviewGit([string]$RepoRoot, [string[]]$Arguments) {
    $response = @(& git -C $RepoRoot @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "Git tree read failed: $($response -join ' ')" }
    return $response
}

function Get-PreviewInputTree([string]$RepoRoot, [string]$Commit, [ValidateSet('Gameplay','Packaging','All')][string]$Kind) {
    $root = [IO.Path]::GetFullPath($RepoRoot).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $actualRoot = [IO.Path]::GetFullPath([string](Invoke-PreviewGit $root @('rev-parse','--show-toplevel'))).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    if (-not $actualRoot.Equals($root, [StringComparison]::OrdinalIgnoreCase)) { throw 'RepoRoot must be the Git checkout root.' }
    $resolved = [string](Invoke-PreviewGit $root @('rev-parse','--verify','--end-of-options',($Commit+'^{commit}')))
    if ($resolved -cnotmatch '^[a-f0-9]{40}$') { throw 'Preview fingerprint requires a committed source reference.' }
    $paths = @()
    if ($Kind -in @('Gameplay','All')) { $paths += @('Assets','Packages','ProjectSettings') }
    if ($Kind -in @('Packaging','All')) { $paths += $script:PreviewRuntimeInputs }
    $entries = @(Invoke-PreviewGit $root (@('-c','core.quotepath=true','ls-tree','-r','--full-tree',$resolved,'--') + $paths))
    $entries = @($entries | Where-Object {
        # Git C-quotes paths containing unusual characters; the ASCII root
        # remains recognizable while the complete tree entry stays unmodified.
        $path = ($_ -split "`t", 2)[1]
        $path -cnotmatch '^"?Assets/Editor(/|"?$)' -and $path -cnotmatch '^"?Assets/Editor\.meta"?$'
    })
    [Array]::Sort($entries, [StringComparer]::Ordinal)
    return $entries
}

function Get-PreviewTreeDigest([string[]]$Entries) {
    $bytes = [Text.Encoding]::UTF8.GetBytes("tablefront-preview-shipping-inputs-v1`n" + ($Entries -join "`n") + "`n")
    $hash = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($hash.ComputeHash($bytes)).Replace('-','').ToLowerInvariant() }
    finally { $hash.Dispose() }
}

function Get-PreviewPayloadFingerprint {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$RepoRoot, [string]$Commit = 'HEAD')
    return Get-PreviewTreeDigest @(Get-PreviewInputTree $RepoRoot $Commit 'All')
}

function Get-PreviewChangeKind {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$RepoRoot,
        [Parameter(Mandatory=$true)][string]$BaseCommit,
        [string]$Commit = 'HEAD'
    )
    $beforeGame = Get-PreviewTreeDigest @(Get-PreviewInputTree $RepoRoot $BaseCommit 'Gameplay')
    $afterGame = Get-PreviewTreeDigest @(Get-PreviewInputTree $RepoRoot $Commit 'Gameplay')
    if ($beforeGame -cne $afterGame) { return 'Gameplay' }
    $beforePackage = Get-PreviewTreeDigest @(Get-PreviewInputTree $RepoRoot $BaseCommit 'Packaging')
    $afterPackage = Get-PreviewTreeDigest @(Get-PreviewInputTree $RepoRoot $Commit 'Packaging')
    if ($beforePackage -cne $afterPackage) { return 'Packaging' }
    return 'None'
}

Export-ModuleMember -Function Get-PreviewCandidate, Get-PreviewPayloadFingerprint, Get-PreviewChangeKind
