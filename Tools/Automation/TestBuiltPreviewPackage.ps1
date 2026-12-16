param(
    [Parameter(Mandatory=$true)][ValidatePattern('^v[0-9.]+-preview\.[1-9][0-9]*$')][string]$ReleaseTag,
    [Parameter(Mandatory=$true)][ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')][string]$Version,
    [Parameter(Mandatory=$true)][ValidatePattern('^[a-f0-9]{64}$')][string]$InstallerSHA256,
    [Parameter(Mandatory=$true)][ValidatePattern('^[a-f0-9]{40}$')][string]$SourceCommit,
    [Parameter(Mandatory=$true)][ValidatePattern('^[a-f0-9]{64}$')][string]$SourceInputsSHA256,
    [Parameter(Mandatory=$true)][ValidatePattern('^[a-f0-9]{64}$')][string]$PayloadManifestSHA256,
    [Parameter(Mandatory=$true)][ValidateSet('gameplay','packaging')][string]$ValidationScope,
    [string]$OutputDirectory
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
# This check intentionally precedes all native commands, COM calls and installation.
# There is no local override: the production AppId belongs only on an ephemeral runner.
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or
    $env:RUNNER_OS -cne 'Windows' -or $env:GITHUB_REPOSITORY -cne 'life423/tablefront' -or
    $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or $env:GITHUB_REF -cne 'refs/heads/main' -or
    $env:GITHUB_SHA -cne $SourceCommit -or $env:GITHUB_SERVER_URL -cne 'https://github.com') {
    throw 'Exact-package installation is restricted to a main workflow_dispatch on an ephemeral GitHub-hosted Windows runner. Local execution is forbidden.'
}
if ($ReleaseTag -cnotmatch ('^v'+[regex]::Escape($Version)+'-preview\.[1-9][0-9]*$') -or
    $InstallerSHA256 -cnotmatch '^[a-f0-9]{64}$' -or $SourceCommit -cnotmatch '^[a-f0-9]{40}$' -or
    $SourceInputsSHA256 -cnotmatch '^[a-f0-9]{64}$' -or $PayloadManifestSHA256 -cnotmatch '^[a-f0-9]{64}$' -or
    $ValidationScope -cnotin @('gameplay','packaging')) { throw 'Invalid exact preview package identity.' }
if ($env:GITHUB_RUN_ID -cnotmatch '^\d+$' -or $env:GITHUB_RUN_ATTEMPT -cnotmatch '^\d+$' -or
    [string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) { throw 'Hosted run identity and temporary directory are required.' }

$repoRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
Import-Module (Join-Path $repoRoot 'Tools\ReleasePackage.psm1') -Force
$null=ConvertTo-ReleaseVersion $Version
$runnerRoot=[IO.Path]::GetFullPath($env:RUNNER_TEMP).TrimEnd('\')
function Assert-OwnedPath([string]$Path,[string]$Root) {
    $full=[IO.Path]::GetFullPath($Path)
    if (!$full.StartsWith(([IO.Path]::GetFullPath($Root).TrimEnd('\')+'\'),[StringComparison]::OrdinalIgnoreCase)) { throw 'Refusing a path outside its owned temporary directory.' }
    return $full
}
if (!$OutputDirectory) { $OutputDirectory=Join-Path $runnerRoot 'TablefrontPackageValidation' }
$outputRoot=Assert-OwnedPath $OutputDirectory $runnerRoot
if (Test-Path -LiteralPath $outputRoot) { throw 'The package evidence directory must be new for this attempt.' }
$logRoot=Join-Path $outputRoot 'logs'
$null=New-Item -ItemType Directory -Path $logRoot -Force
$assetRoot=Join-Path $runnerRoot ('TablefrontPackageAssets-'+[Guid]::NewGuid().ToString('N'))
$installRoot=Join-Path $runnerRoot ('Tablefront QA Install '+[Guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $assetRoot
$runUrl='https://github.com/life423/tablefront/actions/runs/'+$env:GITHUB_RUN_ID+'/attempts/'+$env:GITHUB_RUN_ATTEMPT
$checks=[Collections.Generic.List[object]]::new()
$failure=$null
$installationAttempted=$false
$identityOwned=$false
$cleanupPassed=$false
$benchmark=$null
$installerPath=$null
$build=$null
$manifest=@()
$registrationPath='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{6EBC15BC-6E51-4390-B9A5-8A20F5A904BA}_is1'
$enrollmentPath='HKCU:\Software\LumenWorkshop\Tablefront\{6EBC15BC-6E51-4390-B9A5-8A20F5A904BA}'
$desktopLink=Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'Tablefront.lnk'
$startMenuLink=Join-Path ([Environment]::GetFolderPath('Programs')) 'Tablefront\Tablefront.lnk'
$persistentRoot=Join-Path ([IO.Path]::GetFullPath((Join-Path $env:USERPROFILE 'AppData\LocalLow'))) 'Lumen Workshop\Tablefront'
$benchmarkPath=Join-Path $persistentRoot 'tablefront-benchmark.json'

function Record-Check([string]$Name,[scriptblock]$Body) {
    try { $detail=& $Body; $checks.Add([pscustomobject]@{name=$Name;passed=$true;detail=$detail}) }
    catch { $checks.Add([pscustomobject]@{name=$Name;passed=$false;error=$_.Exception.Message}); throw }
}
function Require([bool]$Condition,[string]$Message) { if (!$Condition) { throw $Message } }
function Read-SmallJson([string]$Path,[long]$MaximumBytes=1MB) {
    Require ((Get-Item -LiteralPath $Path).Length -le $MaximumBytes) 'Package JSON exceeds its size limit.'
    return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
}
function Get-GitHubJson([string]$Path) {
    $lines=@(& gh api --method GET $Path 2>&1)
    if ($LASTEXITCODE -ne 0) { throw ('GitHub read failed: '+($lines -join ' ')) }
    return ($lines -join "`n") | ConvertFrom-Json
}
function Invoke-IsolatedProcess([string]$Executable,[string[]]$Arguments,[int]$TimeoutSeconds,[string]$LogName) {
    $null=Assert-OwnedPath $Executable $runnerRoot
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=$Executable; $info.UseShellExecute=$false; $info.CreateNoWindow=$true
    $info.WindowStyle=[Diagnostics.ProcessWindowStyle]::Hidden
    $info.WorkingDirectory=[IO.Path]::GetDirectoryName($Executable)
    $info.RedirectStandardOutput=$true; $info.RedirectStandardError=$true
    foreach ($argument in $Arguments) { $info.ArgumentList.Add($argument) }
    foreach ($secret in @('GH_TOKEN','GITHUB_TOKEN','ACTIONS_RUNTIME_TOKEN','ACTIONS_ID_TOKEN_REQUEST_TOKEN','ACTIONS_ID_TOKEN_REQUEST_URL','ACTIONS_RUNTIME_URL','ACTIONS_RESULTS_URL')) { $null=$info.Environment.Remove($secret) }
    $process=[Diagnostics.Process]::new(); $process.StartInfo=$info
    $started=$false
    try {
        if (!$process.Start()) { throw 'Could not start the owned QA process.' }
        $started=$true
        $stdout=$process.StandardOutput.ReadToEndAsync(); $stderr=$process.StandardError.ReadToEndAsync()
        $timedOut=!$process.WaitForExit($TimeoutSeconds*1000)
        if ($timedOut) { $process.Kill($true); $process.WaitForExit() }
        [IO.File]::WriteAllText((Join-Path $logRoot ($LogName+'-stdout.log')),$stdout.GetAwaiter().GetResult())
        [IO.File]::WriteAllText((Join-Path $logRoot ($LogName+'-stderr.log')),$stderr.GetAwaiter().GetResult())
        Require (!$timedOut) "Owned QA process exceeded its $TimeoutSeconds-second limit."
        Require ($process.ExitCode -eq 0) ("Owned QA process exited "+$process.ExitCode+"; see "+$LogName+' logs.')
        return $process.ExitCode
    } finally { if ($started -and !$process.HasExited) { $process.Kill($true); $process.WaitForExit() }; $process.Dispose() }
}
function Resolve-ManifestPath([string]$RelativePath) {
    Require (![string]::IsNullOrWhiteSpace($RelativePath)) 'Payload manifest has an empty path.'
    Require ($RelativePath -cnotmatch '[\\:\x00-\x1f]' -and !$RelativePath.StartsWith('/')) 'Payload manifest paths must be relative forward-slash paths without alternate streams.'
    foreach ($segment in $RelativePath.Split('/')) {
        Require ($segment -notin @('','.','..') -and $segment -notmatch '[. ]$' -and $segment -notmatch '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)') 'Payload manifest contains an unsafe Windows path segment.'
    }
    Require ($RelativePath -notmatch '^unins\d+\.(exe|dat|msg)$') 'Installer-generated uninstall files cannot appear in the game payload manifest.'
    return Assert-OwnedPath (Join-Path $installRoot $RelativePath.Replace('/','\')) $installRoot
}
function Wait-OwnedUninstallCleanup([string]$Directory,[string]$TemporaryRoot,[string[]]$IdentityPaths,[int]$TimeoutMilliseconds=15000) {
    $ownedDirectory=Assert-OwnedPath $Directory $TemporaryRoot
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        $remainingIdentity=@($IdentityPaths|Where-Object {Test-Path -LiteralPath $_})
        if (!(Test-Path -LiteralPath $ownedDirectory) -and $remainingIdentity.Count -eq 0) { break }
        if ($clock.ElapsedMilliseconds -ge $TimeoutMilliseconds) { break }
        Start-Sleep -Milliseconds 200
    } while ($true)
    $remainingIdentity=@($IdentityPaths|Where-Object {Test-Path -LiteralPath $_})
    Require ($remainingIdentity.Count -eq 0) ('Uninstall left owned registration or shortcuts: '+($remainingIdentity -join ', '))
    $remainingFiles=@()
    if (Test-Path -LiteralPath $ownedDirectory) {
        try { $remainingFiles=@(Get-ChildItem -LiteralPath $ownedDirectory -Recurse -File -Force -ErrorAction Stop) }
        catch { if (Test-Path -LiteralPath $ownedDirectory) { throw } }
    }
    Require ($remainingFiles.Count -eq 0) ('Uninstall left owned payload files after the cleanup wait: '+(($remainingFiles|ForEach-Object FullName) -join ', '))
    return @{waitedMilliseconds=$clock.ElapsedMilliseconds;rootRemoved=(!(Test-Path -LiteralPath $ownedDirectory));remainingPayloadFiles=$remainingFiles.Count}
}

try {
    Record-Check 'Exact checkout, current main and successful source validation' {
        Require ($env:GH_TOKEN -and !$env:GITHUB_TOKEN) 'Only the hosted GH_TOKEN is expected for draft downloads; no separate credential is supplied.'
        $source=Get-ReleaseSource $repoRoot
        Require ($source.Commit -ceq $SourceCommit -and $source.Digest -ceq $SourceInputsSHA256) 'Checkout source or source-input fingerprint differs from the candidate.'
        $main=Get-GitHubJson 'repos/life423/tablefront/git/ref/heads/main'
        Require ($main.object.sha -ceq $SourceCommit) 'Main advanced before exact-package validation started.'
        $sourceChecks=Get-GitHubJson ('repos/life423/tablefront/commits/'+$SourceCommit+'/check-runs?per_page=100')
        Assert-ReleaseCI $sourceChecks.check_runs $SourceCommit
        return @{source=$source.Commit;sourceInputsSHA256=$source.Digest}
    }
    Record-Check 'Draft preview release and immutable target source' {
        # The by-tag REST endpoint only resolves published releases. Enumerate
        # authenticated draft metadata, then pin subsequent reads to its ID.
        $matchingReleases=[Collections.Generic.List[object]]::new()
        $complete=$false
        for ($page=1;$page -le 100;$page++) {
            $releasePage=@(Get-GitHubJson ('repos/life423/tablefront/releases?per_page=100&page='+$page))
            foreach ($release in $releasePage) { if ($release.tag_name -ceq $ReleaseTag) { $matchingReleases.Add($release) } }
            if ($releasePage.Count -lt 100) { $complete=$true; break }
        }
        Require ($complete -and $matchingReleases.Count -eq 1) 'Exactly one matching draft must exist in a complete release listing.'
        $releaseId=[string]$matchingReleases[0].id
        Require ($releaseId -cmatch '^[1-9][0-9]*$') 'The draft release ID is invalid.'
        $script:draft=Get-GitHubJson ('repos/life423/tablefront/releases/'+$releaseId)
        Require ([string]$draft.id -ceq $releaseId) 'The release ID changed during draft lookup.'
        Require ($draft.draft -is [bool] -and $draft.draft -and $draft.prerelease -is [bool] -and $draft.prerelease) 'Package QA accepts only a draft prerelease.'
        Require ($draft.tag_name -ceq $ReleaseTag -and $draft.target_commitish -ceq $SourceCommit) 'Draft tag/target must identify the exact candidate commit.'
        $tagRefs=@(Get-GitHubJson ('repos/life423/tablefront/git/matching-refs/tags/'+$ReleaseTag) | Where-Object ref -CEQ ('refs/tags/'+$ReleaseTag))
        if ($tagRefs.Count -eq 0) {
            return 'Draft tag creation is deferred; its exact target commit is verified.'
        }
        Require ($tagRefs.Count -eq 1) 'The exact release tag reference is ambiguous.'
        $tagObject=$tagRefs[0].object
        for ($depth=0;$tagObject.type -ceq 'tag' -and $depth -lt 8;$depth++) { $tagObject=(Get-GitHubJson ('repos/life423/tablefront/git/tags/'+$tagObject.sha)).object }
        Require ($tagObject.type -ceq 'commit' -and $tagObject.sha -ceq $SourceCommit) 'An existing release tag points to another source.'
        return $tagObject.sha
    }
    Record-Check 'Download only the three exact draft assets and verify digests' {
        $script:installerPath=Join-Path $assetRoot ('Tablefront-Setup-v'+$Version+'.exe')
        foreach ($name in @([IO.Path]::GetFileName($installerPath),'build-receipt.json','payload-manifest.json')) {
            $asset=@($draft.assets | Where-Object name -CEQ $name)
            Require ($asset.Count -eq 1 -and $asset[0].size -gt 0 -and $asset[0].size -le 2GB) ('Missing, duplicate or invalid draft asset: '+$name)
            $assetId=[string]$asset[0].id
            Require ($assetId -cmatch '^[1-9][0-9]*$') 'The draft asset ID is invalid.'
            $headers=@{Authorization=('Bearer '+$env:GH_TOKEN);Accept='application/octet-stream';'X-GitHub-Api-Version'='2022-11-28'}
            try {
                # Authorization is not preserved across the signed storage redirect.
                Invoke-WebRequest -Uri ('https://api.github.com/repos/life423/tablefront/releases/assets/'+$assetId) -Headers $headers -OutFile (Join-Path $assetRoot $name) -MaximumRedirection 5 -TimeoutSec 180 | Out-Null
            } catch { throw ('Exact draft asset download failed for '+$name+'.') }
            Require ((Get-Item -LiteralPath (Join-Path $assetRoot $name)).Length -eq $asset[0].size) 'Downloaded asset size differs from GitHub metadata.'
        }
        Require ((Get-FileHash -LiteralPath $installerPath -Algorithm SHA256).Hash.ToLowerInvariant() -ceq $InstallerSHA256) 'Exact installer SHA-256 mismatch.'
        Require ((Get-FileHash -LiteralPath (Join-Path $assetRoot 'payload-manifest.json') -Algorithm SHA256).Hash.ToLowerInvariant() -ceq $PayloadManifestSHA256) 'Payload JSON file SHA-256 mismatch.'
        return @{installerSHA256=$InstallerSHA256;manifestFileSHA256=$PayloadManifestSHA256;installerBytes=(Get-Item -LiteralPath $installerPath).Length}
    }
    Record-Check 'Build receipt and complete payload manifest bind the exact package' {
        $script:build=Read-SmallJson (Join-Path $assetRoot 'build-receipt.json')
        foreach ($pair in @(@('schema',1),@('application','tablefront'),@('version',$Version),@('channel','preview'),@('installerSHA256',$InstallerSHA256),@('sourceCommit',$SourceCommit),@('sourceInputsSHA256',$SourceInputsSHA256))) {
            Require ((Get-ReleaseField $build $pair[0]) -ceq $pair[1]) ('Build receipt mismatch: '+$pair[0])
        }
        Require ($build.installerBytes -eq (Get-Item -LiteralPath $installerPath).Length) 'Build receipt installer size mismatch.'
        Require ($build.publicKeySHA256 -ceq (Get-FileHash -LiteralPath (Join-Path $repoRoot 'Tools\Updates\PublicKey.xml') -Algorithm SHA256).Hash.ToLowerInvariant()) 'Build receipt pinned public key mismatch.'
        Require ((Get-ReleaseField $build 'declaredPlayerVersion') -is [string] -and $build.declaredPlayerVersion -cmatch '^\d+\.\d+\.\d+(\.\d+)?$') 'Build receipt must declare the built player application version.'
        $script:manifest=@(Read-SmallJson (Join-Path $assetRoot 'payload-manifest.json') 4MB)
        Require ($manifest.Count -ge 8 -and $manifest.Count -le 10000) 'Payload manifest file count is invalid.'
        $names=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $lines=[Collections.Generic.List[string]]::new()
        foreach ($entry in $manifest) {
            $null=Resolve-ManifestPath $entry.path
            Require ($names.Add($entry.path)) 'Payload manifest repeats a case-insensitive Windows path.'
            Require ($entry.bytes -is [long] -or $entry.bytes -is [int]) 'Payload size must be an integer.'
            Require ($entry.bytes -ge 0 -and $entry.sha256 -is [string] -and $entry.sha256 -cmatch '^[a-f0-9]{64}$') 'Payload size/hash is invalid.'
            $lines.Add($entry.path+"`t"+$entry.bytes+"`t"+$entry.sha256)
        }
        foreach ($required in @('StartTablefront.exe','TablefrontRuntime.exe','Tablefront.exe','UnityPlayer.dll','UnityCrashHandler64.exe','dstorage.dll','dstoragecore.dll','TablefrontUpdate.json')) { Require ($names.Contains($required)) ('Payload omits '+$required) }
        foreach ($folder in @('D3D12/','MonoBleedingEdge/','Tablefront_Data/')) { Require (@($manifest|Where-Object {$_.path.StartsWith($folder,[StringComparison]::Ordinal)}).Count -gt 0) ('Payload omits runtime folder '+$folder) }
        $canonical=$lines.ToArray(); [Array]::Sort($canonical,[StringComparer]::Ordinal)
        Require ($build.payloadManifestSHA256 -ceq (Get-ReleaseSHA256 ([Text.Encoding]::UTF8.GetBytes(($canonical -join "`n"))))) 'Canonical payload manifest differs from the build receipt.'
        return @{files=$manifest.Count;canonicalPayloadSHA256=$build.payloadManifestSHA256;playerVersion=$build.declaredPlayerVersion}
    }
    Record-Check 'Fresh hosted user has no production registration, shortcuts or benchmark' {
        foreach ($path in @($registrationPath,$enrollmentPath,$desktopLink,$startMenuLink,$installRoot,$persistentRoot)) { Require (!(Test-Path -LiteralPath $path)) ('Hosted QA identity is not fresh: '+$path) }
        foreach ($root in @('HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) { Require (!(Test-Path -LiteralPath (Join-Path $root '{6EBC15BC-6E51-4390-B9A5-8A20F5A904BA}_is1'))) 'A machine-wide Tablefront installation already exists.' }
        $script:identityOwned=$true
        return 'Fresh ephemeral Windows user; production identity does not belong to a real player.'
    }
    Record-Check 'Exact production installer installs silently without restarting or launching the game' {
        $script:installationAttempted=$true
        $null=Invoke-IsolatedProcess $installerPath @('/VERYSILENT','/SUPPRESSMSGBOXES','/SP-','/NORESTART','/NOCLOSEAPPLICATIONS','/NOFORCECLOSEAPPLICATIONS','/NORESTARTAPPLICATIONS','/RESTARTEXITCODE=3010',('/DIR='+$installRoot),('/LOG='+(Join-Path $logRoot 'install.log'))) 300 'install'
        Require (@(Get-Process -Name Tablefront -ErrorAction SilentlyContinue).Count -eq 0) 'Silent setup unexpectedly left a game process running.'
        return @{exitCode=0;installDirectory=$installRoot;nativeUiRequested=$false}
    }
    Record-Check 'Every installed payload byte matches; no unexpected payload files' {
        foreach ($entry in $manifest) {
            $path=Resolve-ManifestPath $entry.path; $item=Get-Item -LiteralPath $path
            Require (!$item.PSIsContainer -and $item.Length -eq $entry.bytes -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) ('Installed payload type/size mismatch: '+$entry.path)
            Require ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -ceq $entry.sha256) ('Installed payload hash mismatch: '+$entry.path)
        }
        foreach ($item in @(Get-ChildItem -LiteralPath $installRoot -Recurse -Force)) {
            Require (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) 'Installed payload contains a reparse point.'
            if (!$item.PSIsContainer) {
                $relative=$item.FullName.Substring($installRoot.Length+1).Replace('\','/')
                Require (@($manifest|Where-Object path -CEQ $relative).Count -eq 1 -or $relative -cmatch '^unins000\.(exe|dat|msg)$') ('Unexpected installed file: '+$relative)
            }
        }
        $metadata=Read-SmallJson (Join-Path $installRoot 'TablefrontUpdate.json') 4096
        Require ($metadata.version -ceq $Version -and $metadata.channel -ceq 'preview') 'Installed update metadata is not this preview package.'
        return @{matchingPayloadFiles=$manifest.Count;metadataVersion=$metadata.version;metadataChannel=$metadata.channel}
    }
    Record-Check 'Per-user registration, preview enrollment and protocol-1 bootstrap match' {
        $registration=Get-ItemProperty -LiteralPath $registrationPath
        $enrollment=Get-ItemProperty -LiteralPath $enrollmentPath
        Require ($registration.DisplayVersion -ceq $Version -and [IO.Path]::GetFullPath($registration.'Inno Setup: App Path').TrimEnd('\') -ieq $installRoot) 'Installed registration version/directory mismatch.'
        Require ($enrollment.UpdateChannel -ceq 'preview' -and $enrollment.BootstrapProtocol -eq 1 -and ![string]::IsNullOrWhiteSpace($enrollment.ManualInstallId)) 'Preview enrollment, bootstrap protocol or manual-install marker is invalid.'
        return @{version=$registration.DisplayVersion;channel=$enrollment.UpdateChannel;bootstrapProtocol=$enrollment.BootstrapProtocol}
    }
    Record-Check 'Desktop and Start menu shortcuts preserve launcher identity' {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;
public static class TablefrontHostedShellLink {
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")] class ShellLink {}
    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] interface IShellLinkW {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int length, IntPtr findData, uint flags);
        void GetIDList(out IntPtr list); void SetIDList(IntPtr list);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int length);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int length);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string path);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int length);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetHotkey(out short hotkey); void SetHotkey(short hotkey);
        void GetShowCmd(out int command); void SetShowCmd(int command);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int length, out int index);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string path, int index);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string path, uint reserved);
        void Resolve(IntPtr window, uint flags); void SetPath([MarshalAs(UnmanagedType.LPWStr)] string path);
    }
    [StructLayout(LayoutKind.Sequential)] struct PropertyKey { public Guid format; public uint id; }
    [StructLayout(LayoutKind.Explicit, Size=24)] struct PropVariant { [FieldOffset(0)] public ushort type; [FieldOffset(8)] public IntPtr pointer; }
    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] interface IPropertyStore {
        void GetCount(out uint count); void GetAt(uint index, out PropertyKey key);
        void GetValue(ref PropertyKey key, out PropVariant value); void SetValue(ref PropertyKey key, ref PropVariant value); void Commit();
    }
    [DllImport("ole32.dll")] static extern int PropVariantClear(ref PropVariant value);
    public static string[] Read(string filename) {
        object instance=new ShellLink();
        try {
            ((IPersistFile)instance).Load(filename, 0);
            var link=(IShellLinkW)instance;
            var path=new StringBuilder(32768); var directory=new StringBuilder(32768); var arguments=new StringBuilder(32768);
            link.GetPath(path,path.Capacity,IntPtr.Zero,4); link.GetWorkingDirectory(directory,directory.Capacity); link.GetArguments(arguments,arguments.Capacity);
            var key=new PropertyKey {format=new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"),id=5};
            PropVariant value; ((IPropertyStore)instance).GetValue(ref key,out value);
            string appId;
            ushort variantType=value.type;
            try {appId=value.type==31 ? Marshal.PtrToStringUni(value.pointer) : value.type==8 ? Marshal.PtrToStringBSTR(value.pointer) : null;} finally {PropVariantClear(ref value);}
            return new[] {path.ToString(),directory.ToString(),arguments.ToString(),appId,variantType.ToString()};
        } finally {Marshal.FinalReleaseComObject(instance);}
    }
}
'@
        $linkEvidence=@(foreach ($linkPath in @($desktopLink,$startMenuLink)) {
            Require (Test-Path -LiteralPath $linkPath -PathType Leaf) 'Expected launcher shortcut is missing.'
            $link=[TablefrontHostedShellLink]::Read($linkPath)
            $actual=@{path=$linkPath;target=$link[0];workingDirectory=$link[1];arguments=$link[2];appUserModelId=$link[3];appIdVariantType=$link[4]}
            $expected=@{target=(Join-Path $installRoot 'StartTablefront.exe');workingDirectory=$installRoot;arguments='';appUserModelId='LumenWorkshop.Tablefront'}
            Require ($link[0] -ieq $expected.target -and $link[1].TrimEnd('\') -ieq $installRoot -and [string]::IsNullOrEmpty($link[2]) -and $link[3] -ceq $expected.appUserModelId) ('Shortcut metadata mismatch. Actual: '+($actual|ConvertTo-Json -Compress)+' Expected: '+($expected|ConvertTo-Json -Compress))
            @{path=$linkPath;target=$link[0];workingDirectory=$link[1];appUserModelId=$link[3];appIdVariantType=$link[4];verificationApi='IShellLinkW/IPropertyStore'}
        })
        return $linkEvidence
    }
    Record-Check 'Actual installed player completes a fresh headless battle sample' {
        Require (!(Test-Path -LiteralPath $benchmarkPath)) 'A stale benchmark report cannot satisfy this attempt.'
        $startedUtc=[DateTime]::UtcNow
        $playerLog=Join-Path $logRoot 'player.log'
        $null=Invoke-IsolatedProcess (Join-Path $installRoot 'Tablefront.exe') @('-batchmode','-nographics','-tablefront-benchmark','-logFile',$playerLog) 150 'player'
        Require (Test-Path -LiteralPath $playerLog -PathType Leaf) 'Headless player did not produce its log.'
        $log=Get-Content -LiteralPath $playerLog -Raw
        Require ($log -notmatch '(?im)(Unhandled Exception|\b[A-Za-z][A-Za-z0-9_.]*Exception\s*:|Crash!!!|Fatal error|Failed to load (?:mono|player)|Failed to initialize player)') 'Headless player logged a runtime exception or fatal startup failure.'
        Require (Test-Path -LiteralPath $benchmarkPath -PathType Leaf) 'Actual runtime battle did not produce a completion report.'
        $script:benchmark=Read-SmallJson $benchmarkPath
        $measured=[DateTimeOffset]::MinValue
        $measuredStamp=$benchmark.measuredAtUtc
        if ($measuredStamp -is [DateTime] -or $measuredStamp -is [DateTimeOffset]) { $measuredStamp=$measuredStamp.ToUniversalTime().ToString('o') }
        Require ([DateTimeOffset]::TryParse([string]$measuredStamp,[ref]$measured) -and $measured.UtcDateTime -ge $startedUtc.AddSeconds(-2) -and $measured.UtcDateTime -le [DateTime]::UtcNow.AddMinutes(1)) 'Runtime sample timestamp is stale or invalid.'
        Require ($benchmark.version -ceq $build.declaredPlayerVersion -and $benchmark.samples -gt 0 -and $benchmark.maximumUnits -gt 0 -and $benchmark.simulationSeconds -gt 20 -and $benchmark.measuredSeconds -ge 29 -and $benchmark.interruptedByPause -is [bool] -and !$benchmark.interruptedByPause) 'Runtime battle sample did not advance correctly with the declared player version.'
        Copy-Item -LiteralPath $benchmarkPath -Destination (Join-Path $outputRoot 'benchmark.json')
        return @{playerVersion=$benchmark.version;samples=$benchmark.samples;maximumUnits=$benchmark.maximumUnits;simulationSeconds=$benchmark.simulationSeconds;headless=$true;note='Actual installed game and resource initialization; no rendered FPS, graphical input, visual quality or human playtest claim.'}
    }
} catch { $failure=$_.Exception.Message }
finally {
    try {
        Record-Check 'Owned production installation and registration are removed' {
            if ($identityOwned -and $installationAttempted) {
                $uninstaller=Join-Path $installRoot 'unins000.exe'
                if (Test-Path -LiteralPath $uninstaller -PathType Leaf) {
                    if (Test-Path -LiteralPath $registrationPath) {
                        $registered=(Get-ItemProperty -LiteralPath $registrationPath).'Inno Setup: App Path'
                        Require ([IO.Path]::GetFullPath($registered).TrimEnd('\') -ieq $installRoot) 'Refusing to uninstall a registration outside this QA directory.'
                    }
                    $null=Invoke-IsolatedProcess $uninstaller @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART',('/LOG='+(Join-Path $logRoot 'uninstall.log'))) 120 'uninstall'
                }
                # Inno's launcher can exit before its temporary uninstaller has
                # deleted unins000 and the directory. Require cleanup to finish;
                # no payload files are excused or deleted by this verifier.
                $cleanup=Wait-OwnedUninstallCleanup $installRoot $runnerRoot @($registrationPath,$enrollmentPath,$desktopLink,$startMenuLink)
            }
            $script:cleanupPassed=$true
            return @{identityWasOwned=$identityOwned;installationAttempted=$installationAttempted;cleanupPassed=$true}
        }
    } catch { if (!$failure) { $failure=$_.Exception.Message } else { $failure+='; cleanup: '+$_.Exception.Message } }
    $passed=(!$failure -and $cleanupPassed -and $null -ne $benchmark)
    if ($passed) {
        try {
            $validation=[ordered]@{schema=1;application='tablefront';version=$Version;channel='preview';installerSHA256=$InstallerSHA256;sourceInputsSHA256=$SourceInputsSHA256;sourceCommit=$SourceCommit;payloadManifestSHA256=$build.payloadManifestSHA256;payloadManifestFileSHA256=$PayloadManifestSHA256;validatedUtc=[DateTime]::UtcNow.ToString('o');scope=$ValidationScope;passed=$true;playableVerified=$true;validationMode='automated-preview';ciRunId=$env:GITHUB_RUN_ID;ciRunAttempt=$env:GITHUB_RUN_ATTEMPT;runId=$env:GITHUB_RUN_ID;runAttempt=$env:GITHUB_RUN_ATTEMPT;checks=@($checks|ForEach-Object {$runUrl+' — '+$_.name});notes='The exact draft installer, payload hashes, launcher shortcuts and actual headless runtime battle passed on an ephemeral hosted Windows user. Stable approval and human playtesting remain separate.'}
            Assert-ReleaseReceipts $build ([pscustomobject]$validation) $Version 'preview' $InstallerSHA256 (Get-Item -LiteralPath $installerPath).Length $SourceInputsSHA256 $build.publicKeySHA256
            $validation|ConvertTo-Json -Depth 8|Set-Content -LiteralPath (Join-Path $outputRoot 'validation.json') -Encoding utf8NoBOM
        } catch { $failure=$_.Exception.Message; $passed=$false; $checks.Add([pscustomobject]@{name='Final artifact-bound validation receipt';passed=$false;error=$failure}) }
    }
    $report=[ordered]@{schema=1;application='tablefront';version=$Version;channel='preview';sourceCommit=$SourceCommit;sourceInputsSHA256=$SourceInputsSHA256;installerSHA256=$InstallerSHA256;manifestFileSHA256=$PayloadManifestSHA256;runUrl=$runUrl;verifiedUtc=[DateTime]::UtcNow.ToString('o');passed=@($checks|Where-Object passed -EQ $true).Count;failed=@($checks|Where-Object passed -EQ $false).Count;success=$passed;failure=$failure;checks=$checks;limits='Hosted headless package/game verification, not visual usability, rendered performance, balance or human enjoyment.'}
    $report|ConvertTo-Json -Depth 12|Set-Content -LiteralPath (Join-Path $outputRoot 'package-checks.json') -Encoding utf8NoBOM
}
if ($failure) { throw ('Exact preview package validation failed: '+$failure) }
Write-Output ('Validated exact preview package '+$ReleaseTag+'; evidence: '+$runUrl)
