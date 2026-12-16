param()
$ErrorActionPreference = 'Stop'
$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (!(Test-Path -LiteralPath $compiler)) { throw '.NET Framework 4 x64 C# compiler is required.' }
$logRoot = [IO.Path]::GetFullPath((Join-Path $projectRoot 'Logs\UpdaterIntegration'))
$qaGuid = '{' + [Guid]::NewGuid().ToString().ToUpperInvariant() + '}'
$temporaryRoot = Join-Path $logRoot ([Guid]::NewGuid().ToString('N') + ' QA')
$resultPath = Join-Path $projectRoot 'TestResults\updater-integration-tests.json'
New-Item -ItemType Directory -Path $temporaryRoot, ([IO.Path]::GetDirectoryName($resultPath)) -Force | Out-Null
$testExecutable = Join-Path $temporaryRoot 'UpdaterIntegrationTests.exe'
$environmentSource = Join-Path $temporaryRoot 'UpdateEnvironment.QA.cs'
$installerSource = Join-Path $temporaryRoot 'FakeSetup.cs'
$installerExecutable = Join-Path $temporaryRoot 'Inert QA Setup.exe'
$gameSource = Join-Path $temporaryRoot 'FakeGame.cs'
$gameExecutable = Join-Path $temporaryRoot 'Tablefront.exe'
$fixtureRoot = Join-Path $temporaryRoot 'installs'
$productionGuid = '{6EBC15BC-6E51-4390-B9A5-8A20F5A904BA}'
$source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UpdateEnvironment.cs'))
if (!$source.Contains($productionGuid) -or !$source.Contains('EnrollmentPath')) { throw 'Expected isolated registration and enrollment paths were not found.' }
$source = $source.Replace($productionGuid, $qaGuid)
if ($source.Contains($productionGuid)) { throw 'Refusing to compile a harness containing the production registration GUID.' }
[IO.File]::WriteAllText($environmentSource, $source, [Text.UTF8Encoding]::new($false))
$fakeInstaller = @'
using System;
using System.IO;
using System.Text;
internal static class FakeSetup
{
    private static int Main(string[] args)
    {
        try { return Install(args); }
        catch (Exception error)
        {
            foreach (string argument in args)
                if (argument.StartsWith("/DIR=", StringComparison.Ordinal))
                    File.WriteAllText(Path.Combine(argument.Substring(5), "fixture-error.txt"), error.ToString());
            return 74;
        }
    }
    private static int Install(string[] args)
    {
        string directory = null, log = null;
        foreach (string argument in args)
        {
            if (argument.StartsWith("/DIR=", StringComparison.Ordinal)) directory = argument.Substring(5);
            if (argument.StartsWith("/LOG=", StringComparison.Ordinal)) log = argument.Substring(5);
        }
        if (directory == null || log == null || !Directory.Exists(directory)) return 71;
        string[] required = { "/AUTOUPDATE=1", "/VERYSILENT", "/SUPPRESSMSGBOXES", "/SP-", "/NORESTART", "/NOCLOSEAPPLICATIONS", "/NOFORCECLOSEAPPLICATIONS", "/NORESTARTAPPLICATIONS", "/RESTARTEXITCODE=3010" };
        if (args.Length != required.Length + 2) return 72;
        foreach (string argument in required) if (Array.IndexOf(args, argument) < 0) return 73;
        File.WriteAllLines(Path.Combine(directory, "installer-arguments.txt"), args);
        File.WriteAllText(Path.Combine(directory, "installer-working-directory.txt"), Environment.CurrentDirectory);
        string counter = Path.Combine(directory, "install-count.txt");
        int count = File.Exists(counter) ? int.Parse(File.ReadAllText(counter)) : 0;
        File.WriteAllText(counter, (count + 1).ToString());
        File.WriteAllText(Path.Combine(directory, "TablefrontUpdate.json"), "{\"version\":\"0.7.2\",\"channel\":\"preview\"}", new UTF8Encoding(false));
        File.WriteAllText(log, "Inert QA installer fixture only.");
        string failure = Path.Combine(directory, "fail-once.flag");
        if (File.Exists(failure)) { File.Delete(failure); return 123; }
        return 0;
    }
}
'@
$fakeGame = @'
using System;
using System.IO;
using System.Threading;
internal static class FakeGame
{
    private static void Main()
    {
        string directory = AppDomain.CurrentDomain.BaseDirectory;
        File.WriteAllText(Path.Combine(directory, "game-started.flag"), "Inert QA game fixture only.");
        while (File.Exists(Path.Combine(directory, "game-running.flag"))) Thread.Sleep(25);
    }
}
'@
[IO.File]::WriteAllText($installerSource, $fakeInstaller, [Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText($gameSource, $fakeGame, [Text.UTF8Encoding]::new($false))
try {
    & $compiler /nologo /target:exe /platform:x64 /optimize+ ('/out:' + $installerExecutable) $installerSource
    if ($LASTEXITCODE -ne 0) { throw 'Inert QA installer fixture could not compile.' }
    & $compiler /nologo /target:winexe /platform:x64 /optimize+ ('/out:' + $gameExecutable) $gameSource
    if ($LASTEXITCODE -ne 0) { throw 'Inert QA game fixture could not compile.' }
    & $compiler /nologo /target:exe /platform:x64 /optimize+ /reference:System.dll /reference:System.Runtime.Serialization.dll ('/resource:' + (Join-Path $PSScriptRoot 'PublicKey.xml') + ',TablefrontUpdatePublicKey') ('/out:' + $testExecutable) (Join-Path $PSScriptRoot 'UpdateClient.cs') $environmentSource (Join-Path $PSScriptRoot 'TablefrontUpdater.cs') (Join-Path $PSScriptRoot 'UpdaterIntegrationTests.cs')
    if ($LASTEXITCODE -ne 0) { throw 'Updater integration harness could not compile.' }
    & $testExecutable $resultPath $fixtureRoot $installerExecutable $gameExecutable $qaGuid
    if ($LASTEXITCODE -ne 0) { throw "Updater integration tests failed. See $resultPath" }
    Get-Item -LiteralPath $resultPath
}
finally {
    # Resolve and bound the exact generated path before recursive cleanup; never touch an installed game.
    if (Test-Path -LiteralPath $temporaryRoot) {
        $resolvedTemporaryRoot = (Resolve-Path -LiteralPath $temporaryRoot).Path
        if (!$resolvedTemporaryRoot.StartsWith($logRoot.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Refusing cleanup outside the QA log root.' }
        Remove-Item -LiteralPath $resolvedTemporaryRoot -Recurse -Force
    }
}
