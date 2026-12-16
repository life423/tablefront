param([string]$ResultPath = (Join-Path $PSScriptRoot '..\..\TestResults\preview-candidate-tests.json'))
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'PreviewCandidate.psm1') -Force
$results = [Collections.Generic.List[object]]::new()
function Check([string]$Name, [scriptblock]$Body) {
    try { & $Body; $results.Add([pscustomobject]@{name=$Name;passed=$true}) }
    catch { $results.Add([pscustomobject]@{name=$Name;passed=$false;error=$_.Exception.Message}) }
}
function Require([bool]$Condition) { if (-not $Condition) { throw 'Assertion failed.' } }
function Reject([scriptblock]$Body) {
    $rejected = $false
    try { & $Body | Out-Null } catch { $rejected = $true }
    Require $rejected
}
function Copy-Record($Record) { return $Record | ConvertTo-Json -Depth 20 | ConvertFrom-Json }
function New-ApiFixture {
    $commit = 'a' * 40
    $run = [pscustomobject]@{
        id=321L;run_attempt=2;workflow_id=123L;path='.github/workflows/validate-windows-release.yml'
        repository=[pscustomobject]@{id=42L;full_name='life423/tablefront'}
        head_repository=[pscustomobject]@{id=42L;full_name='life423/tablefront'}
        event='push';head_branch='main';head_sha=$commit;status='completed';conclusion='success'
        html_url='https://github.com/life423/tablefront/actions/runs/321'
    }
    return [pscustomobject]@{
        Repository=[pscustomobject]@{id=42L;full_name='life423/tablefront'}
        Reference=[pscustomobject]@{ref='refs/heads/main';object=[pscustomobject]@{type='commit';sha=$commit}}
        Workflow=[pscustomobject]@{id=123L;path='.github/workflows/validate-windows-release.yml';state='active'}
        List=[pscustomobject]@{total_count=1;workflow_runs=@($run)}
        Run=$run
        Jobs=[pscustomobject]@{total_count=1;jobs=@([pscustomobject]@{
            id=567L;run_id=321L;run_attempt=2;head_sha=$commit
            name='Validate Windows release';status='completed';conclusion='success'
        })}
        MainReads=0;RunReads=0;ListReads=0;FinalCommit=$commit;RunAgain=$null;ListAgain=$null;FailPath=$null
        Calls=[Collections.Generic.List[string]]::new()
    }
}
function New-FixtureApi($Fixture) {
    return {
        param([string]$Path)
        $Fixture.Calls.Add($Path)
        if ($Path -ceq $Fixture.FailPath) { throw 'Fixture transport failure.' }
        switch -CaseSensitive ($Path) {
            'repos/life423/tablefront' { return $Fixture.Repository }
            'repos/life423/tablefront/git/ref/heads/main' {
                $Fixture.MainReads++
                if ($Fixture.MainReads -gt 1) {
                    # The delegate executes inside an imported module. Keep
                    # cloning self-contained instead of relying on test scope.
                    $reference = $Fixture.Reference | ConvertTo-Json -Depth 20 | ConvertFrom-Json
                    $reference.object.sha = $Fixture.FinalCommit
                    return $reference
                }
                return $Fixture.Reference
            }
            'repos/life423/tablefront/actions/workflows/validate-windows-release.yml' { return $Fixture.Workflow }
            'repos/life423/tablefront/actions/runs/321' {
                $Fixture.RunReads++
                if ($Fixture.RunReads -gt 1 -and $null -ne $Fixture.RunAgain) { return $Fixture.RunAgain }
                return $Fixture.Run
            }
            'repos/life423/tablefront/actions/runs/321/attempts/2/jobs?per_page=100' { return $Fixture.Jobs }
            default {
                if ($Path -cmatch '^repos/life423/tablefront/actions/workflows/123/runs\?branch=main&event=push&head_sha=[a-f0-9]{40}&per_page=100$') {
                    $Fixture.ListReads++
                    if ($Fixture.ListReads -gt 1 -and $null -ne $Fixture.ListAgain) { return $Fixture.ListAgain }
                    return $Fixture.List
                }
                throw "Unexpected fixture API path: $Path"
            }
        }
    }.GetNewClosure()
}
function Require-NotReady($Fixture) {
    $candidate = Get-PreviewCandidate -Api (New-FixtureApi $Fixture)
    Require (-not $candidate.Ready)
    Require (-not [string]::IsNullOrWhiteSpace($candidate.Reason))
}

Check 'canonical current main latest successful push and exact attempt job are ready' {
    $fixture = New-ApiFixture
    $candidate = Get-PreviewCandidate -Api (New-FixtureApi $fixture)
    Require $candidate.Ready
    Require ($candidate.SourceCommit -ceq ('a' * 40))
    Require ($candidate.RunId -eq 321 -and $candidate.RunAttempt -eq 2)
    Require ($candidate.RunUrl -ceq 'https://github.com/life423/tablefront/actions/runs/321')
    Require ($fixture.MainReads -eq 2 -and $fixture.RunReads -eq 2 -and $fixture.ListReads -eq 2)
    Require (@($fixture.Calls | Where-Object { $_ -match 'conclusion=|status=' }).Count -eq 0)
}
Check 'other repository and branch reject before transport' {
    $fixture = New-ApiFixture
    $api = New-FixtureApi $fixture
    Require (-not (Get-PreviewCandidate -Repository 'other/tablefront' -Api $api).Ready)
    Require (-not (Get-PreviewCandidate -Branch 'feature' -Api $api).Ready)
    Require ($fixture.Calls.Count -eq 0)
}
Check 'repository redirect rejects' { $fixture=New-ApiFixture; $fixture.Repository.full_name='other/tablefront'; Require-NotReady $fixture }
Check 'invalid repository ID rejects' { $fixture=New-ApiFixture; $fixture.Repository.id=0; Require-NotReady $fixture }
foreach ($case in @('ref','type','sha')) {
    $currentCase = $case
    Check "noncanonical main $case rejects" {
        $fixture=New-ApiFixture
        if ($currentCase -ceq 'ref') { $fixture.Reference.ref='refs/heads/feature' }
        elseif ($currentCase -ceq 'type') { $fixture.Reference.object.type='tag' }
        else { $fixture.Reference.object.sha='invalid' }
        Require-NotReady $fixture
    }
}
foreach ($case in @('path','state','id')) {
    $currentCase = $case
    Check "invalid workflow $case rejects" {
        $fixture=New-ApiFixture
        $fixture.Workflow.$currentCase = if ($currentCase -ceq 'id') {0} else {'different'}
        Require-NotReady $fixture
    }
}
Check 'no current main push run stays pending' { $fixture=New-ApiFixture; $fixture.List.workflow_runs=@(); $fixture.List.total_count=0; Require-NotReady $fixture }
Check 'truncated run listing rejects' { $fixture=New-ApiFixture; $fixture.List.total_count=101; Require-NotReady $fixture }
Check 'transport errors remain not ready' { $fixture=New-ApiFixture; $fixture.FailPath='repos/life423/tablefront/actions/workflows/validate-windows-release.yml'; Require-NotReady $fixture }
foreach ($case in @('event','head_branch','head_sha','workflow_id','path','html_url','run_attempt','status','conclusion')) {
    $currentCase = $case
    Check "untrusted or unsuccessful run $case rejects" {
        $fixture=New-ApiFixture
        $fixture.Run.$currentCase = switch ($currentCase) {
            'event' {'pull_request'}
            'head_branch' {'feature'}
            'head_sha' {'b' * 40}
            'workflow_id' {999L}
            'run_attempt' {0}
            'status' {'in_progress'}
            'conclusion' {'failure'}
            default {'different'}
        }
        Require-NotReady $fixture
    }
}
Check 'fork head repository rejects' { $fixture=New-ApiFixture; $fixture.Run.head_repository.full_name='other/tablefront'; Require-NotReady $fixture }
Check 'mismatching canonical head repository ID rejects' { $fixture=New-ApiFixture; $fixture.Run.head_repository.id=999L; Require-NotReady $fixture }
Check 'mismatching run repository rejects' { $fixture=New-ApiFixture; $fixture.Run.repository.full_name='other/tablefront'; Require-NotReady $fixture }
Check 'manual workflow dispatch cannot authorize preview' { $fixture=New-ApiFixture; $fixture.Run.event='workflow_dispatch'; Require-NotReady $fixture }
Check 'newest failed push blocks an older successful run' {
    $fixture=New-ApiFixture; $newer=Copy-Record $fixture.Run
    $newer.id=322L; $newer.html_url='https://github.com/life423/tablefront/actions/runs/322'; $newer.conclusion='failure'
    $fixture.List.workflow_runs=@($newer,$fixture.Run); $fixture.List.total_count=2
    Require-NotReady $fixture
}
Check 'newest pending push blocks an older successful run regardless of array order' {
    $fixture=New-ApiFixture; $newer=Copy-Record $fixture.Run
    $newer.id=322L; $newer.html_url='https://github.com/life423/tablefront/actions/runs/322'; $newer.status='queued'; $newer.conclusion=$null
    $fixture.List.workflow_runs=@($fixture.Run,$newer); $fixture.List.total_count=2
    Require-NotReady $fixture
}
Check 'current run newer attempt rejects successful stale list' {
    $fixture=New-ApiFixture; $fixture.Run=Copy-Record $fixture.Run; $fixture.Run.run_attempt=3
    Require-NotReady $fixture
}
Check 'current run changed ID rejects successful stale list' {
    $fixture=New-ApiFixture; $fixture.Run=Copy-Record $fixture.Run; $fixture.Run.id=322L
    $fixture.Run.html_url='https://github.com/life423/tablefront/actions/runs/322'; Require-NotReady $fixture
}
foreach ($case in @('name','run_id','run_attempt','head_sha','status','conclusion')) {
    $currentCase=$case
    Check "required job wrong $case rejects" {
        $fixture=New-ApiFixture
        $fixture.Jobs.jobs[0].$currentCase = if ($currentCase -in @('run_id','run_attempt')) {999L} else {'different'}
        Require-NotReady $fixture
    }
}
Check 'missing required job rejects' { $fixture=New-ApiFixture; $fixture.Jobs.jobs=@(); $fixture.Jobs.total_count=0; Require-NotReady $fixture }
Check 'duplicate required job rejects' { $fixture=New-ApiFixture; $fixture.Jobs.jobs+=Copy-Record $fixture.Jobs.jobs[0]; $fixture.Jobs.total_count=2; Require-NotReady $fixture }
Check 'truncated jobs reject' { $fixture=New-ApiFixture; $fixture.Jobs.total_count=101; Require-NotReady $fixture }
Check 'old successful attempt jobs cannot survive a rerun started during metadata reads' {
    $fixture=New-ApiFixture; $fixture.RunAgain=Copy-Record $fixture.Run
    $fixture.RunAgain.run_attempt=3; $fixture.RunAgain.status='queued'; $fixture.RunAgain.conclusion=$null
    Require-NotReady $fixture
}
Check 'same attempt status change after jobs rejects' {
    $fixture=New-ApiFixture; $fixture.RunAgain=Copy-Record $fixture.Run
    $fixture.RunAgain.conclusion='failure'; Require-NotReady $fixture
}
Check 'newer failed run appearing after job reads rejects' {
    $fixture=New-ApiFixture; $newer=Copy-Record $fixture.Run
    $newer.id=322L; $newer.html_url='https://github.com/life423/tablefront/actions/runs/322'; $newer.conclusion='failure'
    $fixture.ListAgain=[pscustomobject]@{total_count=2;workflow_runs=@($fixture.Run,$newer)}
    Require-NotReady $fixture
}
Check 'main advancement during readiness reads rejects' { $fixture=New-ApiFixture; $fixture.FinalCommit='b' * 40; Require-NotReady $fixture }
Check 'missing provenance field rejects' { $fixture=New-ApiFixture; $fixture.Run.PSObject.Properties.Remove('head_repository'); Require-NotReady $fixture }

# Committed tiny Git fixtures exercise the real tree fingerprint, without a
# checkout/reset, game executable, network request, test key, or signing access.
$temporary = [IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) ('TablefrontPreviewCandidate-' + [Guid]::NewGuid().ToString('N'))))
$null = [IO.Directory]::CreateDirectory($temporary)
$ownership = Join-Path $temporary '.candidate-fixture-owned'
[IO.File]::WriteAllText($ownership, 'Tablefront preview candidate fixture')
function Get-FixturePath([string]$RelativePath) {
    $path=[IO.Path]::GetFullPath((Join-Path $temporary $RelativePath))
    if (-not $path.StartsWith($temporary + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw 'Fixture path escaped its owned directory.' }
    return $path
}
function Write-Fixture([string]$RelativePath, [string]$Text) {
    $path=Get-FixturePath $RelativePath
    $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path,$Text,[Text.UTF8Encoding]::new($false))
}
function Invoke-FixtureGit([string[]]$Arguments) {
    $output=@(& git -C $temporary @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "Fixture Git failed: $($output -join ' ')" }
    return ($output -join "`n").TrimEnd()
}
function Commit-Fixture {
    $null=Invoke-FixtureGit @('add','--all')
    $null=Invoke-FixtureGit @('commit','--quiet','-m','Preview candidate fixture')
    return Invoke-FixtureGit @('rev-parse','HEAD')
}
try {
    $null=Invoke-FixtureGit @('init','--quiet')
    $null=Invoke-FixtureGit @('config','user.name','Tablefront fixture')
    $null=Invoke-FixtureGit @('config','user.email','fixture@example.invalid')
    $null=Invoke-FixtureGit @('config','commit.gpgsign','false')
    $null=Invoke-FixtureGit @('config','core.autocrlf','false')
    foreach ($path in @(
        'Assets/Scripts/Game.cs','Assets/Resources/policy.bytes','Assets/Editor.meta','Assets/Editor/Inspect.cs',
        'Packages/manifest.json','ProjectSettings/ProjectVersion.txt','Tools/TablefrontBootstrap.cs','Tools/TablefrontLauncher.cs',
        'Tools/Updates/UpdateClient.cs','Tools/Updates/UpdateEnvironment.cs','Tools/Updates/TablefrontUpdater.cs',
        'Tools/Updates/PublicKey.xml','Installer/Tablefront.iss'
    )) { Write-Fixture $path ('initial ' + $path) }
    $base=Commit-Fixture
    $baseline=Get-PreviewPayloadFingerprint -RepoRoot $temporary -Commit $base
    Check 'fingerprint is deterministic 64-character lowercase SHA256' {
        Require ($baseline -cmatch '^[a-f0-9]{64}$')
        Require ($baseline -ceq (Get-PreviewPayloadFingerprint -RepoRoot $temporary))
    }
    Check 'same committed payload has no change' { Require ((Get-PreviewChangeKind -RepoRoot $temporary -BaseCommit $base) -ceq 'None') }
    foreach ($path in @(
        'Docs/Guide.md','README.md','Updates/preview.json','TestResults/evidence.json','.github/workflows/validate-windows-release.yml',
        'Tools/Automation/PublishPreview.ps1','Tools/PublishWindowsUpdate.ps1','Tools/BuildLauncher.ps1',
        'Tools/Updates/TestUpdateClient.ps1','Installer/BuildInstaller.ps1','SimulationTests/Test.cs',
        'Training/train.py','AgentScripts/Verify.cs','Assets/Editor/Inspect.cs','Assets/Editor/Nested/Build.cs','Assets/Editor.meta'
    )) {
        $currentPath=$path
        Check "nonshipping $path alone does not change payload" {
            $before=Invoke-FixtureGit @('rev-parse','HEAD')
            $hashBefore=Get-PreviewPayloadFingerprint -RepoRoot $temporary
            Write-Fixture $currentPath ('changed ' + $currentPath)
            $after=Commit-Fixture
            Require ($hashBefore -ceq (Get-PreviewPayloadFingerprint -RepoRoot $temporary))
            Require ((Get-PreviewChangeKind -RepoRoot $temporary -BaseCommit $before -Commit $after) -ceq 'None')
        }
    }
    foreach ($path in @('Assets/Scripts/Game.cs','Assets/Resources/policy.bytes','Packages/manifest.json','ProjectSettings/ProjectVersion.txt','Assets/EditorTools/Runtime.cs')) {
        $currentPath=$path
        Check "shipping game input $path is gameplay" {
            $before=Invoke-FixtureGit @('rev-parse','HEAD'); $hashBefore=Get-PreviewPayloadFingerprint -RepoRoot $temporary
            Write-Fixture $currentPath ('gameplay changed ' + $currentPath); $after=Commit-Fixture
            Require ($hashBefore -cne (Get-PreviewPayloadFingerprint -RepoRoot $temporary))
            Require ((Get-PreviewChangeKind -RepoRoot $temporary -BaseCommit $before -Commit $after) -ceq 'Gameplay')
        }
    }
    foreach ($path in @('Tools/TablefrontBootstrap.cs','Tools/TablefrontLauncher.cs','Tools/Updates/UpdateClient.cs','Tools/Updates/UpdateEnvironment.cs','Tools/Updates/TablefrontUpdater.cs','Tools/Updates/PublicKey.xml','Installer/Tablefront.iss')) {
        $currentPath=$path
        Check "shipping package input $path is packaging" {
            $before=Invoke-FixtureGit @('rev-parse','HEAD'); $hashBefore=Get-PreviewPayloadFingerprint -RepoRoot $temporary
            Write-Fixture $currentPath ('package changed ' + $currentPath); $after=Commit-Fixture
            Require ($hashBefore -cne (Get-PreviewPayloadFingerprint -RepoRoot $temporary))
            Require ((Get-PreviewChangeKind -RepoRoot $temporary -BaseCommit $before -Commit $after) -ceq 'Packaging')
        }
    }
    Check 'gameplay takes precedence when game and package inputs both change' {
        $before=Invoke-FixtureGit @('rev-parse','HEAD')
        Write-Fixture 'Assets/Scripts/Game.cs' 'both game'; Write-Fixture 'Tools/TablefrontLauncher.cs' 'both launcher'
        $after=Commit-Fixture
        Require ((Get-PreviewChangeKind -RepoRoot $temporary -BaseCommit $before -Commit $after) -ceq 'Gameplay')
    }
    Check 'shipping rename with identical bytes changes fingerprint' {
        $before=Invoke-FixtureGit @('rev-parse','HEAD'); $hashBefore=Get-PreviewPayloadFingerprint -RepoRoot $temporary
        $oldPath=Get-FixturePath 'Assets/Resources/policy.bytes'
        Write-Fixture 'Assets/Resources/renamed-policy.bytes' ([IO.File]::ReadAllText($oldPath))
        Remove-Item -LiteralPath $oldPath -Force; $after=Commit-Fixture
        Require ($hashBefore -cne (Get-PreviewPayloadFingerprint -RepoRoot $temporary))
        Require ((Get-PreviewChangeKind -RepoRoot $temporary -BaseCommit $before -Commit $after) -ceq 'Gameplay')
    }
    Check 'shipping deletion changes fingerprint' {
        $before=Invoke-FixtureGit @('rev-parse','HEAD'); $hashBefore=Get-PreviewPayloadFingerprint -RepoRoot $temporary
        Remove-Item -LiteralPath (Get-FixturePath 'Assets/Resources/renamed-policy.bytes') -Force
        $after=Commit-Fixture
        Require ($hashBefore -cne (Get-PreviewPayloadFingerprint -RepoRoot $temporary))
        Require ((Get-PreviewChangeKind -RepoRoot $temporary -BaseCommit $before -Commit $after) -ceq 'Gameplay')
    }
    Check 'shipping Git mode changes are included' {
        $before=Invoke-FixtureGit @('rev-parse','HEAD'); $hashBefore=Get-PreviewPayloadFingerprint -RepoRoot $temporary
        $null=Invoke-FixtureGit @('update-index','--chmod=+x','--','Assets/Scripts/Game.cs')
        $null=Invoke-FixtureGit @('commit','--quiet','-m','Fixture executable mode')
        Require ($hashBefore -cne (Get-PreviewPayloadFingerprint -RepoRoot $temporary))
        Require ((Get-PreviewChangeKind -RepoRoot $temporary -BaseCommit $before) -ceq 'Gameplay')
    }
    Check 'dirty and untracked files cannot alter committed fingerprint' {
        $hashBefore=Get-PreviewPayloadFingerprint -RepoRoot $temporary
        Write-Fixture 'Assets/Scripts/Game.cs' 'uncommitted game change'; Write-Fixture 'Assets/Scripts/Untracked.cs' 'untracked'
        Require ($hashBefore -ceq (Get-PreviewPayloadFingerprint -RepoRoot $temporary))
    }
    Check 'unknown commit rejects fingerprint' { Reject { Get-PreviewPayloadFingerprint -RepoRoot $temporary -Commit 'missing-fixture-ref' } }
    Check 'nested directory is not accepted as repo root' { Reject { Get-PreviewPayloadFingerprint -RepoRoot (Get-FixturePath 'Assets') } }
} finally {
    $resolved=[IO.Path]::GetFullPath($temporary)
    $tempBase=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $resolved.StartsWith($tempBase,[StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetFileName($resolved) -notlike 'TablefrontPreviewCandidate-*' -or
        -not (Test-Path -LiteralPath (Join-Path $resolved '.candidate-fixture-owned') -PathType Leaf)) {
        throw 'Refusing cleanup outside the verified candidate fixture directory.'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
$failed=@($results | Where-Object { -not $_.passed }).Count
$report=[ordered]@{suite='Tablefront automatic preview candidate tests';completedUtc=[DateTime]::UtcNow.ToString('o');passed=$results.Count-$failed;failed=$failed;tests=@($results)}
$resultFull=[IO.Path]::GetFullPath($ResultPath)
$null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($resultFull))
[IO.File]::WriteAllText($resultFull,($report | ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
if ($failed) {
    $results | Where-Object { -not $_.passed } | Format-Table name,error -Wrap | Out-String | Write-Output
    throw "$failed preview candidate tests failed. See $resultFull"
}
Write-Output "Passed $($results.Count) preview candidate tests. Report: $resultFull"
