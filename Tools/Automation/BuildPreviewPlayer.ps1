#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$ProjectPath,
    [Parameter(Mandatory=$true)][string]$OutputDirectory,
    [Parameter(Mandatory=$true)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$')][string]$CandidateId,
    [ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')][string]$Version,
    [string]$UnityCliPath,
    [switch]$RunLocalQa
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if (!$IsWindows) { throw 'Preview player building requires Windows.' }

function Get-FileSHA256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}
function Assert-ChildPath([string]$Path,[string]$Parent) {
    $parentPath=[IO.Path]::GetFullPath($Parent).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $childPath=[IO.Path]::GetFullPath($Path)
    if (!$childPath.StartsWith($parentPath+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
        throw "Path is outside its owned directory: $childPath"
    }
    return $childPath
}
function Read-Evidence([string]$Path) {
    $file=Get-Item -LiteralPath $Path
    if ($file.Length -le 0 -or $file.Length -gt 1MB) { throw "Invalid evidence size: $Path" }
    return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
}
function Assert-NoScriptErrors([string]$Path) {
    $text=Get-Content -LiteralPath $Path -Raw
    $pattern='(?im)^\s*(?:Unhandled\s+)?(?:[A-Za-z_][\w.]*Exception|Exception)\s*:|\berror CS\d+\b|^\s*Shader error\b|\b(?:Fatal error|Crash!!!|Receiving unhandled NULL exception)'
    if ($text -match $pattern) { throw "Build/runtime log contains an exception or compiler/shader error: $Path" }
}
function Assert-PathMatches([string]$Actual,[string]$Expected) {
    if (![IO.Path]::GetFullPath($Actual).Equals([IO.Path]::GetFullPath($Expected),[StringComparison]::OrdinalIgnoreCase)) {
        throw 'A build manifest path does not match its owned output.'
    }
}
function Assert-PlayerBuild($Build,[string]$Kind,[string]$Root) {
    if ($Build.schema -ne 1 -or $Build.candidateId -cne $CandidateId -or $Build.kind -cne $Kind -or $Build.result -cne 'Succeeded' -or
        $Build.errors -ne 0 -or $Build.bytes -le 0 -or $Build.scene -cne 'Assets/Scenes/Tablefront.unity') {
        throw "The $Kind player did not pass its real Unity build report."
    }
    Assert-PathMatches $Build.playerRoot $Root
    Assert-PathMatches $Build.executablePath (Join-Path $Root 'Tablefront.exe')
    $info=@(Get-Content -LiteralPath (Join-Path $Root 'Tablefront_Data/app.info'))
    if ($info.Count -lt 2 -or $info[0] -cne $Build.company -or $info[1] -cne $Build.product) {
        throw "The packaged $Kind player identity does not match its build evidence."
    }
}
function Get-ResourceHashes([string]$Root) {
    $files=@(Get-ChildItem -LiteralPath (Join-Path $Root 'Tablefront_Data') -Filter 'resources.assets*' -File | Sort-Object Name)
    if (@($files | Where-Object Name -CEQ 'resources.assets').Count -ne 1) { throw 'The built player has no packed Resources file.' }
    return @($files | ForEach-Object { [pscustomobject]@{relativePath=('Tablefront_Data/'+$_.Name);sha256=(Get-FileSHA256 $_.FullName)} })
}
function Assert-ResourceHashes($Actual,$Expected) {
    if (@($Actual).Count -ne @($Expected).Count) { throw 'Packed Resources file sets differ.' }
    for ($index=0;$index -lt @($Actual).Count;$index++) {
        if ($Actual[$index].relativePath -cne $Expected[$index].relativePath -or $Actual[$index].sha256 -cne $Expected[$index].sha256) {
            throw 'Packed Resources bytes differ.'
        }
    }
}

$project=(Resolve-Path -LiteralPath $ProjectPath).Path.TrimEnd([IO.Path]::DirectorySeparatorChar)
$output=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd([IO.Path]::DirectorySeparatorChar)
if ($output.Equals($project,[StringComparison]::OrdinalIgnoreCase) -or
    $output.StartsWith($project+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Build output must be outside the isolated Unity project.'
}
foreach ($relative in @('Assets/Scenes/Tablefront.unity','Assets/Editor/TablefrontPreviewBuild.cs','Assets/Resources/commander-policy.json','Tools/Updates/PublicKey.xml','ProjectSettings/ProjectVersion.txt','ProjectSettings/ProjectSettings.asset','ProjectSettings/AudioManager.asset')) {
    if (!(Test-Path -LiteralPath (Join-Path $project $relative) -PathType Leaf)) { throw "Required project input is missing: $relative" }
}
if (Test-Path -LiteralPath $output) {
    if (!(Test-Path -LiteralPath $output -PathType Container) -or @(Get-ChildItem -LiteralPath $output -Force).Count) {
        throw 'Use a new or empty output directory; existing builds and evidence are never overwritten.'
    }
}
if ([string]::IsNullOrWhiteSpace($UnityCliPath)) { $UnityCliPath=(Get-Command unity -CommandType Application -ErrorAction Stop).Source }
$UnityCliPath=(Resolve-Path -LiteralPath $UnityCliPath).Path
$null=New-Item -ItemType Directory -Path $output -Force
$reports=Join-Path $output 'reports'
$null=New-Item -ItemType Directory -Path $reports
$editorLog=Join-Path $reports 'unity-editor.log'
$cliLog=Join-Path $reports 'unity-cli.json'
$manifestPath=Join-Path $reports 'build-manifest.json'
$productionRoot=Join-Path $output 'production'
$productionReportPath=Join-Path $reports 'production-build.json'
$qaRoot=$null
$qaReportPath=$null
$qaCompany=$null
$qaProduct=$null
$qaCompanyRoot=$null
$qaData=$null
$qaRegistry=$null
$benchmarkCopy=$null
$qaLog=$null
if ($RunLocalQa) {
    # Optional debugging only. Automatic preview validation runs the exact package on hosted Windows.
    $qaRoot=Join-Path $output 'qa'
    $qaReportPath=Join-Path $reports 'qa-build.json'
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $candidateHash=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($CandidateId))).Replace('-','').ToLowerInvariant().Substring(0,16) }
    finally { $sha.Dispose() }
    $qaCompany='TablefrontReleaseQA'
    $qaProduct='Candidate-'+$candidateHash+'-'+[Guid]::NewGuid().ToString('N').Substring(0,12)
    $localLow=Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)) 'AppData/LocalLow'
    $qaCompanyRoot=Join-Path $localLow $qaCompany
    $qaData=Assert-ChildPath (Join-Path $qaCompanyRoot $qaProduct) $qaCompanyRoot
    $qaRegistry='HKCU:\Software\TablefrontReleaseQA\'+$qaProduct
    if (Test-Path -LiteralPath $qaData) { throw 'The generated QA data path already exists; no player was launched.' }
    if (Test-Path -LiteralPath $qaRegistry) { throw 'The generated QA registry key already exists; no player was launched.' }
    $benchmarkCopy=Join-Path $reports 'qa-headless-benchmark.json'
    $qaLog=Join-Path $reports 'qa-player.log'
}

$settingsPaths=@('ProjectSettings/ProjectSettings.asset','ProjectSettings/AudioManager.asset') | ForEach-Object { Join-Path $project $_ }
$settingsBefore=@{}
foreach ($path in $settingsPaths) { $settingsBefore[$path]=[IO.File]::ReadAllBytes($path) }
$policyPath=Join-Path $project 'Assets/Resources/commander-policy.json'
$policyHash=Get-FileSHA256 $policyPath
$publicKeyHash=Get-FileSHA256 (Join-Path $project 'Tools/Updates/PublicKey.xml')
$qaProcess=$null
$qaStarted=$false
$startedUtc=[DateTimeOffset]::UtcNow
try {
    $arguments=@('run',$project,'--timeout','1200','--log-file',$editorLog,'--no-tail','--format','json','--non-interactive','--',
        '-nographics','-buildTarget','Win64','-executeMethod','TablefrontPreviewBuild.Build',
        '-tablefront-preview-output',$output,'-tablefront-preview-candidate',$CandidateId,'-tablefrontBuildOnly',([string](!$RunLocalQa)).ToLowerInvariant())
    if ($RunLocalQa) { $arguments+=@('-tablefront-preview-qa-product',$qaProduct) }
    if (![string]::IsNullOrWhiteSpace($Version)) { $arguments+=@('-tablefront-preview-version',$Version) }
    $cliOutput=@(& $UnityCliPath @arguments 2>&1)
    $cliExit=$LASTEXITCODE
    [IO.File]::WriteAllText($cliLog,($cliOutput -join [Environment]::NewLine),[Text.UTF8Encoding]::new($false))
    if ($cliExit -ne 0) { throw "Unity batch build failed with exit $cliExit. Inspect $cliLog and $editorLog; no QA player was launched." }
    Assert-NoScriptErrors $editorLog
    $manifest=Read-Evidence $manifestPath
    if ($manifest.schema -ne 1 -or $manifest.candidateId -cne $CandidateId -or $manifest.settingsRestored -ne $true -or
        $manifest.buildOnly -isnot [bool] -or $manifest.buildOnly -ne (!$RunLocalQa)) { throw 'The fresh build manifest does not match this candidate or build scope.' }
    Assert-PathMatches $manifest.productionPlayerRoot $productionRoot
    Assert-PathMatches $manifest.productionBuildReport $productionReportPath
    $production=Read-Evidence $productionReportPath
    Assert-PlayerBuild $production 'production' $productionRoot
    if (![string]::IsNullOrWhiteSpace($Version) -and $production.bundleVersion -cne $Version) { throw 'The built player does not have the requested package version.' }
    $assemblyRelative='Tablefront_Data/Managed/Assembly-CSharp.dll'
    $runtimeHash=Get-FileSHA256 (Join-Path $productionRoot $assemblyRelative)
    if ($runtimeHash -cne $manifest.runtimeAssemblySHA256) { throw 'The production runtime bytes do not match the build manifest.' }
    $resourceHashes=@(Get-ResourceHashes $productionRoot)
    Assert-ResourceHashes $resourceHashes @($manifest.resourceFiles)
    if ($policyHash -cne (Get-FileSHA256 $policyPath) -or $policyHash -cne $manifest.policySourceSHA256) { throw 'The frozen policy source changed during the build.' }

    if ($RunLocalQa) {
        if ($manifest.runtimeEquivalent -ne $true -or $manifest.qaCompany -cne $qaCompany -or $manifest.qaProduct -cne $qaProduct) { throw 'The optional QA manifest has an invalid identity or equivalence result.' }
        Assert-PathMatches $manifest.qaPlayerRoot $qaRoot
        Assert-PathMatches $manifest.qaBuildReport $qaReportPath
        $qa=Read-Evidence $qaReportPath
        Assert-PlayerBuild $qa 'qa' $qaRoot
        if ($qa.company -cne $qaCompany -or $qa.product -cne $qaProduct -or $qa.audioDisabled -ne $true -or
            $production.bundleVersion -cne $qa.bundleVersion -or ($production.company -ceq $qaCompany -and $production.product -ceq $qaProduct)) {
            throw 'Production and silent QA build identities are invalid.'
        }
        if ($runtimeHash -cne (Get-FileSHA256 (Join-Path $qaRoot $assemblyRelative))) { throw 'Production and QA runtime bytes differ.' }
        Assert-ResourceHashes @(Get-ResourceHashes $qaRoot) $resourceHashes
        $qaExe=Assert-ChildPath (Join-Path $qaRoot 'Tablefront.exe') $qaRoot
        if (!(Test-Path -LiteralPath $qaExe -PathType Leaf)) { throw 'The isolated QA executable is missing.' }
        # This branch is opt-in. Never use the production player or bootstrap for local QA.
        $benchmarkStarted=[DateTimeOffset]::UtcNow
        $qaProcess=Start-Process -FilePath $qaExe -WorkingDirectory $qaRoot -ArgumentList @('-batchmode','-nographics','-tablefront-benchmark','-logFile',('"'+$qaLog+'"')) -WindowStyle Hidden -PassThru
        $qaStarted=$true
        if (!$qaProcess.WaitForExit(120000)) {
            $qaProcess.Kill($true)
            $null=$qaProcess.WaitForExit(5000)
            throw "The isolated headless QA player timed out. Inspect $qaLog."
        }
        if ($qaProcess.ExitCode -ne 0) { throw "The isolated headless QA player exited with code $($qaProcess.ExitCode). Inspect $qaLog." }
        Assert-NoScriptErrors $qaLog
        $benchmarkPath=Assert-ChildPath (Join-Path $qaData 'tablefront-benchmark.json') $qaData
        $benchmark=Read-Evidence $benchmarkPath
        $measuredAt=[DateTimeOffset]::MinValue
        if (![DateTimeOffset]::TryParse([string]$benchmark.measuredAtUtc,[ref]$measuredAt) -or $measuredAt -lt $benchmarkStarted.AddSeconds(-2) -or
            $measuredAt -gt [DateTimeOffset]::UtcNow.AddMinutes(1) -or $benchmark.samples -le 0 -or $benchmark.simulationSeconds -le 20 -or
            $benchmark.maximumUnits -le 0 -or $benchmark.interruptedByPause -isnot [bool] -or $benchmark.interruptedByPause -ne $false -or
            $benchmark.measuredSeconds -lt 29 -or $benchmark.version -cne $production.bundleVersion) { throw 'The fresh QA benchmark did not demonstrate uninterrupted actual gameplay advancement.' }
        Copy-Item -LiteralPath $benchmarkPath -Destination $benchmarkCopy
    } elseif (Test-Path -LiteralPath (Join-Path $output 'qa')) { throw 'A production-only invocation unexpectedly produced a QA build.' }

    $evidence=[pscustomobject]@{
        schema=1;candidateId=$CandidateId;playerVersion=$production.bundleVersion;startedUtc=$startedUtc.ToString('o');validatedUtc=[DateTimeOffset]::UtcNow.ToString('o')
        passed=$true;scope='build-only';playableVerified=$false;productionPlayerRoot=$productionRoot;productionBuildReport=$productionReportPath
        buildManifest=$manifestPath;editorLog=$editorLog;cliLog=$cliLog;dllSHA256=$runtimeHash;policySHA256=$policyHash;publicKeySHA256=$publicKeyHash;resourceFiles=$resourceHashes
        localQaPerformed=[bool]$RunLocalQa;qaPlayerRoot=$qaRoot;qaBuildReport=$qaReportPath;qaLog=$qaLog;benchmarkReport=$benchmarkCopy;qaCompany=$qaCompany;qaProduct=$qaProduct
        verificationScope='Production build and artifact hashes only. Exact installer/player validation is a separate hosted check; this build result does not establish playable or stable readiness.'
        evidencePath=(Join-Path $reports 'player-validation.json')
    }
    if ($RunLocalQa) {
        $evidence.scope='build-and-optional-local-qa'
        $evidence.verificationScope='Headless liveness in a silent, separate QA identity with byte-matched runtime and packed Resources. Exact installer validation, visuals, input, audible mix, native FPS and human playtesting remain separate.'
    }
}
finally {
    try {
        if ($null -ne $qaProcess) {
            if (!$qaProcess.HasExited) { $qaProcess.Kill($true); $null=$qaProcess.WaitForExit(5000) }
            $qaProcess.Dispose()
        }
    }
    finally {
        # Restore the isolated clone's exact settings bytes even if the batch Editor failed.
        foreach ($path in $settingsPaths) { [IO.File]::WriteAllBytes($path,$settingsBefore[$path]) }
        if ($qaStarted) {
            # Both targets were absent before this unique QA launch. Never remove their parents.
            $verifiedQaData=Assert-ChildPath $qaData $qaCompanyRoot
            if ([IO.Path]::GetFileName($verifiedQaData) -cne $qaProduct -or $qaProduct -cnotmatch '^Candidate-[a-f0-9]{16}-[a-f0-9]{12}$') { throw 'Refusing cleanup of an unexpected QA path.' }
            if (Test-Path -LiteralPath $verifiedQaData) { Remove-Item -LiteralPath $verifiedQaData -Recurse -Force }
            if ($qaRegistry -cne ('HKCU:\Software\TablefrontReleaseQA\'+$qaProduct)) { throw 'Refusing cleanup of an unexpected QA registry key.' }
            if (Test-Path -LiteralPath $qaRegistry) { Remove-Item -LiteralPath $qaRegistry -Recurse -Force }
        }
    }
}
# Write passing evidence only after settings restoration and any owned QA cleanup succeeded.
$evidence | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $evidence.evidencePath -Encoding utf8NoBOM
return $evidence
