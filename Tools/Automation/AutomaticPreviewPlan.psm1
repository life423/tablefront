#requires -Version 7.0
Set-StrictMode -Version Latest
function Assert-AutomaticPreviewConfig($Config) {
    if ($Config.schema -ne 1 -or $Config.repository -cne 'life423/tablefront' -or $Config.branch -cne 'main' -or $Config.channel -cne 'preview') {
        throw 'Automatic publication is restricted to life423/tablefront main previews. Stable requires human playtesting.'
    }
    foreach ($name in @('workingRoot','privateKeyPath','unityCliPath','compilerPath')) {
        if (![IO.Path]::IsPathFullyQualified([string]$Config.$name)) { throw "Configuration needs an absolute $name." }
    }
}
function Get-NextPreviewVersion([string]$CurrentVersion,[string[]]$ReservedVersions=@()) {
    if ($CurrentVersion -cnotmatch '^\d+\.\d+\.\d+(\.\d+)?$') { throw 'A three- or four-part numeric preview version is required.' }
    $version=[version]$CurrentVersion
    foreach ($reserved in $ReservedVersions) {
        if ($reserved -cnotmatch '^\d+\.\d+\.\d+(\.\d+)?$') { throw 'A reserved candidate has an invalid numeric preview version.' }
        $candidate=[version]$reserved
        $left=[version]::new($candidate.Major,$candidate.Minor,$candidate.Build,[Math]::Max(0,$candidate.Revision))
        $right=[version]::new($version.Major,$version.Minor,$version.Build,[Math]::Max(0,$version.Revision))
        if ($left -gt $right) { $version=$candidate }
    }
    if ($version.Revision -ge 0) {
        if ($version.Revision -eq [int]::MaxValue) { throw 'Preview revision version overflow.' }
        return "$($version.Major).$($version.Minor).$($version.Build).$($version.Revision+1)"
    }
    if ($version.Build -eq [int]::MaxValue) { throw 'Preview patch version overflow.' }
    return "$($version.Major).$($version.Minor).$($version.Build+1)"
}
function Get-AutomaticPreviewDecision([bool]$Ready,[string]$ChangeKind,[string]$SourceCommit,[string]$BlockedCommit,[switch]$RetryFailed,[switch]$VerifyPipelineOnly) {
    if (!$Ready) { return 'WaitForChecks' }
    if ($SourceCommit -cnotmatch '^[a-f0-9]{40}$') { throw 'A canonical candidate commit is required.' }
    if ($ChangeKind -cnotin @('None','Gameplay','Packaging')) { throw 'Unknown preview change classification.' }
    if ($BlockedCommit -ceq $SourceCommit -and !$RetryFailed) { return 'Blocked' }
    if ($ChangeKind -ceq 'None' -and !$VerifyPipelineOnly) { return 'NoShippingChanges' }
    return 'ValidatePackage'
}
function Get-AutomaticPreviewPendingAction($Pending,[string]$CurrentCommit,[switch]$RetryFailed) {
    if ($null -eq $Pending) { return 'None' }
    if ($CurrentCommit -cnotmatch '^[a-f0-9]{40}$' -or $Pending.sourceCommit -cnotmatch '^[a-f0-9]{40}$' -or
        $Pending.stage -cnotin @('Building','Built','Draft','Validating','Validated','Publishing','Published','FeedPublishing')) { throw 'Invalid pending preview state.' }
    $public=($Pending.stage -cin @('Publishing','Published','FeedPublishing')) -or ($Pending.Contains('publicationStarted') -and $Pending.publicationStarted -eq $true)
    if ($Pending.sourceCommit -cne $CurrentCommit) { if ($public) { return 'ReconcilePublic' }; return 'Abandon' }
    if ($Pending.Contains('manualReconciliationRequired') -and $Pending.manualReconciliationRequired -eq $true -and !$RetryFailed) { return 'Blocked' }
    if ($Pending.stage -ceq 'Building') { if ($RetryFailed) { return 'RestartBuild' }; return 'Blocked' }
    return 'Resume'
}
function Test-AutomaticPreviewFeedMatch($Feed,[string]$Version,[string]$ReleaseTag,[string]$InstallerSHA256,[long]$InstallerBytes) {
    if ($null -eq $Feed) { return $false }
    return $Feed.schema -eq 1 -and $Feed.application -ceq 'tablefront' -and $Feed.platform -ceq 'windows-x64' -and
        $Feed.channel -ceq 'preview' -and $Feed.version -ceq $Version -and $Feed.sha256 -ceq $InstallerSHA256 -and
        $Feed.size -eq $InstallerBytes -and $Feed.installerUrl -ceq "https://github.com/life423/tablefront/releases/download/$ReleaseTag/Tablefront-Setup-v$Version.exe"
}
function Get-AutomaticPreviewPayloadManifest([Parameter(Mandatory)][string]$BuildRoot) {
    $root=(Get-Item -LiteralPath $BuildRoot).FullName.TrimEnd([IO.Path]::DirectorySeparatorChar)
    $files=@('StartTablefront.exe','TablefrontRuntime.exe','Tablefront.exe','UnityPlayer.dll','UnityCrashHandler64.exe','dstorage.dll','dstoragecore.dll','TablefrontUpdate.json')
    foreach ($folder in @('D3D12','MonoBleedingEdge','Tablefront_Data')) {
        $files+=@(Get-ChildItem -LiteralPath (Join-Path $root $folder) -File -Recurse -ErrorAction Stop |
            Where-Object { $_.Extension -notin @('.pdb','.mdb') } | ForEach-Object { [IO.Path]::GetRelativePath($root,$_.FullName) })
    }
    $manifest=@($files | ForEach-Object {
        $file=Get-Item -LiteralPath (Join-Path $root $_) -ErrorAction Stop
        if ($file.PSIsContainer) { throw 'A required package payload file is a directory.' }
        [pscustomobject]@{path=$_.Replace('\','/');bytes=$file.Length;sha256=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()}
    })
    $paths=[string[]]@($manifest | ForEach-Object path)
    [Array]::Sort($paths,[StringComparer]::Ordinal)
    foreach ($path in $paths) { $manifest | Where-Object { $_.path -ceq $path } }
}
Export-ModuleMember -Function Assert-AutomaticPreviewConfig,Get-NextPreviewVersion,Get-AutomaticPreviewDecision,Get-AutomaticPreviewPendingAction,Test-AutomaticPreviewFeedMatch,Get-AutomaticPreviewPayloadManifest
