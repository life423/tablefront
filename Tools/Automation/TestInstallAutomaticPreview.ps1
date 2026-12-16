#requires -Version 7.0
param([string]$ResultPath=(Join-Path $PSScriptRoot '..\..\TestResults\automatic-preview-install-tests.json'))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
$repoRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$installer=Join-Path $PSScriptRoot 'InstallAutomaticPreview.ps1'
$results=[Collections.Generic.List[object]]::new()
function Check([string]$Name,[scriptblock]$Body) {
    try { & $Body|Out-Null; $results.Add([pscustomobject]@{name=$Name;passed=$true}) }
    catch { $results.Add([pscustomobject]@{name=$Name;passed=$false;error=$_.Exception.Message}) }
}
function Require([bool]$Condition) { if (!$Condition) { throw 'Assertion failed.' } }
function Reject([scriptblock]$Body,[string]$Message) {
    $rejected=$false
    try { & $Body|Out-Null } catch { if ($_.Exception.Message -notmatch $Message) { throw }; $rejected=$true }
    Require $rejected
}
function FixtureGit([string[]]$Arguments) {
    $output=@(& git -C $fixtureRepo @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw ('Fixture Git command failed: '+($output -join ' ')) }
    return ($output -join "`n").TrimEnd()
}
function Invoke-FixtureInstall([hashtable]$Parameters) {
    $isolated=$Parameters.Clone()
    # Never use the real user's default short working directory during tests.
    $isolated.WorkingRoot=Join-Path $isolated.InstallationRoot 'work'
    return & $installer @isolated
}
$fixtureRoot=Join-Path ([IO.Path]::GetTempPath()) ('TablefrontPublisherInstallTests-'+[Guid]::NewGuid().ToString('N'))
$fixtureRepo=Join-Path $fixtureRoot 'source'
$null=New-Item -ItemType Directory -Path (Join-Path $fixtureRepo 'Tools\Automation'),(Join-Path $fixtureRepo 'Tools\Updates'),(Join-Path $fixtureRepo 'Assets\Scripts'),(Join-Path $fixtureRepo 'ProjectSettings') -Force
$rsa=[Security.Cryptography.RSACryptoServiceProvider]::new(2048);$rsa.PersistKeyInCsp=$false
$existingGh=Get-Item function:gh -ErrorAction SilentlyContinue
try {
    foreach ($name in @('InvokeAutomaticPreview.ps1','AutomaticPreviewPlan.psm1','PreviewCandidate.psm1','PreviewPackageGate.psm1','BuildPreviewPlayer.ps1')) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $fixtureRepo ('Tools\Automation\'+$name)) }
    Copy-Item -LiteralPath (Join-Path $repoRoot 'Tools\ReleasePackage.psm1') -Destination (Join-Path $fixtureRepo 'Tools\ReleasePackage.psm1')
    $public=$rsa.ToXmlString($false)
    $keyPath=Join-Path $fixtureRoot 'fixture-key.xml'
    [IO.File]::WriteAllText($keyPath,$rsa.ToXmlString($true))
    [IO.File]::WriteAllText((Join-Path $fixtureRepo 'Tools\Updates\PublicKey.xml'),$public)
    [IO.File]::WriteAllText((Join-Path $fixtureRepo 'Assets\Scripts\Game.cs'),'// fixture gameplay')
    [IO.File]::WriteAllText((Join-Path $fixtureRepo 'ProjectSettings\ProjectVersion.txt'),'m_EditorVersion: 6000.6.10f1')
    $unityPath=Join-Path $fixtureRoot 'inert-unity.exe'; $compilerPath=Join-Path $fixtureRoot 'inert-iscc.exe'
    [IO.File]::WriteAllBytes($unityPath,[byte[]]@(1,2,3)); [IO.File]::WriteAllBytes($compilerPath,[byte[]]@(4,5,6))
    Import-Module (Join-Path $repoRoot 'Tools\ReleasePackage.psm1') -Force
    $package=[pscustomobject]@{Version='0.7.1';Channel='preview';Hash=('a'*64);Size=123;Url='https://github.com/life423/tablefront/releases/download/v0.7.1-preview.1/Tablefront-Setup-v0.7.1.exe';FeedPath='Updates/preview.json';PublicKey=$public;PrivateKeyPath=$keyPath}
    $null=Save-ReleaseFeed $fixtureRepo $package
    $null=FixtureGit @('init','--quiet','--initial-branch=main')
    $null=FixtureGit @('config','user.name','Tablefront Installer Fixture')
    $null=FixtureGit @('config','user.email','fixture@example.invalid')
    $null=FixtureGit @('config','core.autocrlf','false')
    $null=FixtureGit @('add','--all'); $null=FixtureGit @('commit','--quiet','-m','Published fixture payload')
    $baseline=FixtureGit @('rev-parse','HEAD')
    [IO.File]::WriteAllText((Join-Path $fixtureRepo 'README.md'),'Tooling-only advancement')
    $null=FixtureGit @('add','--all'); $null=FixtureGit @('commit','--quiet','-m','Reviewed tooling change')
    $head=FixtureGit @('rev-parse','HEAD')
    $global:TablefrontInstallFixtureApi=@{
        'repos/life423/tablefront/git/ref/heads/main'=@{ref='refs/heads/main';object=@{type='commit';sha=$head}}
        'repos/life423/tablefront/releases/tags/v0.7.1-preview.1'=@{draft=$false;prerelease=$true;tag_name='v0.7.1-preview.1';assets=@(@{browser_download_url=$package.Url;size=123;digest=('sha256:'+$package.Hash)})}
        'repos/life423/tablefront/git/ref/tags/v0.7.1-preview.1'=@{ref='refs/tags/v0.7.1-preview.1';object=@{type='commit';sha=$baseline}}
    }
    # Replace only read-only GitHub transport. The inert tool bytes are never executed.
    function gh {
        param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Arguments)
        if ($Arguments.Count -ne 4 -or $Arguments[0] -cne 'api' -or $Arguments[1] -cne '--method' -or $Arguments[2] -cne 'GET' -or !$global:TablefrontInstallFixtureApi.ContainsKey($Arguments[3])) { throw 'Fixture forbids all non-GET or unexpected GitHub calls.' }
        $global:LASTEXITCODE=0
        return $global:TablefrontInstallFixtureApi[$Arguments[3]]|ConvertTo-Json -Depth 12 -Compress
    }
    $installArgs=@{RepositoryRoot=$fixtureRepo;InstallationRoot=(Join-Path $fixtureRoot 'installed');PrivateKeyPath=$keyPath;UnityCliPath=$unityPath;CompilerPath=$compilerPath}
    $script:installed=$null
    Check 'tooling-only main adopts the actual signed published preview baseline' {
        $script:installed=Invoke-FixtureInstall $installArgs
        Require ($installed.installed -and !$installed.activated -and !$installed.schedulerCreated)
        $state=Get-Content -LiteralPath $installed.statePath -Raw|ConvertFrom-Json
        Require ($state.baselineCommit -ceq $baseline -and $state.reviewedSourceCommit -ceq $head -and $state.baselineVersion -ceq '0.7.1' -and $state.pending -eq $null)
    }
    Check 'fixed controller files match source; configuration is preview-only and contains no key bytes' {
        Require ($null -ne $installed)
        $configText=Get-Content -LiteralPath $installed.configPath -Raw
        $config=$configText|ConvertFrom-Json
        Require ($config.schema -eq 1 -and $config.repository -ceq 'life423/tablefront' -and $config.branch -ceq 'main' -and $config.channel -ceq 'preview')
        Require ($config.workingRoot -ceq (Join-Path $installArgs.InstallationRoot 'work'))
        Require ($config.privateKeyPath -ceq $keyPath -and $configText -notmatch '<RSAKeyValue>|<Modulus>|<D>')
        foreach ($name in @('InvokeAutomaticPreview.ps1','AutomaticPreviewPlan.psm1','PreviewCandidate.psm1','PreviewPackageGate.psm1','BuildPreviewPlayer.ps1')) {
            Require ((Get-FileHash -LiteralPath (Join-Path $fixtureRepo ('Tools\Automation\'+$name))).Hash -ceq (Get-FileHash -LiteralPath (Join-Path $installArgs.InstallationRoot ('controller\Tools\Automation\'+$name))).Hash)
        }
        Require (!(Test-Path -LiteralPath (Join-Path $installArgs.InstallationRoot 'private-key.xml')))
    }
    Check 'repeat installation refuses to overwrite controller or state' {
        $before=(Get-FileHash -LiteralPath $installed.statePath).Hash
        Reject {Invoke-FixtureInstall $installArgs} 'already exists'
        Require ((Get-FileHash -LiteralPath $installed.statePath).Hash -ceq $before)
    }
    Check 'missing signing key is rejected before installation' {
        $argsCopy=$installArgs.Clone();$argsCopy.InstallationRoot=Join-Path $fixtureRoot 'missing-key';$argsCopy.PrivateKeyPath=Join-Path $fixtureRoot 'absent-key.xml'
        Reject {Invoke-FixtureInstall $argsCopy} 'signing key is missing'
        Require (!(Test-Path -LiteralPath $argsCopy.InstallationRoot))
    }
    Check 'repository-contained controller installation is rejected' {
        $argsCopy=$installArgs.Clone();$argsCopy.InstallationRoot=Join-Path $fixtureRepo 'publisher'
        Reject {Invoke-FixtureInstall $argsCopy} 'outside the source repository'
    }
    Check 'missing compiler path is rejected without executing a tool' {
        $argsCopy=$installArgs.Clone();$argsCopy.InstallationRoot=Join-Path $fixtureRoot 'missing-compiler';$argsCopy.CompilerPath=Join-Path $fixtureRoot 'absent-compiler.exe'
        Reject {Invoke-FixtureInstall $argsCopy} 'Required local tool is missing'
    }
    Check 'missing controller module is rejected before baseline adoption' {
        $modulePath=Join-Path $fixtureRepo 'Tools\Automation\AutomaticPreviewPlan.psm1';$saved=[IO.File]::ReadAllBytes($modulePath)
        try {
            Remove-Item -LiteralPath $modulePath
            $argsCopy=$installArgs.Clone();$argsCopy.InstallationRoot=Join-Path $fixtureRoot 'missing-module'
            Reject {Invoke-FixtureInstall $argsCopy} 'Required reviewed publisher module/tool is missing'
        } finally {[IO.File]::WriteAllBytes($modulePath,$saved)}
    }
    Check 'tampered public asset metadata blocks baseline adoption' {
        $global:TablefrontInstallFixtureApi['repos/life423/tablefront/releases/tags/v0.7.1-preview.1'].assets[0].digest='sha256:'+('b'*64)
        try {$argsCopy=$installArgs.Clone();$argsCopy.InstallationRoot=Join-Path $fixtureRoot 'tampered-asset';Reject {Invoke-FixtureInstall $argsCopy} 'does not match its signed feed'}
        finally {$global:TablefrontInstallFixtureApi['repos/life423/tablefront/releases/tags/v0.7.1-preview.1'].assets[0].digest='sha256:'+('a'*64)}
    }
    Check 'dirty reviewed checkout is rejected before adoption' {
        $gamePath=Join-Path $fixtureRepo 'Assets\Scripts\Game.cs';$saved=[IO.File]::ReadAllBytes($gamePath)
        try {
            [IO.File]::WriteAllText($gamePath,'// uncommitted fixture change')
            $argsCopy=$installArgs.Clone();$argsCopy.InstallationRoot=Join-Path $fixtureRoot 'dirty-source'
            Reject {Invoke-FixtureInstall $argsCopy} 'requires a clean source checkout'
            Require (!(Test-Path -LiteralPath $argsCopy.InstallationRoot))
        } finally {[IO.File]::WriteAllBytes($gamePath,$saved)}
    }
    Check 'non-main source branch is rejected before adoption' {
        $null=FixtureGit @('switch','--quiet','-c','fixture-feature')
        try {
            $argsCopy=$installArgs.Clone();$argsCopy.InstallationRoot=Join-Path $fixtureRoot 'feature-source'
            Reject {Invoke-FixtureInstall $argsCopy} 'root of its main checkout'
            Require (!(Test-Path -LiteralPath $argsCopy.InstallationRoot))
        } finally {$null=FixtureGit @('switch','--quiet','main')}
    }
    Check 'unshipped gameplay is never adopted as an already published baseline' {
        [IO.File]::WriteAllText((Join-Path $fixtureRepo 'Assets\Scripts\Game.cs'),'// changed gameplay')
        $null=FixtureGit @('add','--all');$null=FixtureGit @('commit','--quiet','-m','Unshipped gameplay')
        $global:TablefrontInstallFixtureApi['repos/life423/tablefront/git/ref/heads/main'].object.sha=FixtureGit @('rev-parse','HEAD')
        $argsCopy=$installArgs.Clone();$argsCopy.InstallationRoot=Join-Path $fixtureRoot 'unshipped-game'
        Reject {Invoke-FixtureInstall $argsCopy} 'unshipped game/package changes'
        Require (!(Test-Path -LiteralPath $argsCopy.InstallationRoot))
    }
    Check 'stable channel is rejected by installed controller configuration guard' {
        Import-Module (Join-Path $repoRoot 'Tools\Automation\AutomaticPreviewPlan.psm1') -Force
        $config=Get-Content -LiteralPath $installed.configPath -Raw|ConvertFrom-Json;$config.channel='stable'
        Reject {Assert-AutomaticPreviewConfig $config} 'restricted to life423/tablefront main previews'
    }
} finally {
    $rsa.Dispose()
    Remove-Variable -Name TablefrontInstallFixtureApi -Scope Global -ErrorAction SilentlyContinue
    if ($existingGh) { Set-Item function:gh $existingGh.ScriptBlock } else { Remove-Item function:gh -ErrorAction SilentlyContinue }
    $full=[IO.Path]::GetFullPath($fixtureRoot)
    $tempBase=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
    if (!$full.StartsWith($tempBase,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($full) -notlike 'TablefrontPublisherInstallTests-*') { throw 'Refusing fixture cleanup outside its verified temporary root.' }
    Remove-Item -LiteralPath $full -Recurse -Force
}
$summary=[ordered]@{verifiedUtc=[DateTimeOffset]::UtcNow.ToString('o');passed=@($results|Where-Object passed -EQ $true).Count;failed=@($results|Where-Object passed -EQ $false).Count;githubMutations=0;nativeToolBuilds=0;gameOrInstallerLaunches=0;schedulersCreated=0;checks=$results}
$null=New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($ResultPath))) -Force
$summary|ConvertTo-Json -Depth 8|Set-Content -LiteralPath $ResultPath -Encoding utf8NoBOM
$summary|ConvertTo-Json -Depth 8
if ($summary.failed) { throw 'Automatic publisher installation safeguards failed.' }
