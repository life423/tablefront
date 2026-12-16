# Dot-source this file from an isolated simulation runner. No Unity process is started.
$ErrorActionPreference = 'Stop'
$TablefrontDotnetCommand = Get-Command dotnet -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (!$TablefrontDotnetCommand) { throw 'Simulation verification requires the .NET 9 SDK. Install it and make dotnet available on PATH.' }
$TablefrontDotnet = $TablefrontDotnetCommand.Source
$env:DOTNET_CLI_HOME = Join-Path $PSScriptRoot '.dotnet'
$env:DOTNET_SKIP_FIRST_TIME_EXPERIENCE = '1'
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'

$TablefrontSdkListing = @(& $TablefrontDotnet --list-sdks 2>&1)
if ($LASTEXITCODE -ne 0) { throw 'Could not enumerate installed .NET SDKs with dotnet --list-sdks.' }
$TablefrontSdkCandidates = @(
    foreach ($TablefrontSdkLine in $TablefrontSdkListing) {
        if ([string]$TablefrontSdkLine -match '^(9\.\d+\.\d+)\s+\[(.+)\]\s*$') {
            [pscustomobject]@{ Version = [version]$Matches[1]; Root = $Matches[2] }
        }
    }
)
$TablefrontSdk = $TablefrontSdkCandidates | Sort-Object Version -Descending | Select-Object -First 1
if (!$TablefrontSdk) { throw 'Simulation verification requires an installed stable .NET 9 SDK; dotnet --list-sdks reported none.' }
$TablefrontCompiler = Join-Path $TablefrontSdk.Root ($TablefrontSdk.Version.ToString() + '\Roslyn\bincore\csc.dll')
if (!(Test-Path -LiteralPath $TablefrontCompiler -PathType Leaf)) { throw "The selected .NET 9 SDK is missing its C# compiler: $TablefrontCompiler" }

$TablefrontReferencePackRoot = Join-Path (Split-Path -Parent $TablefrontSdk.Root) 'packs\Microsoft.NETCore.App.Ref'
if (!(Test-Path -LiteralPath $TablefrontReferencePackRoot -PathType Container)) { throw "The .NET 9 reference packs are missing: $TablefrontReferencePackRoot" }
$TablefrontReferencePack = Get-ChildItem -LiteralPath $TablefrontReferencePackRoot -Directory |
    Where-Object { $_.Name -match '^9\.\d+\.\d+$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'ref\net9.0') -PathType Container) } |
    Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
if (!$TablefrontReferencePack) { throw "No .NET 9 reference pack containing ref\net9.0 was found in $TablefrontReferencePackRoot" }
$TablefrontReferenceArgs = @(Get-ChildItem -LiteralPath (Join-Path $TablefrontReferencePack.FullName 'ref\net9.0') -Filter '*.dll' -File | ForEach-Object { '/reference:' + $_.FullName })
if ($TablefrontReferenceArgs.Count -eq 0) { throw "The selected .NET 9 reference pack contains no reference assemblies: $($TablefrontReferencePack.FullName)" }

if (![string]::IsNullOrWhiteSpace($env:TABLEFRONT_UNITY_EDITOR)) {
    $TablefrontUnityEditorRoot = [Environment]::ExpandEnvironmentVariables($env:TABLEFRONT_UNITY_EDITOR)
    if (Test-Path -LiteralPath $TablefrontUnityEditorRoot -PathType Leaf) { $TablefrontUnityEditorRoot = Split-Path -Parent $TablefrontUnityEditorRoot }
} else {
    $TablefrontProjectVersionPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'ProjectSettings\ProjectVersion.txt'
    $TablefrontUnityVersion = '6000.6.10f1'
    if (Test-Path -LiteralPath $TablefrontProjectVersionPath -PathType Leaf) {
        $TablefrontVersionLine = Get-Content -LiteralPath $TablefrontProjectVersionPath | Where-Object { $_ -match '^m_EditorVersion:\s*(\S+)\s*$' } | Select-Object -First 1
        if (!$TablefrontVersionLine -or $TablefrontVersionLine -notmatch '^m_EditorVersion:\s*(\S+)\s*$') { throw "Could not read m_EditorVersion from $TablefrontProjectVersionPath; set TABLEFRONT_UNITY_EDITOR to the installed Editor directory or Unity.exe." }
        $TablefrontUnityVersion = $Matches[1]
    }
    $TablefrontUnityEditorRoot = Join-Path $env:ProgramFiles ('Unity\Hub\Editor\' + $TablefrontUnityVersion + '\Editor')
}
$TablefrontEngineRoot = Join-Path $TablefrontUnityEditorRoot 'Data\Managed\UnityEngine'
$TablefrontCoreModule = Join-Path $TablefrontEngineRoot 'UnityEngine.CoreModule.dll'
$TablefrontJsonModule = Join-Path $TablefrontEngineRoot 'UnityEngine.JSONSerializeModule.dll'
foreach ($TablefrontRequiredModule in @($TablefrontCoreModule, $TablefrontJsonModule)) {
    if (!(Test-Path -LiteralPath $TablefrontRequiredModule -PathType Leaf)) { throw "Unity runtime reference assembly is missing: $TablefrontRequiredModule. Install the project's Unity Editor or set TABLEFRONT_UNITY_EDITOR to its Editor directory or Unity.exe." }
}
