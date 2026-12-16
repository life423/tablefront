using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading;

internal static class BootstrapIntegrationTests
{
    private static readonly List<Result> results = new List<Result>();
    private static readonly List<LaunchObservation> launches = new List<LaunchObservation>();
    private static string directory, fixtureRoot, cache, pointer, installedRuntime, gamePath, bootstrapPath, oldRuntime, currentRuntime;
    private static string currentName, oldName, oldCachedPath;
    private static bool cleanupPassed;
    private static int repeatedBatches = 1;

    [DataContract]
    private sealed class Result
    {
        [DataMember(Name = "name")] public string Name;
        [DataMember(Name = "passed")] public bool Passed;
        [DataMember(Name = "error", EmitDefaultValue = false)] public string Error;
    }
    [DataContract]
    private sealed class Report
    {
        [DataMember(Name = "suite")] public string Suite = "Tablefront isolated bootstrap and cached runtime handoff";
        [DataMember(Name = "completedUtc")] public string CompletedUtc = DateTime.UtcNow.ToString("o");
        [DataMember(Name = "passed")] public int Passed;
        [DataMember(Name = "failed")] public int Failed;
        [DataMember(Name = "bootstrapSha256")] public string BootstrapSha256;
        [DataMember(Name = "runtimeSha256")] public string RuntimeSha256;
        [DataMember(Name = "oldInstrumentedRuntimeSha256")] public string OldRuntimeSha256;
        [DataMember(Name = "bootstrapErrors", EmitDefaultValue = false)] public string BootstrapErrors;
        [DataMember(Name = "tests")] public List<Result> Tests;
        [DataMember(Name = "launches")] public List<LaunchObservation> Launches = launches;
    }

    [DataContract]
    private sealed class LaunchObservation : IDisposable
    {
        [DataMember(Name = "stage")] public string Stage;
        [DataMember(Name = "pid")] public int Pid;
        [DataMember(Name = "startCallMilliseconds")] public long StartCallMilliseconds;
        [DataMember(Name = "observedAfterMilliseconds")] public long ObservedAfterMilliseconds;
        [DataMember(Name = "exitedWithin15Seconds")] public bool Exited;
        [DataMember(Name = "exitCode", EmitDefaultValue = false)] public int? ExitCode;
        [DataMember(Name = "processDurationMilliseconds", EmitDefaultValue = false)] public long? ProcessDurationMilliseconds;
        [DataMember(Name = "mainWindowTitle", EmitDefaultValue = false)] public string MainWindowTitle;
        [DataMember(Name = "responding", EmitDefaultValue = false)] public bool? Responding;
        [DataMember(Name = "cpuMilliseconds", EmitDefaultValue = false)] public long? CpuMilliseconds;
        [DataMember(Name = "diagnosticError", EmitDefaultValue = false)] public string DiagnosticError;
        internal Process Process;
        internal readonly Stopwatch Clock = Stopwatch.StartNew();
        public void Dispose() { if (Process != null) Process.Dispose(); }
    }

    private static int Main(string[] args)
    {
        if (args.Length < 6 || args.Length > 7) { Console.Error.WriteLine("Expected report, isolated install, bootstrap, current runtime, old runtime, inert game and optional repeat batches."); return 2; }
        if (args.Length == 7) repeatedBatches = int.Parse(args[6]);
        Check(repeatedBatches >= 1 && repeatedBatches <= 20, "Diagnostic repeat batch count is out of range.");
        string reportPath = Path.GetFullPath(args[0]); directory = Path.GetFullPath(args[1]);
        fixtureRoot = Path.GetFullPath(Path.GetDirectoryName(System.Reflection.Assembly.GetExecutingAssembly().Location)).TrimEnd('\\') + "\\";
        string bootstrap = Path.GetFullPath(args[2]); currentRuntime = Path.GetFullPath(args[3]); oldRuntime = Path.GetFullPath(args[4]);
        string fakeGame = Path.GetFullPath(args[5]);
        Check(directory.StartsWith(fixtureRoot, StringComparison.OrdinalIgnoreCase) && !Directory.Exists(directory), "Refusing to create an existing fixture or a path outside the isolated harness directory.");
        Directory.CreateDirectory(directory);
        bootstrapPath = Path.Combine(directory, "StartTablefront.exe"); installedRuntime = Path.Combine(directory, "TablefrontRuntime.exe");
        gamePath = Path.Combine(directory, "Tablefront.exe");
        File.Copy(bootstrap, bootstrapPath); File.Copy(currentRuntime, installedRuntime); File.Copy(fakeGame, gamePath);
        File.WriteAllText(Path.Combine(directory, "TablefrontUpdate.json"), "{\"version\":\"0.7.1\",\"channel\":\"preview\"}", new UTF8Encoding(false));
        string key = Digest(Encoding.UTF8.GetBytes(directory.TrimEnd('\\').ToUpperInvariant()));
        cache = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tablefront", "Updates", key);
        Check(!Directory.Exists(cache), "A new QA path unexpectedly already has a runtime cache.");
        pointer = Path.Combine(cache, "current-runtime.txt");
        currentName = "runtime-" + Digest(File.ReadAllBytes(currentRuntime)) + ".exe";
        oldName = "runtime-" + Digest(File.ReadAllBytes(oldRuntime)) + ".exe";
        oldCachedPath = Path.Combine(cache, oldName);
        Report report = new Report();
        report.BootstrapSha256 = Digest(File.ReadAllBytes(bootstrap)); report.RuntimeSha256 = Digest(File.ReadAllBytes(currentRuntime)); report.OldRuntimeSha256 = Digest(File.ReadAllBytes(oldRuntime));
        try
        {
            Run("first bootstrap caches exact runtime and starts inert game from Unicode path", delegate {
                SetGameLifetime(); LaunchBootstrap("initial");
                WaitUntil(delegate { return GameRecords().Length == 1; }, 10000, "The inert game did not start.");
                Check(File.Exists(pointer) && ReadPointer() == currentName, "The bootstrap did not atomically select the installed runtime hash.");
                Check(Digest(File.ReadAllBytes(Path.Combine(cache, currentName))) == report.RuntimeSha256, "The copied runtime differs from the build snapshot.");
                Check(ActiveGames().Count == 1, "The bootstrap did not start exactly one fixture game.");
            });
            Run("game receives explicit AppUserModelID title and startup flags", delegate {
                VerifyGameRecord(GameRecords()[0]);
            });
            Run("repeated double clicks keep a single existing game", delegate {
                for (int batch = 0; batch < repeatedBatches; batch++)
                {
                    List<LaunchObservation> repeated = new List<LaunchObservation>();
                    try
                    {
                        for (int index = 0; index < 4; index++) repeated.Add(StartBootstrap("repeated-" + (batch + 1) + "-" + (index + 1)));
                        bool completed = true;
                        foreach (LaunchObservation launch in repeated) if (!ObserveLaunch(launch)) completed = false;
                        Check(completed, "A repeated bootstrap failed or did not exit within the 15-second diagnostic window; see launches in this report.");
                        Thread.Sleep(350);
                        Check(GameRecords().Length == 1 && ActiveGames().Count == 1, "Repeated bootstrap clicks launched another game process.");
                    }
                    finally { foreach (LaunchObservation launch in repeated) launch.Dispose(); }
                }
            });
            Run("portable launch leaves no automatic update worker or pending installation", delegate {
                WaitUntil(delegate { return CacheProcesses().Count == 0; }, 5000, "A portable launch retained a runtime/update worker.");
                Check(!File.Exists(Path.Combine(cache, "updates.log")) && !File.Exists(Path.Combine(cache, "pending-update.json")), "A portable launch performed updater work.");
                Check(Directory.GetFiles(cache, "install-*").Length == 0 && Directory.GetFiles(cache, "Tablefront-Setup-*").Length == 0, "A portable launch staged an installer.");
            });
            Run("bootstrap tolerates a 200ms missing pointer while apply remains locked", delegate {
                StopGames(); WaitUntil(delegate { return CacheProcesses().Count == 0; }, 5000, "The prior launch runtime did not finish.");
                int priorGames = GameRecords().Length; SetGameLifetime();
                string hiddenPointer = pointer + ".qa-hidden";
                string mutexName = "Global\\Tablefront-" + WindowsIdentity.GetCurrent().User.Value + "-" + key + "-apply";
                using (Mutex coordination = new Mutex(false, mutexName))
                {
                    bool owned = false;
                    try
                    {
                        try { owned = coordination.WaitOne(0); } catch (AbandonedMutexException) { owned = true; }
                        Check(owned, "The isolated apply mutex was already owned.");
                        File.Move(pointer, hiddenPointer);
                        using (LaunchObservation launch = StartBootstrap("held-apply-pointer-gap"))
                        {
                            Thread.Sleep(200);
                            File.Move(hiddenPointer, pointer);
                            Check(ObserveLaunch(launch), "A temporary missing pointer caused bootstrap failure; see launch diagnostics.");
                        }
                        Check(GameRecords().Length == priorGames, "A runtime launched the game before apply unlocked.");
                    }
                    finally
                    {
                        if (File.Exists(hiddenPointer) && !File.Exists(pointer)) File.Move(hiddenPointer, pointer);
                        if (owned) coordination.ReleaseMutex();
                    }
                }
                WaitUntil(delegate { return GameRecords().Length == priorGames + 1; }, 10000, "The game did not open after the recovered pointer and apply lock became available.");
                Check(ActiveGames().Count == 1, "Pointer recovery started duplicate fixture games.");
            });
            Run("cached old runtime waits under apply lock and hands off to replaced runtime", delegate {
                StopGames(); WaitUntil(delegate { return CacheProcesses().Count == 0; }, 5000, "The prior launch runtime did not finish.");
                int priorGames = GameRecords().Length;
                File.Copy(oldRuntime, installedRuntime, true);
                File.Copy(oldRuntime, oldCachedPath);
                File.WriteAllText(pointer, oldName, Encoding.ASCII);
                SetGameLifetime();
                string marker = Path.Combine(directory, "stale-runtime-started.txt");
                string mutexName = "Global\\Tablefront-" + WindowsIdentity.GetCurrent().User.Value + "-" + key + "-apply";
                using (Mutex coordination = new Mutex(false, mutexName))
                {
                    bool owned = false;
                    try
                    {
                        try { owned = coordination.WaitOne(0); } catch (AbandonedMutexException) { owned = true; }
                        Check(owned, "The isolated apply mutex was already owned.");
                        LaunchBootstrap("held-apply-lock");
                        WaitUntil(delegate { return FindProcesses(oldCachedPath).Count == 1; }, 5000, "The bootstrap did not run its verified cached pointer while apply was locked.");
                        Thread.Sleep(250);
                        Check(GameRecords().Length == priorGames && !File.Exists(marker), "A cached runtime launched a game while apply was locked.");
                        Check(ReadPointer() == oldName, "The locked bootstrap changed the cached runtime pointer.");
                        // Installed files are writable because execution occurs only from the verified cache.
                        File.Copy(currentRuntime, installedRuntime, true);
                        Check(Digest(File.ReadAllBytes(installedRuntime)) == report.RuntimeSha256, "The installed runtime could not be replaced during its cached predecessor's wait.");
                    }
                    finally { if (owned) coordination.ReleaseMutex(); }
                }
                WaitUntil(delegate { return GameRecords().Length == priorGames + 1; }, 10000, "The new runtime did not start the game after apply unlocked.");
                Check(!File.Exists(marker), "The waiting old runtime called StartGame instead of handing off.");
                Check(ReadPointer() == currentName, "Handoff did not select the newly installed runtime hash.");
                Check(Digest(File.ReadAllBytes(Path.Combine(cache, currentName))) == report.RuntimeSha256, "Handoff cached the wrong new runtime.");
                WaitUntil(delegate { return FindProcesses(oldCachedPath).Count == 0; }, 5000, "The waiting old runtime remained alive after handoff.");
                Check(ActiveGames().Count == 1, "Handoff started duplicate fixture games.");
                foreach (string record in GameRecords()) VerifyGameRecord(record);
            });
        }
        finally
        {
            try
            {
                StopGames();
                KillOwnedFixtureProcesses();
                foreach (string errorLog in Directory.GetFiles(directory, "bootstrap-errors*.log"))
                { report.BootstrapErrors += File.ReadAllText(errorLog); }
                if (!string.IsNullOrEmpty(report.BootstrapErrors)) Console.WriteLine("BOOTSTRAP ERROR " + report.BootstrapErrors);
                string cacheRoot = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tablefront", "Updates") + "\\";
                Check(cache.StartsWith(cacheRoot, StringComparison.OrdinalIgnoreCase) && Path.GetFileName(cache) == key, "Refusing to delete an unrelated runtime cache.");
                if (Directory.Exists(cache)) Directory.Delete(cache, true);
                Check(directory.StartsWith(fixtureRoot, StringComparison.OrdinalIgnoreCase), "Refusing to delete a fixture outside the isolated harness directory.");
                if (Directory.Exists(directory)) Directory.Delete(directory, true);
                cleanupPassed = true;
            }
            catch (Exception error) { Result failure = new Result(); failure.Name = "QA process and cache cleanup"; failure.Error = error.GetType().Name + ": " + error.Message; results.Add(failure); }
        }
        Run("QA game processes installation and cache are fully removed", delegate {
            Check(cleanupPassed && !Directory.Exists(directory) && !Directory.Exists(cache), "The QA install/cache cleanup was incomplete.");
        });
        report.Tests = results;
        foreach (Result result in results) { if (result.Passed) report.Passed++; else report.Failed++; }
        Directory.CreateDirectory(Path.GetDirectoryName(reportPath));
        using (FileStream output = File.Create(reportPath)) new DataContractJsonSerializer(typeof(Report)).WriteObject(output, report);
        Console.WriteLine("Updater bootstrap: " + report.Passed + " passed, " + report.Failed + " failed.");
        return report.Failed == 0 ? 0 : 1;
    }

    private static void Run(string name, Action test)
    {
        Result result = new Result(); result.Name = name;
        try { test(); result.Passed = true; Console.WriteLine("PASS " + name); }
        catch (Exception error) { result.Error = error.GetType().Name + ": " + error.Message; Console.WriteLine("FAIL " + name + ": " + result.Error); }
        results.Add(result);
    }
    private static void Check(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
    private static void WaitUntil(Func<bool> condition, int timeout, string message)
    {
        Stopwatch clock = Stopwatch.StartNew();
        while (!condition()) { if (clock.ElapsedMilliseconds >= timeout) throw new TimeoutException(message); Thread.Sleep(25); }
    }
    private static string Digest(byte[] data) { using (SHA256 sha = SHA256.Create()) return BitConverter.ToString(sha.ComputeHash(data)).Replace("-", "").ToLowerInvariant(); }
    private static string[] GameRecords() { return Directory.GetFiles(directory, "game-start-*.txt"); }
    private static void SetGameLifetime() { File.WriteAllText(Path.Combine(directory, "game-running.flag"), "Inert fixture lifetime."); }
    private static string ReadPointer()
    {
        using (FileStream input = new FileStream(pointer, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        using (StreamReader reader = new StreamReader(input)) return reader.ReadToEnd().Trim();
    }
    private static LaunchObservation StartBootstrap(string stage)
    {
        LaunchObservation observation = new LaunchObservation(); observation.Stage = stage;
        observation.Process = Process.Start(new ProcessStartInfo(bootstrapPath) { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = directory });
        observation.StartCallMilliseconds = observation.Clock.ElapsedMilliseconds; observation.Pid = observation.Process.Id;
        launches.Add(observation); return observation;
    }
    private static bool ObserveLaunch(LaunchObservation observation)
    {
        Process process = observation.Process;
        int remaining = (int)Math.Max(0, 15000 - observation.Clock.ElapsedMilliseconds);
        observation.Exited = process.WaitForExit(remaining);
        observation.ObservedAfterMilliseconds = observation.Clock.ElapsedMilliseconds;
        try
        {
            if (observation.Exited)
            {
                observation.ExitCode = process.ExitCode;
                observation.ProcessDurationMilliseconds = (long)(process.ExitTime - process.StartTime).TotalMilliseconds;
            }
            else
            {
                process.Refresh(); observation.MainWindowTitle = process.MainWindowTitle; observation.Responding = process.Responding;
            }
            observation.CpuMilliseconds = (long)process.TotalProcessorTime.TotalMilliseconds;
        }
        catch (Exception error) { observation.DiagnosticError = error.GetType().Name + ": " + error.Message; }
        Console.WriteLine("LAUNCH " + observation.Stage + " pid=" + observation.Pid + " observedMs=" + observation.ObservedAfterMilliseconds + " processMs=" + observation.ProcessDurationMilliseconds + " exited=" + observation.Exited + " exit=" + observation.ExitCode + " title=" + observation.MainWindowTitle + " cpuMs=" + observation.CpuMilliseconds);
        return observation.Exited && observation.ExitCode == 0;
    }
    private static void LaunchBootstrap(string stage)
    {
        using (LaunchObservation launch = StartBootstrap(stage)) Check(ObserveLaunch(launch), "The stable bootstrap failed or did not exit within the 15-second diagnostic window; see launches in this report.");
    }
    private static void VerifyGameRecord(string path)
    {
        string[] lines = File.ReadAllLines(path);
        Check(lines.Length == 4 && lines[1] == "LumenWorkshop.Tablefront", "The inherited startup title differs from the explicit game AppUserModelID.");
        Check((int.Parse(lines[2]) & 0x1001) == 0x1001, "The game did not inherit STARTF_TITLEISAPPID and STARTF_USESHOWWINDOW.");
        Check(string.Equals(lines[3], directory, StringComparison.OrdinalIgnoreCase), "The game working directory differs from its Unicode install path.");
    }
    private static List<int> FindProcesses(string exactPath)
    {
        List<int> found = new List<int>();
        foreach (Process process in Process.GetProcesses())
            using (process)
            {
                try { if (!process.HasExited && string.Equals(process.MainModule.FileName, exactPath, StringComparison.OrdinalIgnoreCase)) found.Add(process.Id); }
                catch { }
            }
        return found;
    }
    private static List<int> ActiveGames() { return FindProcesses(gamePath); }
    private static List<int> CacheProcesses()
    {
        List<int> found = new List<int>();
        foreach (string path in Directory.GetFiles(cache, "runtime-*.exe")) found.AddRange(FindProcesses(path));
        return found;
    }
    private static void StopGames()
    {
        File.Delete(Path.Combine(directory, "game-running.flag"));
        WaitUntil(delegate { return ActiveGames().Count == 0; }, 5000, "The inert game did not close when its lifetime flag was removed.");
    }
    private static void KillOwnedFixtureProcesses()
    {
        foreach (Process process in Process.GetProcesses())
            using (process)
            {
                try
                {
                    string path = process.MainModule.FileName;
                    if (!string.Equals(path, gamePath, StringComparison.OrdinalIgnoreCase) && !string.Equals(path, bootstrapPath, StringComparison.OrdinalIgnoreCase) && !path.StartsWith(cache + "\\", StringComparison.OrdinalIgnoreCase)) continue;
                    int pid = process.Id; DateTime creation = process.StartTime;
                    using (Process current = Process.GetProcessById(pid))
                    {
                        // Kill only this isolated path and the same process instance we just observed.
                        if (current.StartTime != creation || !string.Equals(current.MainModule.FileName, path, StringComparison.OrdinalIgnoreCase)) continue;
                        current.Kill(); current.WaitForExit(5000);
                    }
                }
                catch (ArgumentException) { }
                catch (InvalidOperationException) { }
                catch (System.ComponentModel.Win32Exception) { }
            }
    }
}
