#requires -Version 7.0
param([string]$ResultPath = (Join-Path $PSScriptRoot '..\..\TestResults\preview-package-gate-tests.json'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'PreviewPackageGate.psm1') -Force
$results = [Collections.Generic.List[object]]::new()
function Check([string]$Name, [scriptblock]$Body) {
    try { & $Body; $results.Add([pscustomobject]@{name=$Name;passed=$true}) }
    catch { $results.Add([pscustomobject]@{name=$Name;passed=$false;error=$_.Exception.Message}) }
}
function Require([bool]$Condition, [string]$Message='Assertion failed.') { if (-not $Condition) { throw $Message } }
function Reject([scriptblock]$Body) {
    $rejected=$false
    try { & $Body | Out-Null } catch { $rejected=$true }
    Require $rejected 'Expected the unsafe operation to reject.'
}
function Copy-Record($Record) { return $Record | ConvertTo-Json -Depth 30 | ConvertFrom-Json }
function ConvertTo-FixtureJson($Record) { return ConvertTo-Json -InputObject $Record -Depth 30 -Compress }
function Get-FixtureHash([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Get-ArgumentValue([string[]]$Arguments,[string]$Name) {
    $index=[Array]::IndexOf($Arguments,$Name)
    if ($index -ge 0 -and $index -lt $Arguments.Count-1) { return $Arguments[$index+1] }
    return $null
}
$temporary=[IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) ('TablefrontPreviewPackageGate-'+[Guid]::NewGuid().ToString('N'))))
$null=[IO.Directory]::CreateDirectory($temporary)
[IO.File]::WriteAllText((Join-Path $temporary '.fixture-owned'),'Tablefront preview package gate data fixtures')
$script:fixtureNumber=0
function New-GateFixture {
    $script:fixtureNumber++
    $root=Join-Path $temporary ([string]$script:fixtureNumber)
    $null=[IO.Directory]::CreateDirectory($root)
    $installer=Join-Path $root 'Tablefront-Setup-v0.8.0.exe'
    [IO.File]::WriteAllBytes($installer,[byte[]]@(4,5,6,7,8))
    $hash=Get-FixtureHash $installer
    $build=[pscustomobject]@{
        schema=1;application='tablefront';version='0.8.0';channel='preview';sourceCommit=('a'*40)
        installerSHA256=$hash;installerBytes=5;sourceInputsSHA256=('c'*64);payloadManifestSHA256=('d'*64)
        publicKeySHA256=('e'*64);createdUtc=[DateTime]::UtcNow.AddMinutes(-10).ToString('o')
    }
    $receiptPath=$installer+'.release.json'
    [IO.File]::WriteAllText($receiptPath,(ConvertTo-FixtureJson $build),[Text.UTF8Encoding]::new($false))
    $manifestPath=Join-Path $root 'payload-manifest.json'
    [IO.File]::WriteAllText($manifestPath,'{"schema":1,"files":[{"path":"Tablefront.exe","length":5,"sha256":"fixture"}]}',[Text.UTF8Encoding]::new($false))
    $notes=Join-Path $root 'notes.md'
    [IO.File]::WriteAllText($notes,'Install the [Windows preview](https://github.com/life423/tablefront/releases/download/v0.8.0-preview.1/Tablefront-Setup-v0.8.0.exe).',[Text.UTF8Encoding]::new($false))
    $run=[pscustomobject]@{
        id=555L;run_attempt=2;workflow_id=222L;path='.github/workflows/validate-preview-package.yml'
        event='workflow_dispatch';head_branch='main';head_sha=('a'*40);status='completed';conclusion='success'
        display_title=('Validate preview package - v0.8.0-preview.1 - '+$hash)
        repository=[pscustomobject]@{id=42L;full_name='life423/tablefront'}
        head_repository=[pscustomobject]@{id=42L;full_name='life423/tablefront'}
        html_url='https://github.com/life423/tablefront/actions/runs/555'
        created_at=[DateTime]::UtcNow.AddMinutes(-5).ToString('o')
    }
    $validation=[pscustomobject]@{
        schema=1;application='tablefront';version='0.8.0';channel='preview';sourceCommit=('a'*40)
        installerSHA256=$hash;sourceInputsSHA256=('c'*64);payloadManifestSHA256=('d'*64)
        passed=$true;playableVerified=$true;scope='gameplay';checks=@('Hosted exact-package fixture evidence')
        validatedUtc=[DateTime]::UtcNow.ToString('o');ciRunId='555';ciRunAttempt='2';runId='555';runAttempt='2'
        payloadManifestFileSHA256=(Get-FixtureHash $manifestPath);validationMode='automated-preview'
    }
    return [pscustomobject]@{
        Root=$root;Installer=$installer;BuildReceipt=$receiptPath;Manifest=$manifestPath;Notes=$notes;Build=$build
        SourceCommit=('a'*40);Version='0.8.0';Tag='v0.8.0-preview.1';InstallerHash=$hash
        Release=$null;TagSha=$null;TagType='commit';MainSha=('a'*40);MainReads=0;AdvanceMainAfter=0
        Calls=[Collections.Generic.List[object]]::new();MutationCount=0;DispatchCount=0;DownloadCount=0
        Run=$run;RunAgain=$null;RunReads=0;Runs=@($run);RunsAgain=$null;ListReads=0;RunVisible=$true
        Jobs=[pscustomobject]@{total_count=1;jobs=@([pscustomobject]@{
            id=777L;run_id=555L;run_attempt=2;head_sha=('a'*40);name='Validate preview package';status='completed';conclusion='success'
        })}
        Repository=[pscustomobject]@{id=42L;full_name='life423/tablefront'}
        Workflow=[pscustomobject]@{id=222L;path='.github/workflows/validate-preview-package.yml';state='active'}
        Validation=$validation;DownloadFile='validation.json';DownloadBytes=$null;FailPattern=$null
        CorruptUpload=$false;UnknownCommand=$null;AfterDownloadRun=$null
        Page2Draft=$false;ExtraListedReleases=@();ReleaseDetailOverride=$null
        CreateCount=0;HiddenListReadsAfterCreate=0
    }
}
function Add-FixtureAsset($Fixture,[string]$Path,[string]$Name) {
    $item=Get-Item -LiteralPath $Path
    $asset=[pscustomobject]@{
        id=(1000L+$Fixture.Release.assets.Count);name=$Name;state='uploaded';size=$item.Length
        digest=('sha256:'+(Get-FixtureHash $Path));browser_download_url=('https://github.com/life423/tablefront/releases/download/'+$Fixture.Tag+'/'+$Name)
    }
    if ($Fixture.CorruptUpload) { $asset.digest='sha256:'+('f'*64) }
    $Fixture.Release.assets=@($Fixture.Release.assets)+$asset
}
function New-FixtureRelease($Fixture,[bool]$Draft=$true) {
    return [pscustomobject]@{
        id=88L;tag_name=$Fixture.Tag;target_commitish=$Fixture.SourceCommit;draft=$Draft;prerelease=$true
        html_url=('https://github.com/life423/tablefront/releases/tag/'+$Fixture.Tag);assets=@()
    }
}
function New-GateTransport($Fixture) {
    return {
        param([string[]]$Arguments)
        # Invoked inside the imported gate module, so helper resolution must
        # not depend on test-script functions or a previously warmed session.
        function ConvertTo-FixtureJson($Record) { return ConvertTo-Json -InputObject $Record -Depth 30 -Compress }
        function Require([bool]$Condition,[string]$Message='Assertion failed.') { if (-not $Condition) { throw $Message } }
        function Get-ArgumentValue([string[]]$Values,[string]$Name) {
            $index=[Array]::IndexOf($Values,$Name)
            if ($index -ge 0 -and $index -lt $Values.Count-1) { return $Values[$index+1] }
            return $null
        }
        function New-FixtureRelease($Current,[bool]$Draft=$true) {
            return [pscustomobject]@{
                id=88L;tag_name=$Current.Tag;target_commitish=$Current.SourceCommit;draft=$Draft;prerelease=$true
                html_url=('https://github.com/life423/tablefront/releases/tag/'+$Current.Tag);assets=@()
            }
        }
        function Add-FixtureAsset($Current,[string]$Path,[string]$Name) {
            $item=Get-Item -LiteralPath $Path
            $digest=(Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
            $asset=[pscustomobject]@{
                id=(1000L+$Current.Release.assets.Count);name=$Name;state='uploaded';size=$item.Length
                digest=('sha256:'+$digest);browser_download_url=('https://github.com/life423/tablefront/releases/download/'+$Current.Tag+'/'+$Name)
            }
            if ($Current.CorruptUpload) { $asset.digest='sha256:'+('f'*64) }
            $Current.Release.assets=@($Current.Release.assets)+$asset
        }
        $Fixture.Calls.Add([pscustomobject]@{Arguments=@($Arguments)})
        $joined=$Arguments -join ' '
        if ($null -ne $Fixture.FailPattern -and $joined -match $Fixture.FailPattern) { throw 'Fixture transport failure.' }
        if ($Arguments[0] -ceq 'api') {
            $path=@($Arguments | Where-Object { $_ -cmatch '^repos/' })
            if ($path.Count -ne 1) { throw "Fixture expected one API path: $joined" }
            switch -Regex -CaseSensitive ($path[0]) {
                '^repos/life423/tablefront$' { return ConvertTo-FixtureJson $Fixture.Repository }
                '^repos/life423/tablefront/git/ref/heads/main$' {
                    $Fixture.MainReads++
                    $sha=if ($Fixture.AdvanceMainAfter -gt 0 -and $Fixture.MainReads -gt $Fixture.AdvanceMainAfter) {'b'*40} else {$Fixture.MainSha}
                    return ConvertTo-FixtureJson ([pscustomobject]@{ref='refs/heads/main';object=[pscustomobject]@{type='commit';sha=$sha}})
                }
                '^repos/life423/tablefront/git/ref/tags/' {
                    if ($null -eq $Fixture.TagSha) { throw 'HTTP 404: Not Found' }
                    return ConvertTo-FixtureJson ([pscustomobject]@{ref=('refs/tags/'+$Fixture.Tag);object=[pscustomobject]@{type=$Fixture.TagType;sha=$Fixture.TagSha}})
                }
                '^repos/life423/tablefront/git/tags/' {
                    return ConvertTo-FixtureJson ([pscustomobject]@{object=[pscustomobject]@{type='commit';sha=$Fixture.TagSha}})
                }
                '^repos/life423/tablefront/releases/tags/' {
                    # Drafts are not resolved by the public by-tag endpoint,
                    # even when the listing/detail requests are authenticated.
                    if ($null -eq $Fixture.Release -or $Fixture.Release.draft) { throw 'HTTP 404: Not Found' }
                    return ConvertTo-FixtureJson $Fixture.Release
                }
                '^repos/life423/tablefront/releases\?per_page=100&page=([1-9][0-9]*)$' {
                    $pageNumber=[int]$Matches[1]
                    if ($Fixture.CreateCount -gt 0 -and $Fixture.HiddenListReadsAfterCreate -gt 0) {
                        $Fixture.HiddenListReadsAfterCreate--
                        return '[]'
                    }
                    if ($Fixture.Page2Draft -and $pageNumber -eq 1) {
                        $padding=@(1..100 | ForEach-Object { [pscustomobject]@{id=(2000L+$_);tag_name=('other-preview-'+$_)} })
                        return ConvertTo-FixtureJson $padding
                    }
                    $targetPage=if ($Fixture.Page2Draft) {2} else {1}
                    if ($pageNumber -eq $targetPage -and $null -ne $Fixture.Release) {
                        return ConvertTo-FixtureJson (@($Fixture.Release)+@($Fixture.ExtraListedReleases))
                    }
                    return '[]'
                }
                '^repos/life423/tablefront/releases/([1-9][0-9]*)$' {
                    if ($null -eq $Fixture.Release) { throw 'HTTP 404: Not Found' }
                    if ($null -ne $Fixture.ReleaseDetailOverride) { return ConvertTo-FixtureJson $Fixture.ReleaseDetailOverride }
                    return ConvertTo-FixtureJson $Fixture.Release
                }
                '^repos/life423/tablefront/actions/workflows/validate-preview-package.yml$' { return ConvertTo-FixtureJson $Fixture.Workflow }
                '^repos/life423/tablefront/actions/workflows/(222|validate-preview-package.yml)/runs\?' {
                    $Fixture.ListReads++
                    $runs=if (-not $Fixture.RunVisible) {@()} elseif ($Fixture.ListReads -gt 1 -and $null -ne $Fixture.RunsAgain) {@($Fixture.RunsAgain)} else {@($Fixture.Runs)}
                    return ConvertTo-FixtureJson ([pscustomobject]@{total_count=$runs.Count;workflow_runs=@($runs)})
                }
                '^repos/life423/tablefront/actions/runs/555$' {
                    $Fixture.RunReads++
                    $run=if ($Fixture.RunReads -gt 1 -and $null -ne $Fixture.RunAgain) {$Fixture.RunAgain} else {$Fixture.Run}
                    return ConvertTo-FixtureJson $run
                }
                '^repos/life423/tablefront/actions/runs/555/attempts/[23]/jobs\?' { return ConvertTo-FixtureJson $Fixture.Jobs }
                '^repos/life423/tablefront/actions/runs/555/attempts/2$' { return ConvertTo-FixtureJson $Fixture.Run }
                default { throw "Unrecognized fixture API: $($path[0])" }
            }
        }
        elseif ($Arguments[0] -ceq 'release' -and $Arguments[1] -ceq 'create') {
            $Fixture.MutationCount++
            Require ((Get-ArgumentValue $Arguments '--repo') -ceq 'life423/tablefront') 'Draft staging must stay in the canonical repository.'
            Require ($null -eq $Fixture.Release) 'Release must not be recreated.'
            Require ($Arguments -contains '--draft') 'A new release must be a private draft.'
            Require ($Arguments -contains '--prerelease') 'Only previews may be staged.'
            Require ($Arguments -contains '--latest=false') 'A preview must never become Latest.'
            Require ((Get-ArgumentValue $Arguments '--target') -ceq $Fixture.SourceCommit) 'Draft must target the full source commit.'
            $Fixture.Release=New-FixtureRelease $Fixture
            $Fixture.CreateCount++
            return $Fixture.Release.html_url
        }
        elseif ($Arguments[0] -ceq 'release' -and $Arguments[1] -ceq 'upload') {
            $Fixture.MutationCount++
            Require ((Get-ArgumentValue $Arguments '--repo') -ceq 'life423/tablefront') 'Asset uploads must stay in the canonical repository.'
            Require ($Arguments -notcontains '--clobber') 'Existing assets may never be replaced.'
            foreach ($argument in $Arguments[3..($Arguments.Count-1)]) {
                if ($argument.StartsWith('--')) { break }
                $file=$argument.Split('#',2)[0]
                if (Test-Path -LiteralPath $file -PathType Leaf) { Add-FixtureAsset $Fixture $file ([IO.Path]::GetFileName($file)) }
            }
            return ''
        }
        elseif ($Arguments[0] -ceq 'release' -and $Arguments[1] -ceq 'edit') {
            $Fixture.MutationCount++
            Require ((Get-ArgumentValue $Arguments '--repo') -ceq 'life423/tablefront') 'Promotion must stay in the canonical repository.'
            Require ($Arguments -contains '--draft=false') 'Publication must explicitly release the draft.'
            Require ($Arguments -contains '--prerelease') 'Publication must preserve preview status.'
            Require ($Arguments -contains '--latest=false') 'Publication must preserve stable Latest.'
            $Fixture.Release.draft=$false
            $Fixture.TagSha=$Fixture.SourceCommit
            return ''
        }
        elseif ($Arguments[0] -ceq 'workflow' -and $Arguments[1] -ceq 'run') {
            $Fixture.MutationCount++; $Fixture.DispatchCount++; $Fixture.RunVisible=$true
            Require ((Get-ArgumentValue $Arguments '--repo') -ceq 'life423/tablefront') 'Package validation must use the canonical repository.'
            $Fixture.Run.created_at=[DateTime]::UtcNow.AddSeconds(1).ToString('o')
            return ''
        }
        elseif ($Arguments[0] -ceq 'run' -and $Arguments[1] -ceq 'download') {
            $Fixture.DownloadCount++
            Require ((Get-ArgumentValue $Arguments '--repo') -ceq 'life423/tablefront') 'Evidence download must use the canonical repository.'
            $destination=Get-ArgumentValue $Arguments '--dir'
            if ($null -eq $destination) { $destination=Get-ArgumentValue $Arguments '-D' }
            Require (-not [string]::IsNullOrWhiteSpace($destination)) 'Artifact download needs an explicit fresh directory.'
            $null=[IO.Directory]::CreateDirectory($destination)
            $path=Join-Path $destination $Fixture.DownloadFile
            if ($null -ne $Fixture.DownloadBytes) { [IO.File]::WriteAllBytes($path,$Fixture.DownloadBytes) }
            else { [IO.File]::WriteAllText($path,(ConvertTo-FixtureJson $Fixture.Validation),[Text.UTF8Encoding]::new($false)) }
            if ($null -ne $Fixture.AfterDownloadRun) {
                $Fixture.Run=$Fixture.AfterDownloadRun
                $Fixture.Runs=@($Fixture.AfterDownloadRun)
                $Fixture.Jobs.jobs[0].run_attempt=$Fixture.AfterDownloadRun.run_attempt
            }
            return ''
        }
        throw "Unrecognized fixture command: $joined"
    }.GetNewClosure()
}
function Get-DraftArguments($Fixture) {
    return @{
        SourceRoot=$Fixture.Root;SourceCommit=$Fixture.SourceCommit;Version=$Fixture.Version;ReleaseTag=$Fixture.Tag
        InstallerPath=$Fixture.Installer;BuildReceiptPath=$Fixture.BuildReceipt;PayloadManifestPath=$Fixture.Manifest
        NotesFile=$Fixture.Notes;GitHub=(New-GateTransport $Fixture)
    }
}
function Get-ValidationArguments($Fixture) {
    return @{
        SourceCommit=$Fixture.SourceCommit;Version=$Fixture.Version;ReleaseTag=$Fixture.Tag;InstallerSHA256=$Fixture.InstallerHash
        SourceInputsSHA256=('c'*64);PayloadManifestSHA256=('d'*64);PayloadManifestFileSHA256=(Get-FixtureHash $Fixture.Manifest)
        ValidationScope='gameplay';GitHub=(New-GateTransport $Fixture)
    }
}
function Write-ValidationFixture($Fixture) {
    $path=Join-Path $Fixture.Root 'validation.json'
    [IO.File]::WriteAllText($path,(ConvertTo-FixtureJson $Fixture.Validation),[Text.UTF8Encoding]::new($false))
    return $path
}

try {
    Check 'new preview remains private and uploads four exact byte-verified assets' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture
        $draft=New-PreviewDraft @arguments
        Require (-not $draft.ExistingPublic)
        Require $fixture.Release.draft
        Require ($fixture.Release.assets.Count -eq 4)
        $actualNames=@($fixture.Release.assets.name | Sort-Object) -join ','
        $expectedNames=@('Tablefront-Setup-v0.8.0.exe','build-receipt.json','payload-manifest.json','SHA256SUMS-v0.8.0.txt') | Sort-Object
        Require ($actualNames -ceq ($expectedNames -join ','))
        $sum=Join-Path $fixture.Root '.preview-draft-assets-v0.8.0-preview.1/SHA256SUMS-v0.8.0.txt'
        Require ([IO.File]::ReadAllText($sum) -ceq ($fixture.InstallerHash+' *Tablefront-Setup-v0.8.0.exe'+"`r`n"))
        Require ($draft.InstallerSHA256 -ceq $fixture.InstallerHash)
    }
    Check 'new private draft may become visible after delayed confirmation without another create' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture; $fixture.HiddenListReadsAfterCreate=2
        $draft=New-PreviewDraft @arguments -DraftConfirmationTimeoutSeconds 30 -DraftPollSeconds 0
        Require (-not $draft.ExistingPublic -and $fixture.Release.draft)
        Require ($fixture.CreateCount -eq 1 -and $fixture.HiddenListReadsAfterCreate -eq 0)
        Require ($fixture.Release.assets.Count -eq 4)
    }
    Check 'draft confirmation timeout leaves one private draft without uploading or recreating' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture; $fixture.HiddenListReadsAfterCreate=2
        Reject { New-PreviewDraft @arguments -DraftConfirmationTimeoutSeconds 0 -DraftPollSeconds 0 }
        Require ($fixture.CreateCount -eq 1 -and $fixture.MutationCount -eq 1)
        Require ($fixture.Release.draft -and $fixture.Release.assets.Count -eq 0)
    }
    Check 'main advancement during draft confirmation stops before any asset upload' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture
        $fixture.HiddenListReadsAfterCreate=2; $fixture.AdvanceMainAfter=1
        Reject { New-PreviewDraft @arguments -DraftConfirmationTimeoutSeconds 30 -DraftPollSeconds 0 }
        Require ($fixture.CreateCount -eq 1 -and $fixture.MutationCount -eq 1 -and $fixture.MainReads -eq 2)
        Require ($fixture.Release.draft -and $fixture.Release.assets.Count -eq 0)
    }
    Check 'matching complete draft resume performs no asset mutation' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture
        $null=New-PreviewDraft @arguments; $mutations=$fixture.MutationCount
        $draft=New-PreviewDraft @arguments
        Require (-not $draft.ExistingPublic)
        Require ($fixture.MutationCount -eq $mutations)
    }
    Check 'authenticated page-two draft is found without recreating or changing it' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture
        $null=New-PreviewDraft @arguments; $fixture.Page2Draft=$true; $mutations=$fixture.MutationCount
        $draft=New-PreviewDraft @arguments
        Require (-not $draft.ExistingPublic -and $fixture.MutationCount -eq $mutations)
        Require (@($fixture.Calls | Where-Object { $_.Arguments -contains 'repos/life423/tablefront/releases?per_page=100&page=2' }).Count -gt 0)
        Require (@($fixture.Calls | Where-Object { $_.Arguments -contains 'repos/life423/tablefront/releases/88' }).Count -gt 0)
    }
    Check 'duplicate listed exact draft tags reject without remote mutation' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture; $null=New-PreviewDraft @arguments
        $duplicate=Copy-Record $fixture.Release; $duplicate.id=89L; $fixture.ExtraListedReleases=@($duplicate)
        $mutations=$fixture.MutationCount; Reject { New-PreviewDraft @arguments }
        Require ($fixture.MutationCount -eq $mutations)
    }
    Check 'listed draft ID and release detail mismatch reject without remote mutation' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture; $null=New-PreviewDraft @arguments
        $fixture.ReleaseDetailOverride=Copy-Record $fixture.Release; $fixture.ReleaseDetailOverride.id=89L
        $mutations=$fixture.MutationCount; Reject { New-PreviewDraft @arguments }
        Require ($fixture.MutationCount -eq $mutations)
    }
    Check 'matching draft uploads only missing assets' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture
        $null=New-PreviewDraft @arguments
        $fixture.Release.assets=@($fixture.Release.assets | Where-Object name -CNE 'build-receipt.json')
        $mutations=$fixture.MutationCount
        $null=New-PreviewDraft @arguments
        Require ($fixture.Release.assets.Count -eq 4)
        Require ($fixture.MutationCount -eq $mutations+1)
    }
    Check 'matching existing public preview resumes without mutation' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture
        $null=New-PreviewDraft @arguments; $fixture.Release.draft=$false; $fixture.TagSha=$fixture.SourceCommit
        $mutations=$fixture.MutationCount; $draft=New-PreviewDraft @arguments
        Require $draft.ExistingPublic
        Require ($fixture.MutationCount -eq $mutations)
    }
    foreach ($field in @('target_commitish','tag_name','prerelease')) {
        $currentField=$field
        Check "existing release wrong $field rejects without mutation" {
            $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture
            $null=New-PreviewDraft @arguments; $mutations=$fixture.MutationCount
            if ($currentField -ceq 'tag_name') {
                $fixture.ReleaseDetailOverride=Copy-Record $fixture.Release
                $fixture.ReleaseDetailOverride.tag_name='different'
            } else {
                $fixture.Release.$currentField=if ($currentField -ceq 'prerelease') {$false} else {'different'}
            }
            Reject { New-PreviewDraft @arguments }
            Require ($fixture.MutationCount -eq $mutations)
        }
    }
    foreach ($field in @('digest','size','state')) {
        $currentField=$field
        Check "mismatching existing asset $field rejects without overwrite" {
            $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture
            $null=New-PreviewDraft @arguments; $mutations=$fixture.MutationCount
            $fixture.Release.assets[0].$currentField=if ($currentField -ceq 'size') {999L} else {'different'}
            Reject { New-PreviewDraft @arguments }
            Require ($fixture.MutationCount -eq $mutations)
        }
    }
    Check 'wrong existing tag commit rejects' {
        $fixture=New-GateFixture; $fixture.TagSha='b'*40; $arguments=Get-DraftArguments $fixture
        Reject { New-PreviewDraft @arguments }; Require ($fixture.MutationCount -eq 0)
    }
    Check 'published preview without its matching tag rejects' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture
        $null=New-PreviewDraft @arguments; $fixture.Release.draft=$false
        $mutations=$fixture.MutationCount; Reject { New-PreviewDraft @arguments }
        Require ($fixture.MutationCount -eq $mutations)
    }
    Check 'uploaded asset digest is checked before staging can succeed' {
        $fixture=New-GateFixture; $fixture.CorruptUpload=$true; $arguments=Get-DraftArguments $fixture
        Reject { New-PreviewDraft @arguments }; Require $fixture.Release.draft
    }
    foreach ($field in @('sourceCommit','version','channel','installerSHA256','installerBytes','sourceInputsSHA256','payloadManifestSHA256')) {
        $currentField=$field
        Check "mismatching build receipt $field rejects before remote mutation" {
            $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture
            $fixture.Build.$currentField=if ($currentField -ceq 'installerBytes') {999} else {'different'}
            [IO.File]::WriteAllText($fixture.BuildReceipt,(ConvertTo-FixtureJson $fixture.Build))
            Reject { New-PreviewDraft @arguments }; Require ($fixture.MutationCount -eq 0)
        }
    }
    Check 'preexisting mismatching staging bytes are preserved and reject' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture
        $staging=Join-Path $fixture.Root '.preview-draft-assets-v0.8.0-preview.1'
        $null=[IO.Directory]::CreateDirectory($staging)
        $path=Join-Path $staging 'build-receipt.json'; [IO.File]::WriteAllText($path,'preserve this mismatch')
        Reject { New-PreviewDraft @arguments }
        Require ([IO.File]::ReadAllText($path) -ceq 'preserve this mismatch')
        Require ($fixture.MutationCount -eq 0)
    }
    Check 'stable-style tag cannot stage a preview' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture; $arguments.ReleaseTag='v0.8.0'
        Reject { New-PreviewDraft @arguments }; Require ($fixture.MutationCount -eq 0)
    }

    # Remaining cases exercise validation provenance and the guarded promotion.
    Check 'successful latest exact workflow run is reused without dispatch' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture
        $run=Start-PreviewPackageValidation @arguments
        Require ($run.RunId -eq 555 -and $run.RunAttempt -eq 2)
        Require ($fixture.DispatchCount -eq 0)
    }
    Check 'new dispatch binds exact source tag hashes scope and main' {
        $fixture=New-GateFixture; $fixture.RunVisible=$false; $arguments=Get-ValidationArguments $fixture
        $run=Start-PreviewPackageValidation @arguments
        Require ($run.RunId -eq 555)
        Require ($fixture.DispatchCount -eq 1)
        $dispatch=@($fixture.Calls | Where-Object { $_.Arguments[0] -ceq 'workflow' -and $_.Arguments[1] -ceq 'run' })[0].Arguments
        Require ($dispatch -contains 'validate-preview-package.yml')
        Require ((Get-ArgumentValue $dispatch '--ref') -ceq 'main')
        Require (($dispatch -join ' ') -match [regex]::Escape($fixture.SourceCommit))
        Require (($dispatch -join ' ') -match [regex]::Escape($fixture.InstallerHash))
        Require (($dispatch -join ' ') -match [regex]::Escape($fixture.Tag))
    }
    Check 'validation dispatch rejects when main no longer matches source' {
        $fixture=New-GateFixture; $fixture.MainSha='b'*40; $arguments=Get-ValidationArguments $fixture
        Reject { Start-PreviewPackageValidation @arguments }; Require ($fixture.DispatchCount -eq 0)
    }
    Check 'failed matching package validation needs explicit retry rather than new dispatch' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture; $fixture.Run.conclusion='failure'
        Reject { Start-PreviewPackageValidation @arguments }; Require ($fixture.DispatchCount -eq 0)
    }
    Check 'matching active package validation is reused without duplicate dispatch' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture
        $fixture.Run.status='in_progress'; $fixture.Run.conclusion=$null
        $run=Start-PreviewPackageValidation @arguments
        Require ($run.RunId -eq 555 -and $fixture.DispatchCount -eq 0)
    }
    Check 'wait accepts only exact latest successful attempt and required job' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture
        $run=Wait-PreviewPackageValidation @arguments -RunId 555 -TimeoutSeconds 1 -PollSeconds 0
        Require ($run.RunId -eq 555 -and $run.RunAttempt -eq 2)
        Require ($fixture.MutationCount -eq 0)
    }
    foreach ($field in @('event','head_branch','head_sha','path','workflow_id','display_title','conclusion')) {
        $currentField=$field
        Check "validation run wrong $field cannot pass wait" {
            $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture
            $fixture.Run.$currentField=if ($currentField -ceq 'workflow_id') {999L} else {'different'}
            Reject { Wait-PreviewPackageValidation @arguments -RunId 555 -TimeoutSeconds 1 -PollSeconds 0 }
        }
    }
    Check 'fork validation source cannot pass wait' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture
        $fixture.Run.head_repository.full_name='fork/tablefront'
        Reject { Wait-PreviewPackageValidation @arguments -RunId 555 -TimeoutSeconds 1 -PollSeconds 0 }
    }
    foreach ($field in @('name','run_id','run_attempt','head_sha','status','conclusion')) {
        $currentField=$field
        Check "wrong validation job $field rejects" {
            $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture
            $fixture.Jobs.jobs[0].$currentField=if ($currentField -in @('run_id','run_attempt')) {999L} else {'different'}
            Reject { Wait-PreviewPackageValidation @arguments -RunId 555 -TimeoutSeconds 1 -PollSeconds 0 }
        }
    }
    Check 'old successful jobs cannot approve a newly started rerun' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture
        $fixture.RunAgain=Copy-Record $fixture.Run; $fixture.RunAgain.run_attempt=3; $fixture.RunAgain.status='queued'; $fixture.RunAgain.conclusion=$null
        Reject { Wait-PreviewPackageValidation @arguments -RunId 555 -TimeoutSeconds 1 -PollSeconds 0 }
    }
    Check 'newer failed matching run blocks old successful package validation' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture
        $newer=Copy-Record $fixture.Run; $newer.id=556L; $newer.html_url='https://github.com/life423/tablefront/actions/runs/556'; $newer.conclusion='failure'
        $fixture.Runs=@($fixture.Run,$newer)
        Reject { Wait-PreviewPackageValidation @arguments -RunId 555 -TimeoutSeconds 1 -PollSeconds 0 }
    }
    Check 'source main advancement prevents validation approval' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture; $fixture.MainSha='b'*40
        Reject { Wait-PreviewPackageValidation @arguments -RunId 555 -TimeoutSeconds 1 -PollSeconds 0 }
    }
    Check 'main advancement after successful jobs is caught by final ref check' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture; $fixture.AdvanceMainAfter=1
        Reject { Wait-PreviewPackageValidation @arguments -RunId 555 -TimeoutSeconds 1 -PollSeconds 0 }
        Require ($fixture.MainReads -eq 2)
    }
    Check 'receipt downloads exact run and attempt artifact into fresh destination' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture
        $destination=Join-Path $fixture.Root 'download'
        $receipt=Get-PreviewValidationReceipt @arguments -RunId 555 -RunAttempt 2 -Destination $destination
        Require ($fixture.DownloadCount -eq 1)
        $download=@($fixture.Calls | Where-Object { $_.Arguments[0] -ceq 'run' -and $_.Arguments[1] -ceq 'download' })[0].Arguments
        Require ($download -contains 'preview-package-validation-555-2')
        Require (Test-Path -LiteralPath (Join-Path $destination 'validation.json') -PathType Leaf)
    }
    foreach ($field in @('sourceCommit','version','channel','installerSHA256','sourceInputsSHA256','payloadManifestSHA256','payloadManifestFileSHA256','scope','ciRunId','ciRunAttempt','runId','runAttempt','passed','playableVerified','validationMode')) {
        $currentField=$field
        Check "receipt wrong $field rejects" {
            $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture
            $fixture.Validation.$currentField=if ($currentField -in @('passed','playableVerified')) {$false} elseif ($currentField -in @('ciRunId','ciRunAttempt','runId','runAttempt')) {999} else {'different'}
            Reject { Get-PreviewValidationReceipt @arguments -RunId 555 -RunAttempt 2 -Destination (Join-Path $fixture.Root 'download') }
        }
    }
    Check 'artifact receipt larger than one MiB rejects' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture; $fixture.DownloadBytes=[byte[]]::new(1MB+1)
        Reject { Get-PreviewValidationReceipt @arguments -RunId 555 -RunAttempt 2 -Destination (Join-Path $fixture.Root 'download') }
    }
    Check 'artifact becomes unusable if a new successful attempt replaces it during download' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture
        $fixture.AfterDownloadRun=Copy-Record $fixture.Run; $fixture.AfterDownloadRun.run_attempt=3
        Reject { Get-PreviewValidationReceipt @arguments -RunId 555 -RunAttempt 2 -Destination (Join-Path $fixture.Root 'download') }
        Require ($fixture.DownloadCount -eq 1 -and $fixture.Run.run_attempt -eq 3)
    }
    Check 'existing receipt destination is preserved and never downloaded over' {
        $fixture=New-GateFixture; $arguments=Get-ValidationArguments $fixture; $destination=Join-Path $fixture.Root 'download'
        $null=[IO.Directory]::CreateDirectory($destination); $marker=Join-Path $destination 'preserve.txt'; [IO.File]::WriteAllText($marker,'keep')
        Reject { Get-PreviewValidationReceipt @arguments -RunId 555 -RunAttempt 2 -Destination $destination }
        Require ($fixture.DownloadCount -eq 0 -and [IO.File]::ReadAllText($marker) -ceq 'keep')
    }
    Check 'promotion requires matching receipt and rechecks exact package and hosted result' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture
        $null=New-PreviewDraft @arguments
        $receipt=Write-ValidationFixture $fixture
        $null=Complete-PreviewDraft @arguments -ValidationReceiptPath $receipt -RunId 555 -RunAttempt 2 -ValidationScope gameplay
        Require (-not $fixture.Release.draft)
        Require $fixture.Release.prerelease
        Require (@($fixture.Calls | Where-Object { $_.Arguments[0] -ceq 'release' -and $_.Arguments[1] -ceq 'edit' }).Count -eq 1)
    }
    Check 'invalid receipt never promotes draft' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture; $null=New-PreviewDraft @arguments
        $fixture.Validation.passed=$false; $receipt=Write-ValidationFixture $fixture; $mutations=$fixture.MutationCount
        Reject { Complete-PreviewDraft @arguments -ValidationReceiptPath $receipt -RunId 555 -RunAttempt 2 -ValidationScope gameplay }
        Require ($fixture.MutationCount -eq $mutations -and $fixture.Release.draft)
    }
    Check 'malformed receipt never promotes draft or edits remote state' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture; $null=New-PreviewDraft @arguments
        $receipt=Join-Path $fixture.Root 'validation.json'; [IO.File]::WriteAllText($receipt,'{')
        $mutations=$fixture.MutationCount
        Reject { Complete-PreviewDraft @arguments -ValidationReceiptPath $receipt -RunId 555 -RunAttempt 2 -ValidationScope gameplay }
        Require ($fixture.MutationCount -eq $mutations -and $fixture.Release.draft)
    }
    Check 'changed remote installer bytes never promote draft' {
        $fixture=New-GateFixture; $arguments=Get-DraftArguments $fixture; $null=New-PreviewDraft @arguments
        $fixture.Release.assets[0].digest='sha256:'+('f'*64); $receipt=Write-ValidationFixture $fixture; $mutations=$fixture.MutationCount
        Reject { Complete-PreviewDraft @arguments -ValidationReceiptPath $receipt -RunId 555 -RunAttempt 2 -ValidationScope gameplay }
        Require ($fixture.MutationCount -eq $mutations -and $fixture.Release.draft)
    }
} finally {
    $resolved=[IO.Path]::GetFullPath($temporary)
    $tempBase=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
    if (-not $resolved.StartsWith($tempBase,[StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetFileName($resolved) -notlike 'TablefrontPreviewPackageGate-*' -or
        -not (Test-Path -LiteralPath (Join-Path $resolved '.fixture-owned') -PathType Leaf)) {
        throw 'Refusing cleanup outside the verified package-gate fixture directory.'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
$failed=@($results | Where-Object { -not $_.passed }).Count
$report=[ordered]@{suite='Tablefront preview package gate mock tests';completedUtc=[DateTime]::UtcNow.ToString('o');passed=$results.Count-$failed;failed=$failed;tests=@($results)}
$resultFull=[IO.Path]::GetFullPath($ResultPath); $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($resultFull))
[IO.File]::WriteAllText($resultFull,($report | ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
if ($failed) {
    $results | Where-Object { -not $_.passed } | Format-Table name,error -Wrap | Out-String | Write-Output
    throw "$failed preview package gate tests failed. See $resultFull"
}
Write-Output "Passed $($results.Count) preview package gate tests. Report: $resultFull"
