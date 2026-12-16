using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.Cryptography;
using System.Text;

namespace TablefrontUpdates
{
    internal static class UpdateClientTests
    {
        private static RSACryptoServiceProvider signingKey;
        private static string publicKey;
        private static string scratch;
        private static readonly byte[] installer = Encoding.UTF8.GetBytes("An offline signed installer fixture. Never executable.");
        private static readonly List<TestResult> results = new List<TestResult>();

        [DataContract]
        private sealed class TestResult
        {
            [DataMember(Name = "name")] public string Name;
            [DataMember(Name = "passed")] public bool Passed;
            [DataMember(Name = "error", EmitDefaultValue = false)] public string Error;
        }

        [DataContract]
        private sealed class TestReport
        {
            [DataMember(Name = "suite")] public string Suite = "Tablefront signed update client";
            [DataMember(Name = "completedUtc")] public string CompletedUtc = DateTime.UtcNow.ToString("o");
            [DataMember(Name = "passed")] public int Passed;
            [DataMember(Name = "failed")] public int Failed;
            [DataMember(Name = "tests")] public List<TestResult> Tests;
        }

        private static int Main(string[] args)
        {
            string reportPath = Path.GetFullPath(args.Length == 0 ? "updater-client-tests.json" : args[0]);
            scratch = Path.Combine(Path.GetDirectoryName(reportPath), "update-client-fixtures-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(scratch);
            // This ephemeral test key exists only in memory. No private signing material is written.
            signingKey = new RSACryptoServiceProvider(2048); signingKey.PersistKeyInCsp = false;
            publicKey = signingKey.ToXmlString(false);
            try
            {
                Run("valid signed envelope and exact payload bytes", delegate {
                    byte[] envelope = Envelope(Payload());
                    UpdateManifest manifest = Client().VerifyEnvelope(envelope, "preview");
                    Check(manifest.Version == "0.7.1" && manifest.Schema == 1 && manifest.Application == "tablefront" && manifest.Platform == "windows-x64", "Manifest fields changed.");
                    Check(Convert.ToBase64String(envelope) == Convert.ToBase64String(manifest.SignedEnvelope), "Signed recovery bytes changed.");
                    byte[] returned = manifest.SignedEnvelope; returned[0] = 0; envelope[0] = 0;
                    Check(manifest.SignedEnvelope[0] == (byte)'{', "Signed recovery bytes are mutable through a caller buffer.");
                });
                Run("payload tampering is rejected", delegate {
                    string payload = Payload(); byte[] good = Envelope(payload);
                    string changed = Encoding.UTF8.GetString(good).Replace(Convert.ToBase64String(Encoding.UTF8.GetBytes(payload)), Convert.ToBase64String(Encoding.UTF8.GetBytes(payload.Replace("0.7.1", "0.7.2"))));
                    Reject(delegate { Client().VerifyEnvelope(Encoding.UTF8.GetBytes(changed), "preview"); });
                });
                Run("signature from a different key is rejected", delegate {
                    using (RSACryptoServiceProvider other = new RSACryptoServiceProvider(2048)) {
                        other.PersistKeyInCsp = false;
                        Reject(delegate { new UpdateClient(other.ToXmlString(false), "preview").VerifyEnvelope(Envelope(Payload()), "preview"); });
                    }
                });
                Run("unknown channel and channel crossing are rejected", delegate {
                    Reject(delegate { new UpdateClient(publicKey, "beta"); });
                    Reject(delegate { Client().VerifyEnvelope(Envelope(Payload().Replace("preview", "beta")), "preview"); });
                    Reject(delegate { Client().VerifyEnvelope(Envelope(Payload().Replace("preview", "stable")), "preview"); });
                    Reject(delegate { Client().VerifyEnvelope(Envelope(Payload()), "stable"); });
                });
                Run("application platform schema binding", delegate {
                    RejectPayload(Payload().Replace("tablefront\"", "other\""));
                    RejectPayload(Payload().Replace("windows-x64", "linux-x64"));
                    RejectPayload(Payload().Replace("\"schema\":1", "\"schema\":2"));
                });
                Run("missing property unknown property duplicate and escaped duplicate rejected", delegate {
                    RejectPayload(Payload().Replace("\"schema\":1,", ""));
                    RejectPayload(Payload().Replace("\"schema\":1", "\"schema\":1,\"unknown\":1"));
                    RejectPayload(Payload().Replace("\"schema\":1", "\"schema\":1,\"schema\":1"));
                    RejectPayload(Payload().Replace("\"schema\":1", "\"schema\":1,\"schem\\u0061\":1"));
                    RejectPayload(Payload().Replace("\"schema\":1", "\"schema\":\"1\""));
                    RejectPayload(Payload().Replace("\"size\":" + installer.Length, "\"size\":" + installer.Length + ".0"));
                });
                Run("trailing JSON and invalid UTF8 rejected", delegate {
                    RejectPayload(Payload() + "{}");
                    byte[] payload = Encoding.UTF8.GetBytes(Payload()); payload[5] = 255;
                    Reject(delegate { Client().VerifyEnvelope(Envelope(payload), "preview"); });
                    byte[] envelope = Envelope(Payload());
                    Reject(delegate { Client().VerifyEnvelope(Encoding.UTF8.GetBytes(Encoding.UTF8.GetString(envelope) + "null"), "preview"); });
                });
                Run("feed envelope and decoded payload limits", delegate {
                    Reject(delegate { Client().VerifyEnvelope(new byte[UpdateClient.MaximumEnvelopeBytes + 1], "preview"); });
                    Reject(delegate { Client().VerifyEnvelope(Envelope(new string(' ', UpdateClient.MaximumPayloadBytes + 1)), "preview"); });
                });
                Run("numeric version comparison normalizes missing revision", delegate {
                    Check(UpdateClient.CompareVersions("0.7.1", "0.7.1.0") == 0, "Missing revision differs from zero.");
                    Check(UpdateClient.CompareVersions("0.7.1.1", "0.7.1") > 0, "Revision update missed.");
                    Check(UpdateClient.CompareVersions("0.10.0", "0.9.99") > 0, "Lexical comparison used.");
                    Check(UpdateClient.CompareVersions("1.0.0", "0.99.99.99") > 0, "Major comparison failed.");
                    foreach (string invalid in new string[] { "0.7", "v0.7.1", "0.7.1-preview.1", "0.7.1.0.1", "0.7.-1", "2147483648.0.0", "0.7.1\n" })
                        Reject(delegate { UpdateClient.CompareVersions(invalid, "0.7.1"); });
                });
                Run("installer URL pinned to exact repository and matching filename", delegate {
                    UpdateClient.ValidateInstallerUrl(Url(), "0.7.1");
                    foreach (string invalid in new string[] {
                        Url().Replace("https:", "http:"), Url().Replace("github.com", "github.com.evil.test"),
                        Url().Replace("github.com", "github.com:444"), Url() + "?token=x", Url() + "#fragment",
                        Url().Replace("life423", "other"), Url().Replace("tablefront/", "other/"),
                        Url().Replace("Tablefront-Setup-v0.7.1.exe", "Tablefront-Setup-v0.7.2.exe"),
                        Url().Replace("github.com", "someone@github.com"), Url().Replace("download/v0.7.1/", "download/../v0.7.1/") })
                        Reject(delegate { UpdateClient.ValidateInstallerUrl(invalid, "0.7.1"); });
                });
                Run("redirects require HTTPS GitHub host boundary and port 443", delegate {
                    UpdateClient.ValidateRedirect(new Uri("https://release-assets.githubusercontent.com/a?signature=x"));
                    UpdateClient.ValidateRedirect(new Uri("https://github.com/a"));
                    foreach (string invalid in new string[] {
                        "http://release-assets.githubusercontent.com/a", "https://github.com:444/a", "https://evil.test/a",
                        "https://githubusercontent.com.evil.test/a", "https://evilgithubusercontent.com/a", "https://u@github.com/a", "https://@github.com/a", "https://github.com/a#x" })
                        Reject(delegate { UpdateClient.ValidateRedirect(new Uri(invalid)); });
                });
                Run("signed size checksum and publication metadata validation", delegate {
                    RejectPayload(Payload().Replace("\"size\":" + installer.Length, "\"size\":0"));
                    RejectPayload(Payload().Replace("\"size\":" + installer.Length, "\"size\":2147483649"));
                    RejectPayload(Payload().Replace(Hash(installer), "deadbeef"));
                    RejectPayload(Payload().Replace("2026-12-16T00:00:00Z", "tomorrow"));
                    RejectPayload(Payload().Replace("2026-12-16T00:00:00Z", "2026-02-31T00:00:00Z"));
                });
                Run("fixed feed endpoint timeout and newer-only selection", delegate {
                    int calls = 0;
                    UpdateClient client = Client(delegate(Uri uri, int timeout) {
                        Check(uri.AbsoluteUri == "https://raw.githubusercontent.com/life423/tablefront/main/Updates/preview.json", "Feed endpoint changed.");
                        Check(timeout > 0 && timeout <= 8000, "Feed timeout is unbounded."); calls++;
                        return Response(Envelope(Payload()));
                    });
                    Check(client.FindUpdate("0.7.0") != null, "New release missed.");
                    Check(client.FindUpdate("0.7.1.0") == null, "Same release offered.");
                    Check(client.FindUpdate("0.7.2") == null && calls == 3, "Downgrade offered.");
                });
                Run("stable channel uses its independent fixed feed", delegate {
                    UpdateClient client = new UpdateClient(publicKey, "stable", delegate(Uri uri, int timeout) {
                        Check(uri.AbsoluteUri == "https://raw.githubusercontent.com/life423/tablefront/main/Updates/stable.json", "Stable feed changed.");
                        return Response(Envelope(Payload().Replace("\"preview\"", "\"stable\"")));
                    });
                    Check(client.FindUpdate("0.7.0").Channel == "stable", "Stable release was not found.");
                });
                Run("feed redirects and oversized chunked body are rejected", delegate {
                    Reject(delegate { Client(delegate(Uri uri, int timeout) { return new UpdateResponse(302, new MemoryStream(), 0, "https://evil.test/"); }).FindUpdate("0.7.0"); });
                    Reject(delegate { Client(delegate(Uri uri, int timeout) { return new UpdateResponse(200, new MemoryStream(new byte[UpdateClient.MaximumEnvelopeBytes + 1]), -1, null); }).FindUpdate("0.7.0"); });
                });
                Run("streamed download publishes verified file and rechecks cache", delegate {
                    UpdateClient client = Client(delegate(Uri uri, int timeout) { return Response(installer); });
                    UpdateManifest manifest = client.VerifyEnvelope(Envelope(Payload()), "preview");
                    string path = Target(); client.DownloadInstaller(manifest, path);
                    Check(client.IsVerifiedInstaller(manifest, path), "Verified cache rejected.");
                    File.WriteAllBytes(path, new byte[installer.Length]);
                    Check(!client.IsVerifiedInstaller(manifest, path), "Corrupt cache accepted.");
                    Check(!client.IsVerifiedInstaller(manifest, path + ".missing"), "Missing cache accepted.");
                    NoParts();
                });
                Run("HTTPS CDN redirect download succeeds", delegate {
                    int calls = 0;
                    UpdateClient client = Client(delegate(Uri uri, int timeout) {
                        calls++;
                        if (calls == 1) return new UpdateResponse(302, new MemoryStream(), 0, "https://release-assets.githubusercontent.com/test?signature=required");
                        Check(uri.Host == "release-assets.githubusercontent.com" && uri.Query == "?signature=required", "CDN redirect changed.");
                        return Response(installer);
                    });
                    client.DownloadInstaller(client.VerifyEnvelope(Envelope(Payload()), "preview"), Target());
                    Check(calls == 2, "Unexpected number of hops."); NoParts();
                });
                Run("HTTP redirect is rejected before next request", delegate {
                    int calls = 0;
                    UpdateClient client = Client(delegate(Uri uri, int timeout) { calls++; return new UpdateResponse(302, new MemoryStream(), 0, "http://github.com/a"); });
                    string target = Target(); Reject(delegate { client.DownloadInstaller(client.VerifyEnvelope(Envelope(Payload()), "preview"), target); });
                    Check(calls == 1 && !File.Exists(target), "An insecure redirect was followed."); NoParts();
                });
                Run("redirect count is limited to five", delegate {
                    int calls = 0;
                    UpdateClient client = Client(delegate(Uri uri, int timeout) { calls++; return new UpdateResponse(302, new MemoryStream(), 0, "https://github.com/repeat"); });
                    Reject(delegate { client.DownloadInstaller(client.VerifyEnvelope(Envelope(Payload()), "preview"), Target()); });
                    Check(calls == 6, "Redirect cap differs from five followed redirects."); NoParts();
                });
                Run("checksum mismatch removes staging and leaves no final file", delegate { FailedDownload(new byte[installer.Length], -1); });
                Run("truncated body removes staging and leaves no final file", delegate { FailedDownload(new byte[installer.Length - 1], -1); });
                Run("false Content-Length cannot bypass streamed size cap", delegate { FailedDownload(new byte[installer.Length + 1], installer.Length); });
                Run("advertised size mismatch is rejected", delegate { FailedDownload(installer, installer.Length + 1); });
                Run("interrupted stream removes staging and leaves no final file", delegate {
                    UpdateClient client = Client(delegate(Uri uri, int timeout) { return new UpdateResponse(200, new InterruptedStream(installer), -1, null); });
                    string target = Target(); Reject(delegate { client.DownloadInstaller(client.VerifyEnvelope(Envelope(Payload()), "preview"), target); });
                    Check(!File.Exists(target), "Interrupted download became final."); NoParts();
                });
                Run("existing destination is preserved and staging removed", delegate {
                    UpdateClient client = Client(delegate(Uri uri, int timeout) { return Response(installer); });
                    string path = Target(); File.WriteAllText(path, "existing");
                    Reject(delegate { client.DownloadInstaller(client.VerifyEnvelope(Envelope(Payload()), "preview"), path); });
                    Check(File.ReadAllText(path) == "existing", "Existing destination was replaced."); NoParts();
                });
                Run("unsigned deserialized manifest cannot authorize download", delegate {
                    UpdateManifest bare;
                    using (MemoryStream input = new MemoryStream(Encoding.UTF8.GetBytes(Payload())))
                        bare = (UpdateManifest)new DataContractJsonSerializer(typeof(UpdateManifest)).ReadObject(input);
                    Reject(delegate { Client().DownloadInstaller(bare, Target()); });
                    Reject(delegate { Client().IsVerifiedInstaller(bare, Target()); });
                });
                Run("installed release metadata JSON round trip", delegate {
                    InstalledRelease expected = new InstalledRelease("0.7.1.2", "preview");
                    using (MemoryStream data = new MemoryStream()) {
                        DataContractJsonSerializer serializer = new DataContractJsonSerializer(typeof(InstalledRelease));
                        serializer.WriteObject(data, expected); data.Position = 0;
                        InstalledRelease actual = (InstalledRelease)serializer.ReadObject(data);
                        Check(actual.Version == expected.Version && actual.Channel == expected.Channel, "Installed metadata changed.");
                    }
                });
            }
            finally
            {
                signingKey.Dispose();
                foreach (string path in Directory.GetFiles(scratch)) File.Delete(path);
                Directory.Delete(scratch);
            }
            TestReport report = new TestReport(); report.Tests = results;
            foreach (TestResult result in results) { if (result.Passed) report.Passed++; else report.Failed++; }
            Directory.CreateDirectory(Path.GetDirectoryName(reportPath));
            using (FileStream output = File.Create(reportPath)) new DataContractJsonSerializer(typeof(TestReport)).WriteObject(output, report);
            Console.WriteLine("Update client: " + report.Passed + " passed, " + report.Failed + " failed.");
            return report.Failed == 0 ? 0 : 1;
        }

        private static void Run(string name, Action test)
        {
            TestResult result = new TestResult(); result.Name = name;
            try { test(); result.Passed = true; Console.WriteLine("PASS " + name); }
            catch (Exception error) { result.Error = error.GetType().Name + ": " + error.Message; Console.WriteLine("FAIL " + name + ": " + result.Error); }
            results.Add(result);
        }
        private static void Check(bool condition, string message) { if (!condition) throw new Exception(message); }
        private static void Reject(Action action)
        {
            try { action(); }
            catch (InvalidDataException) { return; }
            catch (IOException) { return; }
            catch (System.Runtime.Serialization.SerializationException) { return; }
            catch (CryptographicException) { return; }
            throw new Exception("Invalid input was accepted.");
        }
        private static UpdateClient Client() { return new UpdateClient(publicKey, "preview"); }
        private static UpdateClient Client(UpdateRequest request) { return new UpdateClient(publicKey, "preview", request); }
        private static UpdateResponse Response(byte[] bytes) { return new UpdateResponse(200, new MemoryStream(bytes, false), bytes.Length, null); }
        private static string Target() { return Path.Combine(scratch, Guid.NewGuid().ToString("N") + ".exe"); }
        private static void NoParts() { Check(Directory.GetFiles(scratch, "*.part").Length == 0, "Partial download remains."); }
        private static string Url() { return "https://github.com/life423/tablefront/releases/download/v0.7.1/Tablefront-Setup-v0.7.1.exe"; }
        private static string Payload()
        {
            return "{\"schema\":1,\"application\":\"tablefront\",\"platform\":\"windows-x64\",\"channel\":\"preview\",\"version\":\"0.7.1\",\"installerUrl\":\"" + Url() + "\",\"sha256\":\"" + Hash(installer) + "\",\"size\":" + installer.Length + ",\"publishedUtc\":\"2026-12-16T00:00:00Z\"}";
        }
        private static string Hash(byte[] data) { using (SHA256 hash = SHA256.Create()) return BitConverter.ToString(hash.ComputeHash(data)).Replace("-", "").ToLowerInvariant(); }
        private static byte[] Envelope(string payload) { return Envelope(Encoding.UTF8.GetBytes(payload)); }
        private static byte[] Envelope(byte[] payload)
        {
            return Encoding.UTF8.GetBytes("{\"payload\":\"" + Convert.ToBase64String(payload) + "\",\"signature\":\"" + Convert.ToBase64String(signingKey.SignData(payload, CryptoConfig.MapNameToOID("SHA256"))) + "\"}");
        }
        private static void RejectPayload(string payload) { Reject(delegate { Client().VerifyEnvelope(Envelope(payload), "preview"); }); }
        private static void FailedDownload(byte[] body, long length)
        {
            UpdateClient client = Client(delegate(Uri uri, int timeout) { return new UpdateResponse(200, new MemoryStream(body), length, null); });
            string target = Target(); Reject(delegate { client.DownloadInstaller(client.VerifyEnvelope(Envelope(Payload()), "preview"), target); });
            Check(!File.Exists(target), "Invalid download became final."); NoParts();
        }
        private sealed class InterruptedStream : MemoryStream
        {
            private bool read;
            internal InterruptedStream(byte[] data) : base(data, false) { }
            public override int Read(byte[] buffer, int offset, int count)
            {
                if (read) throw new IOException("Simulated connection loss.");
                read = true; return base.Read(buffer, offset, Math.Min(count, 8));
            }
        }
    }
}
