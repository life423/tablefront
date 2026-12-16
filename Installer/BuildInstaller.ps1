param(
    [Parameter(Mandatory=$true)][string]$BuildDirectory,
    [Parameter(Mandatory=$true)][string]$OutputDirectory,
    [string]$CompilerPath,
    [ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')][string]$Version='0.7.1',
    [ValidateSet('preview','stable')][string]$Channel='preview',
    [string]$PlayerBuildSource
)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot '..\Tools\ReleasePackage.psm1') -Force
$repoRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$null=ConvertTo-ReleaseVersion $Version
$source=Get-ReleaseSource $repoRoot
$buildRoot=(Resolve-Path -LiteralPath $BuildDirectory).Path
$required=@('StartTablefront.exe','TablefrontRuntime.exe','Tablefront.exe','UnityPlayer.dll','UnityCrashHandler64.exe',
    'dstorage.dll','dstoragecore.dll','D3D12','MonoBleedingEdge','Tablefront_Data')
foreach($relativePath in $required) {
    if(!(Test-Path -LiteralPath (Join-Path $buildRoot $relativePath))) {
        throw "Incomplete game build: missing $relativePath. Build the Unity player and Tools/BuildLauncher.ps1 first."
    }
}
if(!$CompilerPath) {
    $command=Get-Command ISCC.exe -ErrorAction SilentlyContinue
    if($command) { $CompilerPath=$command.Source }
    else {
        $candidates=@(
            (Join-Path $env:ProgramFiles 'Inno Setup 7\ISCC.exe'),
            (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'),
            (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 7\ISCC.exe'),
            (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
        )
        $CompilerPath=$candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    }
}
if(!$CompilerPath -or !(Test-Path -LiteralPath $CompilerPath)) {
    throw 'Install Inno Setup 7 (or 6.7+) from https://jrsoftware.org/inno-setup/downloads, or pass -CompilerPath to ISCC.exe.'
}
$outputRoot=[IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Path $outputRoot -Force | Out-Null
$metadata=[ordered]@{version=$Version;channel=$Channel}
[IO.File]::WriteAllText((Join-Path $buildRoot 'TablefrontUpdate.json'),($metadata|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
$publicKeyPath=Join-Path $repoRoot 'Tools\Updates\PublicKey.xml'
$publicKey=[IO.File]::ReadAllBytes($publicKeyPath)
# Read embedded resource bytes without executing the runtime.
if([Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes((Join-Path $buildRoot 'TablefrontRuntime.exe'))).IndexOf([Text.Encoding]::ASCII.GetString($publicKey),[StringComparison]::Ordinal) -lt 0){throw 'Rebuild the launcher: its pinned update key does not match the current release key.'}
$payloadDigest=Get-ReleasePayloadDigest $buildRoot
$installer=Join-Path $outputRoot "Tablefront-Setup-v$Version.exe"
$receiptPath=$installer+'.release.json'
if(Test-Path -LiteralPath $receiptPath){Remove-Item -LiteralPath $receiptPath -Force}
& $CompilerPath "/DBuildDirectory=$buildRoot" "/DOutputDirectory=$outputRoot" "/DAppVersion=$Version" "/DUpdateChannel=$Channel" (Join-Path $PSScriptRoot 'Tablefront.iss')
if($LASTEXITCODE -ne 0) { throw "Installer compiler exited $LASTEXITCODE" }
if((Get-ReleaseSource $repoRoot).Digest -cne $source.Digest -or (Get-ReleasePayloadDigest $buildRoot) -cne $payloadDigest){throw 'Release source or payload changed while compiling; no build receipt was written.'}
$item=Get-Item -LiteralPath $installer
$receipt=[ordered]@{schema=1;application='tablefront';version=$Version;channel=$Channel;sourceCommit=$source.Commit;sourceInputsSHA256=$source.Digest;payloadManifestSHA256=$payloadDigest;publicKeySHA256=(Get-ReleaseSHA256 $publicKey);installerSHA256=(Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToLowerInvariant();installerBytes=$item.Length;createdUtc=[DateTime]::UtcNow.ToString('o');declaredPlayerBuildSource=$PlayerBuildSource}
[IO.File]::WriteAllText($receiptPath,($receipt|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Get-Item -LiteralPath $installer | Select-Object FullName,Length
Get-FileHash -LiteralPath $installer -Algorithm SHA256
Get-Item -LiteralPath $receiptPath
