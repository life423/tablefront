param([string]$BuildDirectory, [string]$ReportPath, [switch]$InstrumentBootstrapErrors, [ValidateRange(1,20)][int]$RepeatBatches = 1, [switch]$AllowVisibleWindows)
$ErrorActionPreference = 'Stop'
if (!$AllowVisibleWindows) {
    throw 'Bootstrap UI tests open waiting windows. Run on an isolated test desktop, or only when the user explicitly requests visible testing, with -AllowVisibleWindows.'
}
$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
if (!$BuildDirectory) { $BuildDirectory = Join-Path $projectRoot '..\Builds\TablefrontManeuver' }
$buildRoot = (Resolve-Path -LiteralPath $BuildDirectory).Path
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (!(Test-Path -LiteralPath $compiler)) { throw '.NET Framework 4 x64 C# compiler is required.' }
$logRoot = [IO.Path]::GetFullPath((Join-Path $projectRoot 'Logs\BootstrapQA'))
$temporaryRoot = Join-Path $logRoot ([Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temporaryRoot -Force | Out-Null
$bootstrap = Join-Path $temporaryRoot 'StartTablefront.exe'
$runtime = Join-Path $temporaryRoot 'TablefrontRuntime.snapshot.exe'
Copy-Item -LiteralPath (Join-Path $buildRoot 'StartTablefront.exe') -Destination $bootstrap
Copy-Item -LiteralPath (Join-Path $buildRoot 'TablefrontRuntime.exe') -Destination $runtime
$productionBootstrapHash = (Get-FileHash -LiteralPath $bootstrap -Algorithm SHA256).Hash.ToLowerInvariant()
$oldSource = Join-Path $temporaryRoot 'OldLauncher.cs'
$oldRuntime = Join-Path $temporaryRoot 'OldRuntime.exe'
$fakeSource = Join-Path $temporaryRoot 'InertGame.cs'
$fakeGame = Join-Path $temporaryRoot 'InertGame.exe'
$harness = Join-Path $temporaryRoot 'BootstrapIntegrationTests.exe'
$installation = Join-Path $temporaryRoot 'Portable QA Ω 桌 space'
$resultPath = if ($ReportPath) { [IO.Path]::GetFullPath($ReportPath) } else { Join-Path $projectRoot 'TestResults\updater-bootstrap-tests.json' }
$launcherSource = [IO.File]::ReadAllText((Join-Path $projectRoot 'Tools\TablefrontLauncher.cs'))
$startCall = 'StartGame(directory, args);'
if ([regex]::Matches($launcherSource, [regex]::Escape($startCall)).Count -ne 1) { throw 'Expected exactly one runtime game launch call for stale-runtime instrumentation.' }
$launcherSource = $launcherSource.Replace($startCall, 'File.WriteAllText(Path.Combine(directory, "stale-runtime-started.txt"), "The waiting old runtime must hand off before this point."); ' + $startCall)
[IO.File]::WriteAllText($oldSource, $launcherSource, [Text.UTF8Encoding]::new($false))
$gameSource = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
internal static class InertGame
{
    [StructLayout(LayoutKind.Sequential)]
    private struct StartupInfo
    {
        internal int Size;
        internal IntPtr Reserved, Desktop, Title;
        internal int X, Y, Width, Height, XChars, YChars, FillAttribute, Flags;
        internal short ShowWindow, ReservedBytes;
        internal IntPtr ReservedPointer, StandardInput, StandardOutput, StandardError;
    }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern void GetStartupInfoW(out StartupInfo info);
    private static void Main()
    {
        StartupInfo info; GetStartupInfoW(out info);
        string title = info.Title == IntPtr.Zero ? "" : Marshal.PtrToStringUni(info.Title);
        string directory = AppDomain.CurrentDomain.BaseDirectory;
        int pid = Process.GetCurrentProcess().Id;
        File.WriteAllLines(Path.Combine(directory, "game-start-" + pid + ".txt"), new string[] { pid.ToString(), title, info.Flags.ToString(), Environment.CurrentDirectory });
        while (File.Exists(Path.Combine(directory, "game-running.flag"))) Thread.Sleep(25);
    }
}
'@
[IO.File]::WriteAllText($fakeSource, $gameSource, [Text.UTF8Encoding]::new($false))
try {
    if ($InstrumentBootstrapErrors) {
        $bootstrapSource = [IO.File]::ReadAllText((Join-Path $projectRoot 'Tools\TablefrontBootstrap.cs'))
        $dialogPattern = 'MessageBox\.Show\([\s\S]*?MessageBoxIcon\.Error\);'
        if ([regex]::Matches($bootstrapSource, $dialogPattern).Count -ne 1) { throw 'Expected one bootstrap error handler for temporary diagnostic instrumentation.' }
        $bootstrapSource = [regex]::Replace($bootstrapSource, $dialogPattern, 'File.AppendAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "bootstrap-errors-" + Process.GetCurrentProcess().Id + ".log"), DateTime.UtcNow.ToString("o") + " " + error.ToString() + Environment.NewLine);')
        $diagnosticSource = Join-Path $temporaryRoot 'DiagnosticBootstrap.cs'
        [IO.File]::WriteAllText($diagnosticSource, $bootstrapSource, [Text.UTF8Encoding]::new($false))
        & $compiler /nologo /target:winexe /platform:x64 /optimize+ /reference:System.Windows.Forms.dll ('/win32icon:' + (Join-Path $projectRoot 'Assets\Branding\Tablefront.ico')) ('/out:' + $bootstrap) $diagnosticSource
        if ($LASTEXITCODE -ne 0) { throw 'The temporary diagnostic bootstrap could not compile.' }
    }
    & $compiler /nologo /target:winexe /platform:x64 /optimize+ ('/out:' + $fakeGame) $fakeSource
    if ($LASTEXITCODE -ne 0) { throw 'Inert startup-info fixture could not compile.' }
    & $compiler /nologo /target:winexe /platform:x64 /optimize+ /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.Runtime.Serialization.dll ('/resource:' + (Join-Path $PSScriptRoot 'PublicKey.xml') + ',TablefrontUpdatePublicKey') ('/out:' + $oldRuntime) $oldSource (Join-Path $PSScriptRoot 'UpdateClient.cs') (Join-Path $PSScriptRoot 'UpdateEnvironment.cs') (Join-Path $PSScriptRoot 'TablefrontUpdater.cs')
    if ($LASTEXITCODE -ne 0) { throw 'The instrumented old runtime could not compile.' }
    & $compiler /nologo /target:exe /platform:x64 /optimize+ /reference:System.Runtime.Serialization.dll ('/out:' + $harness) (Join-Path $PSScriptRoot 'BootstrapIntegrationTests.cs')
    if ($LASTEXITCODE -ne 0) { throw 'The bootstrap integration harness could not compile.' }
    & $harness $resultPath $installation $bootstrap $runtime $oldRuntime $fakeGame $RepeatBatches
    $harnessExitCode = $LASTEXITCODE
    if (Test-Path -LiteralPath $resultPath) {
        $report = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        $report | Add-Member -NotePropertyName diagnosticBootstrap -NotePropertyValue ([bool]$InstrumentBootstrapErrors)
        $report | Add-Member -NotePropertyName productionBootstrapSha256 -NotePropertyValue $productionBootstrapHash
        $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $resultPath -Encoding utf8
    }
    if ($harnessExitCode -ne 0) { throw "Bootstrap integration tests failed. See $resultPath" }
    Get-Item -LiteralPath $resultPath
}
finally {
    if (Test-Path -LiteralPath $temporaryRoot) {
        $resolvedTemporaryRoot = (Resolve-Path -LiteralPath $temporaryRoot).Path
        if (!$resolvedTemporaryRoot.StartsWith($logRoot.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Refusing cleanup outside the bootstrap QA root.' }
        Remove-Item -LiteralPath $resolvedTemporaryRoot -Recurse -Force
    }
}
