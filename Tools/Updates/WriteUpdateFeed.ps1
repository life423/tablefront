param(
    [Parameter(Mandatory=$true)][string]$InstallerPath,
    [Parameter(Mandatory=$true)][ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')][string]$Version,
    [Parameter(Mandatory=$true)][ValidateSet('preview','stable')][string]$Channel,
    [Parameter(Mandatory=$true)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]*$')][string]$ReleaseTag,
    [string]$PrivateKeyPath=(Join-Path $env:LOCALAPPDATA 'Codex\Signing\Tablefront-Updates\private-key.xml')
)
$ErrorActionPreference='Stop'
$repoRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$installer=Get-Item -LiteralPath $InstallerPath
$expectedName="Tablefront-Setup-v$Version.exe"
if($installer.Name -cne $expectedName){throw "Expected $expectedName"}
if($installer.Length -le 0 -or $installer.Length -gt 2GB){throw 'Installer size is outside the update limit.'}
$hash=(Get-FileHash -LiteralPath $installer.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
$releaseJson=gh release view $ReleaseTag --repo life423/tablefront --json isPrerelease,isDraft,assets
if($LASTEXITCODE -ne 0){throw 'Publish the release and installer asset before writing its update feed.'}
$release=$releaseJson|ConvertFrom-Json
if($release.isDraft -or ($Channel -eq 'preview') -ne [bool]$release.isPrerelease){throw 'Release status does not match the requested update channel.'}
$asset=@($release.assets|Where-Object name -CEQ $expectedName)
if($asset.Count -ne 1 -or $asset[0].size -ne $installer.Length -or $asset[0].digest -cne ('sha256:'+$hash)){throw 'GitHub installer digest/size does not match the local artifact.'}
$installerUrl="https://github.com/life423/tablefront/releases/download/$ReleaseTag/$expectedName"
if($asset[0].url -cne $installerUrl){throw 'Unexpected GitHub asset URL.'}
$rsa=[Security.Cryptography.RSACryptoServiceProvider]::new()
$rsa.PersistKeyInCsp=$false
function NormalizeUpdateVersion([string]$Value) {
    $numeric=[version]$Value
    return [version]::new($numeric.Major,$numeric.Minor,$numeric.Build,[Math]::Max(0,$numeric.Revision))
}
try {
    $rsa.FromXmlString([IO.File]::ReadAllText((Resolve-Path -LiteralPath $PrivateKeyPath).Path))
    if($rsa.PublicOnly -or $rsa.ToXmlString($false) -cne [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'PublicKey.xml'))){throw 'The signing key does not match the public key pinned in the launcher.'}
    $feedDirectory=Join-Path $repoRoot 'Updates'
    New-Item -ItemType Directory -Path $feedDirectory -Force|Out-Null
    $feedPath=Join-Path $feedDirectory ($Channel+'.json')
    if(Test-Path -LiteralPath $feedPath){
        $oldEnvelope=Get-Content -LiteralPath $feedPath -Raw|ConvertFrom-Json
        $oldBytes=[Convert]::FromBase64String($oldEnvelope.payload)
        if(-not $rsa.VerifyData($oldBytes,[Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256'),[Convert]::FromBase64String($oldEnvelope.signature))){throw 'Existing channel feed has an invalid signature.'}
        $old=[Text.Encoding]::UTF8.GetString($oldBytes)|ConvertFrom-Json
        $comparison=(NormalizeUpdateVersion $old.version).CompareTo((NormalizeUpdateVersion $Version))
        if($comparison -gt 0 -or ($comparison -eq 0 -and $old.sha256 -cne $hash)){throw 'Increase the numeric release version for every changed installer; feeds may not downgrade or replace a published version.'}
    }
    $payload=[ordered]@{schema=1;application='tablefront';platform='windows-x64';channel=$Channel;version=$Version;installerUrl=$installerUrl;sha256=$hash;size=$installer.Length;publishedUtc=[DateTime]::UtcNow.ToString('o')}
    $bytes=[Text.Encoding]::UTF8.GetBytes(($payload|ConvertTo-Json -Compress))
    $signature=$rsa.SignData($bytes,[Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256'))
    $envelope=[ordered]@{payload=[Convert]::ToBase64String($bytes);signature=[Convert]::ToBase64String($signature)}
    [IO.File]::WriteAllText($feedPath,($envelope|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
    [pscustomobject]@{Channel=$Channel;Version=$Version;Feed=$feedPath;InstallerSHA256=$hash;SignatureVerified=$rsa.VerifyData($bytes,[Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256'),$signature)}
} finally {$rsa.Dispose()}
