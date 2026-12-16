using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using Microsoft.Win32;

namespace TablefrontUpdates
{
    // Compiled only by TestUpdaterIntegration.ps1, against a fresh QA registration GUID.
    // All executable fixtures are inert locally compiled programs, never production installers.
    internal static class UpdaterIntegrationTests
    {
        private const string InstallerUrl = "https://github.com/life423/tablefront/releases/download/v0.7.2-preview.1/Tablefront-Setup-v0.7.2.exe";
        private static readonly List<Result> results = new List<Result>();
        private static readonly List<Fixture> fixtures = new List<Fixture>();
        private static string fixtureRoot, installerTemplate, gameTemplate, qaGuid, publicKey;
        private static byte[] installerBytes, envelope;
        private static RSACryptoServiceProvider signingKey;
        private static bool registryOwned;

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
            [DataMember(Name = "suite")] public string Suite = "Tablefront isolated updater worker integration";
            [DataMember(Name = "completedUtc")] public string CompletedUtc = DateTime.UtcNow.ToString("o");
            [DataMember(Name = "passed")] public int Passed;
            [DataMember(Name = "failed")] public int Failed;
            [DataMember(Name = "tests")] public List<Result> Tests;
        }

        private static int Main(string[] args)
        {
            if (args.Length != 5) { Console.Error.WriteLine("Expected report path, fixture root, fake installer, fake game and QA GUID."); return 2; }
            string reportPath = Path.GetFullPath(args[0]);
            fixtureRoot = Path.GetFullPath(args[1]); installerTemplate = Path.GetFullPath(args[2]);
            gameTemplate = Path.GetFullPath(args[3]); qaGuid = args[4];
            if (!UpdateEnvironment.RegistrationPath.Contains(qaGuid) || !UpdateEnvironment.EnrollmentPath.Contains(qaGuid))
                throw new InvalidOperationException("Refusing to test against a non-QA registry key.");
            using (RegistryKey registration = Registry.CurrentUser.OpenSubKey(UpdateEnvironment.RegistrationPath))
            using (RegistryKey enrollment = Registry.CurrentUser.OpenSubKey(UpdateEnvironment.EnrollmentPath))
                if (registration != null || enrollment != null) throw new InvalidOperationException("The fresh QA registration already exists.");
            Directory.CreateDirectory(fixtureRoot);
            signingKey = new RSACryptoServiceProvider(2048); signingKey.PersistKeyInCsp = false;
            publicKey = signingKey.ToXmlString(false);
            installerBytes = File.ReadAllBytes(installerTemplate); envelope = MakeEnvelope();
            Fixture failed = null;
            try
            {
                Run("unregistered portable copy performs no network or installation", delegate {
                    Unregister(); Fixture fixture = NewFixture("portable copy"); Transport transport = Online();
                    Check(TablefrontUpdater.Run(fixture.Directory) == 0, "Portable run did not return success.");
                    Check(transport.TotalCalls == 0 && fixture.InstallCount == 0, "Portable run started update work.");
                    Check(!System.IO.Directory.Exists(fixture.Cache), "Portable run created an updater cache.");
                });
                Run("active game defers apply and concurrent workers coalesce", delegate {
                    Fixture fixture = NewFixture("active game path with spaces"); Register(fixture); Transport transport = Online();
                    fixture.StartGame(); Worker worker = fixture.StartWorker();
                    try
                    {
                        WaitUntil(delegate { return File.Exists(fixture.CachedInstaller); }, 10000, "Verified download was not staged while the game ran.");
                        Check(!worker.Done.WaitOne(150) && fixture.InstallCount == 0 && !File.Exists(fixture.Pending), "An update applied over an active game.");
                        Stopwatch elapsed = Stopwatch.StartNew();
                        Check(TablefrontUpdater.Run(fixture.Directory) == 0, "A duplicate worker failed.");
                        Check(elapsed.ElapsedMilliseconds < 2000, "The duplicate worker waited for the running job.");
                        Check(transport.FeedCalls == 1 && transport.InstallerCalls == 1, "Workers duplicated download work.");
                    }
                    finally { fixture.StopGame(); }
                    Check(worker.Wait() == 0, "The worker failed after the game closed. " + fixture.Diagnostic);
                    Check(fixture.InstallCount == 1 && fixture.Version == "0.7.2", "The verified update was not applied exactly once.");
                    Check(!File.Exists(fixture.Pending), "The completed update retained a pending marker.");
                    fixture.VerifyInstallerInvocation();
                });
                Run("failed installer preserves signed repair record after version metadata changed", delegate {
                    failed = NewFixture("failure after config rewrite"); Register(failed); Online();
                    File.WriteAllText(Path.Combine(failed.Directory, "fail-once.flag"), "fixture");
                    Check(TablefrontUpdater.Run(failed.Directory) == 1, "The failing setup exit code was ignored.");
                    Check(failed.InstallCount == 1 && failed.Version == "0.7.2", "The failure did not reproduce an interrupted metadata-first upgrade. " + failed.Diagnostic);
                    Check(File.Exists(failed.Pending) && File.Exists(failed.CachedInstaller), "Failure discarded its repair record or verified installer.");
                    Check(Client().IsVerifiedInstaller(Client().VerifyEnvelope(File.ReadAllBytes(failed.Pending), "preview"), failed.CachedInstaller), "The retained repair artifacts are not independently verified.");
                });
                Run("pending repair works offline under operation lock even at the new version", delegate {
                    Check(failed != null && File.Exists(failed.Pending), "The prior failure fixture is unavailable."); Register(failed);
                    Transport transport = Offline(); RepairWithLock(failed);
                    Check(transport.TotalCalls == 0, "Repair fetched the network despite its verified retained installer.");
                    Check(failed.InstallCount == 2 && failed.Version == "0.7.2" && !File.Exists(failed.Pending), "Offline repair did not finish the metadata-first failed update.");
                    failed.VerifyInstallerInvocation();
                });
                Run("tampered pending signature cannot execute cached setup", delegate {
                    Fixture fixture = FailedFixture("tampered signed record");
                    byte[] bytes = File.ReadAllBytes(fixture.Pending);
                    // Keep valid JSON/base64 shape while invalidating the signature.
                    string text = Encoding.UTF8.GetString(bytes); int at = text.IndexOf("\"signature\":\"", StringComparison.Ordinal) + "\"signature\":\"".Length;
                    text = text.Substring(0, at) + (text[at] == 'A' ? 'B' : 'A') + text.Substring(at + 1);
                    File.WriteAllText(fixture.Pending, text, new UTF8Encoding(false));
                    Transport transport = Offline(); Reject(delegate { RepairWithLock(fixture); });
                    Check(transport.TotalCalls == 0 && fixture.InstallCount == 1 && File.Exists(fixture.Pending), "Tampered pending data caused execution or discarded recovery evidence.");
                });
                Run("tampered cached setup cannot execute during offline pending repair", delegate {
                    Fixture fixture = FailedFixture("tampered retained executable");
                    byte[] changed = File.ReadAllBytes(fixture.CachedInstaller); changed[changed.Length - 1] ^= 1;
                    File.WriteAllBytes(fixture.CachedInstaller, changed);
                    Transport transport = Offline(); Reject(delegate { RepairWithLock(fixture); });
                    Check(fixture.InstallCount == 1 && File.Exists(fixture.Pending), "A corrupted retained executable ran or erased the recovery marker.");
                    Check(transport.FeedCalls == 0 && transport.InstallerCalls == 1, "Repair did not reject and attempt to replace the corrupted signed asset.");
                });
                Run("tampered installer download never becomes executable or pending", delegate {
                    Fixture fixture = NewFixture("bad network asset"); Register(fixture);
                    byte[] changed = (byte[])installerBytes.Clone(); changed[changed.Length - 1] ^= 1;
                    Transport transport = new Transport(false, changed); SetTransport(transport);
                    Check(TablefrontUpdater.Run(fixture.Directory) == 1, "The worker accepted a checksum mismatch.");
                    Check(transport.InstallerCalls == 1 && fixture.InstallCount == 0 && fixture.Version == "0.7.1", "An unverified installer affected the installation.");
                    Check(!File.Exists(fixture.Pending) && !File.Exists(fixture.CachedInstaller) && System.IO.Directory.GetFiles(fixture.Cache, "*.part").Length == 0, "Invalid installer staging was retained as runnable state.");
                });
                Run("newer manual installation retires pending update without downgrading", delegate {
                    Fixture fixture = FailedFixture("newer manual install");
                    File.WriteAllText(Path.Combine(fixture.Directory, "TablefrontUpdate.json"), "{\"version\":\"0.7.3\",\"channel\":\"preview\"}", new UTF8Encoding(false));
                    Transport transport = Offline(); RepairWithLock(fixture);
                    Check(fixture.Version == "0.7.3" && fixture.InstallCount == 1 && transport.TotalCalls == 0, "Pending repair downgraded the newer manual installation.");
                    Check(!File.Exists(fixture.Pending) && !File.Exists(Path.Combine(fixture.Cache, "pending-enrollment.txt")), "Superseded pending state was not retired.");
                });
                Run("completed manual channel switch retires authentic previous-channel pending update", delegate {
                    Fixture fixture = FailedFixture("manual channel switch");
                    File.WriteAllText(Path.Combine(fixture.Directory, "TablefrontUpdate.json"), "{\"version\":\"0.7.2\",\"channel\":\"stable\"}", new UTF8Encoding(false));
                    using (RegistryKey key = Registry.CurrentUser.OpenSubKey(UpdateEnvironment.EnrollmentPath, true)) key.SetValue("UpdateChannel", "stable");
                    Transport transport = Offline(); RepairWithLock(fixture);
                    Check(UpdateEnvironment.ReadRelease(fixture.Directory).Channel == "stable" && fixture.InstallCount == 1 && transport.TotalCalls == 0, "Previous-channel recovery interfered with the completed manual switch.");
                    Check(!File.Exists(fixture.Pending) && !File.Exists(Path.Combine(fixture.Cache, "pending-enrollment.txt")), "Previous-channel pending state was not retired.");
                });
                Run("new manual installation receipt retires even a damaged pending signature", delegate {
                    Fixture fixture = FailedFixture("fresh manual receipt");
                    File.WriteAllText(fixture.Pending, "damaged signed marker", new UTF8Encoding(false));
                    using (RegistryKey key = Registry.CurrentUser.OpenSubKey(UpdateEnvironment.EnrollmentPath, true)) key.SetValue("ManualInstallId", Guid.NewGuid().ToString("N"));
                    Transport transport = Offline(); RepairWithLock(fixture);
                    Check(fixture.Version == "0.7.2" && fixture.InstallCount == 1 && transport.TotalCalls == 0, "A damaged obsolete marker interfered with a fresh manual installation.");
                    Check(!File.Exists(fixture.Pending) && !File.Exists(Path.Combine(fixture.Cache, "pending-enrollment.txt")), "The changed manual receipt did not retire damaged pending state.");
                });
                Run("registered channel mismatch defers without making a request", delegate {
                    Fixture fixture = NewFixture("wrong registered channel"); Register(fixture);
                    using (RegistryKey key = Registry.CurrentUser.OpenSubKey(UpdateEnvironment.EnrollmentPath, true)) key.SetValue("UpdateChannel", "stable");
                    Transport transport = Online();
                    Check(TablefrontUpdater.Run(fixture.Directory) == 1 && transport.TotalCalls == 0 && fixture.InstallCount == 0, "Channel mismatch was ignored.");
                });
            }
            finally
            {
                foreach (Fixture fixture in fixtures) fixture.Dispose();
                Unregister(); signingKey.Dispose();
            }
            Run("isolated registry and fixture cache cleanup", delegate {
                using (RegistryKey registration = Registry.CurrentUser.OpenSubKey(UpdateEnvironment.RegistrationPath))
                using (RegistryKey enrollment = Registry.CurrentUser.OpenSubKey(UpdateEnvironment.EnrollmentPath))
                    Check(registration == null && enrollment == null, "QA registry enrollment remains.");
                foreach (Fixture fixture in fixtures)
                    Check(!System.IO.Directory.Exists(fixture.Directory) && !System.IO.Directory.Exists(fixture.Cache), "A QA install or its cache remains.");
            });
            Report report = new Report(); report.Tests = results;
            foreach (Result result in results) { if (result.Passed) report.Passed++; else report.Failed++; }
            System.IO.Directory.CreateDirectory(Path.GetDirectoryName(reportPath));
            using (FileStream output = File.Create(reportPath)) new DataContractJsonSerializer(typeof(Report)).WriteObject(output, report);
            Console.WriteLine("Updater integration: " + report.Passed + " passed, " + report.Failed + " failed.");
            return report.Failed == 0 ? 0 : 1;
        }

        private static void Run(string name, Action test)
        {
            Result result = new Result(); result.Name = name;
            try { test(); result.Passed = true; Console.WriteLine("PASS " + name); }
            catch (Exception error) { result.Error = error.GetType().Name + ": " + error.Message; Console.WriteLine("FAIL " + name + ": " + result.Error); }
            results.Add(result);
        }
        private static void Check(bool success, string message) { if (!success) throw new InvalidOperationException(message); }
        private static void Reject(Action operation)
        {
            try { operation(); }
            catch (InvalidDataException) { return; }
            catch (IOException) { return; }
            catch (CryptographicException) { return; }
            throw new InvalidOperationException("Untrusted recovery data was accepted.");
        }
        private static void WaitUntil(Func<bool> condition, int timeout, string message)
        {
            Stopwatch clock = Stopwatch.StartNew();
            while (!condition()) { if (clock.ElapsedMilliseconds >= timeout) throw new TimeoutException(message); Thread.Sleep(25); }
        }
        private static Fixture NewFixture(string name)
        {
            Fixture fixture = new Fixture(Path.Combine(fixtureRoot, name.Substring(0, Math.Min(name.Length, 20)) + " " + Guid.NewGuid().ToString("N").Substring(0, 12)));
            fixtures.Add(fixture); return fixture;
        }
        private static Fixture FailedFixture(string name)
        {
            Fixture fixture = NewFixture(name); Register(fixture); Online();
            File.WriteAllText(Path.Combine(fixture.Directory, "fail-once.flag"), "fixture");
            Check(TablefrontUpdater.Run(fixture.Directory) == 1 && fixture.InstallCount == 1 && File.Exists(fixture.Pending), "Failed-apply fixture did not retain recovery artifacts. " + fixture.Diagnostic);
            return fixture;
        }
        private static void Register(Fixture fixture)
        {
            registryOwned = true;
            using (RegistryKey key = Registry.CurrentUser.CreateSubKey(UpdateEnvironment.RegistrationPath)) key.SetValue("Inno Setup: App Path", fixture.Directory);
            using (RegistryKey key = Registry.CurrentUser.CreateSubKey(UpdateEnvironment.EnrollmentPath))
            {
                key.SetValue("UpdateChannel", "preview"); key.SetValue("BootstrapProtocol", 1, RegistryValueKind.DWord);
                key.SetValue("ManualInstallId", fixture.ManualInstallId);
            }
        }
        private static void Unregister()
        {
            if (!registryOwned) return;
            if (!UpdateEnvironment.RegistrationPath.Contains(qaGuid) || !UpdateEnvironment.EnrollmentPath.Contains(qaGuid))
                throw new InvalidOperationException("Refusing to remove a non-QA registry key.");
            Registry.CurrentUser.DeleteSubKeyTree(UpdateEnvironment.RegistrationPath, false);
            Registry.CurrentUser.DeleteSubKeyTree(UpdateEnvironment.EnrollmentPath, false);
            registryOwned = false;
        }
        private static void RepairWithLock(Fixture fixture)
        {
            using (Mutex coordination = UpdateEnvironment.OpenMutex(fixture.Directory, "apply"))
            {
                Check(UpdateEnvironment.TryOwn(coordination, 0), "QA operation mutex is unexpectedly held.");
                try { TablefrontUpdater.RepairPending(fixture.Directory); }
                finally { coordination.ReleaseMutex(); }
            }
        }
        private static UpdateClient Client() { return new UpdateClient(publicKey, "preview"); }
        private static Transport Online() { Transport transport = new Transport(false, installerBytes); SetTransport(transport); return transport; }
        private static Transport Offline() { Transport transport = new Transport(true, installerBytes); SetTransport(transport); return transport; }
        private static void SetTransport(Transport transport)
        {
            TablefrontUpdater.CreateClient = delegate(string ignoredProductionPublicKey, string channel) { return new UpdateClient(publicKey, channel, transport.Request); };
        }
        private static string Hash(byte[] bytes) { using (SHA256 sha = SHA256.Create()) return BitConverter.ToString(sha.ComputeHash(bytes)).Replace("-", "").ToLowerInvariant(); }
        private static byte[] MakeEnvelope()
        {
            byte[] payload = Encoding.UTF8.GetBytes("{\"schema\":1,\"application\":\"tablefront\",\"platform\":\"windows-x64\",\"channel\":\"preview\",\"version\":\"0.7.2\",\"installerUrl\":\"" + InstallerUrl + "\",\"sha256\":\"" + Hash(installerBytes) + "\",\"size\":" + installerBytes.Length + ",\"publishedUtc\":\"2026-12-16T00:00:00Z\"}");
            return Encoding.UTF8.GetBytes("{\"payload\":\"" + Convert.ToBase64String(payload) + "\",\"signature\":\"" + Convert.ToBase64String(signingKey.SignData(payload, CryptoConfig.MapNameToOID("SHA256"))) + "\"}");
        }

        private sealed class Transport
        {
            private readonly bool offline;
            private readonly byte[] asset;
            internal int FeedCalls, InstallerCalls;
            internal int TotalCalls { get { return FeedCalls + InstallerCalls; } }
            internal Transport(bool offline, byte[] asset) { this.offline = offline; this.asset = asset; }
            internal UpdateResponse Request(Uri uri, int timeout)
            {
                byte[] bytes;
                if (uri.AbsoluteUri == "https://raw.githubusercontent.com/life423/tablefront/main/Updates/preview.json")
                { Interlocked.Increment(ref FeedCalls); Check(timeout > 0 && timeout <= 8000, "Unbounded feed timeout."); bytes = envelope; }
                else if (uri.AbsoluteUri == InstallerUrl)
                { Interlocked.Increment(ref InstallerCalls); Check(timeout > 0 && timeout <= 900000, "Unbounded installer timeout."); bytes = asset; }
                else throw new InvalidOperationException("Unexpected network endpoint: " + uri);
                if (offline) throw new IOException("Offline QA fixture: no network is available.");
                return new UpdateResponse(200, new MemoryStream(bytes, false), bytes.Length, null);
            }
        }
        private sealed class Worker
        {
            internal readonly ManualResetEvent Done = new ManualResetEvent(false);
            private int result;
            private Exception error;
            internal Worker(string directory)
            {
                Thread thread = new Thread(delegate() { try { result = TablefrontUpdater.Run(directory); } catch (Exception failure) { error = failure; } finally { Done.Set(); } });
                thread.IsBackground = true; thread.Start();
            }
            internal int Wait()
            {
                if (!Done.WaitOne(30000)) throw new TimeoutException("The QA updater worker did not finish.");
                if (error != null) throw new InvalidOperationException("The worker threw outside its failure boundary.", error);
                return result;
            }
        }
        private sealed class Fixture : IDisposable
        {
            internal readonly string Directory, Cache, CachedInstaller, Pending;
            internal readonly string ManualInstallId = Guid.NewGuid().ToString("N");
            private Process game;
            private Worker worker;
            internal Fixture(string directory)
            {
                Directory = Path.GetFullPath(directory);
                System.IO.Directory.CreateDirectory(Directory);
                File.Copy(gameTemplate, Path.Combine(Directory, "Tablefront.exe"));
                File.WriteAllText(Path.Combine(Directory, "TablefrontUpdate.json"), "{\"version\":\"0.7.1\",\"channel\":\"preview\"}", new UTF8Encoding(false));
                Cache = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tablefront", "Updates", UpdateEnvironment.CacheKey(Directory));
                Check(!System.IO.Directory.Exists(Cache), "A fresh QA cache unexpectedly already exists.");
                CachedInstaller = Path.Combine(Cache, "Tablefront-Setup-0.7.2-" + Hash(installerBytes).Substring(0, 16) + ".exe");
                Pending = Path.Combine(Cache, "pending-update.json");
            }
            internal int InstallCount { get { string path = Path.Combine(Directory, "install-count.txt"); return File.Exists(path) ? int.Parse(File.ReadAllText(path)) : 0; } }
            internal string Version { get { return UpdateEnvironment.ReadRelease(Directory).Version; } }
            internal string Diagnostic { get { string path = Path.Combine(Directory, "fixture-error.txt"); return File.Exists(path) ? File.ReadAllText(path) : "No fixture exception record."; } }
            internal Worker StartWorker() { worker = new Worker(Directory); return worker; }
            internal void StartGame()
            {
                File.WriteAllText(Path.Combine(Directory, "game-running.flag"), "fixture");
                game = Process.Start(new ProcessStartInfo(Path.Combine(Directory, "Tablefront.exe")) { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Directory });
                WaitUntil(delegate { return File.Exists(Path.Combine(Directory, "game-started.flag")); }, 5000, "The inert game fixture did not start.");
                Check(UpdateEnvironment.GameMayBeRunning(Directory), "The active QA process was not identified by its exact executable path.");
            }
            internal void StopGame()
            {
                if (game == null) return;
                File.Delete(Path.Combine(Directory, "game-running.flag"));
                if (!game.WaitForExit(5000)) { game.Kill(); game.WaitForExit(5000); }
                game.Dispose(); game = null;
            }
            internal void VerifyInstallerInvocation()
            {
                string[] actual = File.ReadAllLines(Path.Combine(Directory, "installer-arguments.txt"));
                string[] expected = new string[] { "/AUTOUPDATE=1", "/VERYSILENT", "/SUPPRESSMSGBOXES", "/SP-", "/NORESTART", "/NOCLOSEAPPLICATIONS", "/NOFORCECLOSEAPPLICATIONS", "/NORESTARTAPPLICATIONS", "/RESTARTEXITCODE=3010", "/DIR=" + Directory, "/LOG=" + Path.Combine(Cache, "install-0.7.2.log") };
                Check(actual.Length == expected.Length, "The installer received unexpected arguments.");
                foreach (string argument in expected) Check(Array.IndexOf(actual, argument) >= 0, "Missing or incorrectly quoted setup argument: " + argument);
                Check(string.Equals(File.ReadAllText(Path.Combine(Directory, "installer-working-directory.txt")), Cache, StringComparison.OrdinalIgnoreCase), "The installer did not run from its verified cache directory.");
            }
            public void Dispose()
            {
                StopGame(); if (worker != null) worker.Wait();
                string root = Path.GetFullPath(fixtureRoot).TrimEnd('\\') + "\\";
                Check(Directory.StartsWith(root, StringComparison.OrdinalIgnoreCase), "Refusing to remove a fixture outside its QA root.");
                string cacheRoot = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tablefront", "Updates") + "\\";
                Check(Cache.StartsWith(cacheRoot, StringComparison.OrdinalIgnoreCase) && Path.GetFileName(Cache) == UpdateEnvironment.CacheKey(Directory), "Refusing to remove an unrelated updater cache.");
                if (System.IO.Directory.Exists(Cache)) System.IO.Directory.Delete(Cache, true);
                if (System.IO.Directory.Exists(Directory)) System.IO.Directory.Delete(Directory, true);
            }
        }
    }
}
