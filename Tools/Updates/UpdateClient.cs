using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace TablefrontUpdates
{
    [DataContract]
    internal sealed class InstalledRelease
    {
        [DataMember(Name = "version", IsRequired = true)] public string Version { get; set; }
        [DataMember(Name = "channel", IsRequired = true)] public string Channel { get; set; }
        public InstalledRelease() { }
        public InstalledRelease(string version, string channel) { Version = version; Channel = channel; }
    }

    [DataContract]
    internal sealed class UpdateManifest
    {
        [DataMember(Name = "schema", IsRequired = true)] public int Schema { get; private set; }
        [DataMember(Name = "application", IsRequired = true)] public string Application { get; private set; }
        [DataMember(Name = "platform", IsRequired = true)] public string Platform { get; private set; }
        [DataMember(Name = "channel", IsRequired = true)] public string Channel { get; private set; }
        [DataMember(Name = "version", IsRequired = true)] public string Version { get; private set; }
        [DataMember(Name = "installerUrl", IsRequired = true)] public string InstallerUrl { get; private set; }
        [DataMember(Name = "sha256", IsRequired = true)] public string Sha256 { get; private set; }
        [DataMember(Name = "size", IsRequired = true)] public long Size { get; private set; }
        [DataMember(Name = "publishedUtc", IsRequired = true)] public string PublishedUtc { get; private set; }
        // A deserialized bare manifest is never sufficient authority to download or execute.
        internal bool SignatureVerified;
        private byte[] signedEnvelope;
        public byte[] SignedEnvelope { get { return signedEnvelope == null ? null : (byte[])signedEnvelope.Clone(); } }
        internal void PreserveEnvelope(byte[] envelope) { signedEnvelope = (byte[])envelope.Clone(); }
    }

    [DataContract]
    internal sealed class UpdateEnvelope
    {
        [DataMember(Name = "payload", IsRequired = true)] public string Payload { get; private set; }
        [DataMember(Name = "signature", IsRequired = true)] public string Signature { get; private set; }
    }

    // The injectable transport keeps security tests offline. It returns one HTTP hop only.
    internal delegate UpdateResponse UpdateRequest(Uri uri, int remainingMilliseconds);

    internal sealed class UpdateResponse : IDisposable
    {
        internal readonly int StatusCode;
        internal readonly long ContentLength;
        internal readonly string Location;
        internal readonly Stream Body;
        private readonly IDisposable owner;
        private readonly Timer deadline;

        internal UpdateResponse(int statusCode, Stream body, long contentLength, string location)
            : this(statusCode, body, contentLength, location, null, null) { }

        internal UpdateResponse(int statusCode, Stream body, long contentLength, string location,
            IDisposable owner, Timer deadline)
        {
            StatusCode = statusCode; Body = body; ContentLength = contentLength;
            Location = location; this.owner = owner; this.deadline = deadline;
        }

        public void Dispose()
        {
            try { if (Body != null) Body.Dispose(); }
            finally
            {
                try { if (owner != null) owner.Dispose(); }
                finally { if (deadline != null) deadline.Dispose(); }
            }
        }
    }

    internal sealed class UpdateClient
    {
        internal const int MaximumEnvelopeBytes = 128 * 1024;
        internal const int MaximumPayloadBytes = 32 * 1024;
        internal const long MaximumInstallerBytes = 2L * 1024 * 1024 * 1024;
        internal const int FeedTimeoutMilliseconds = 8000;
        internal const int InstallerTimeoutMilliseconds = 15 * 60 * 1000;
        private const int MaximumRedirects = 5;
        private static readonly Regex VersionPattern = new Regex(@"\A[0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?\z", RegexOptions.CultureInvariant);
        private static readonly Regex HashPattern = new Regex(@"\A[0-9a-fA-F]{64}\z", RegexOptions.CultureInvariant);
        private static readonly Regex TimestampPattern = new Regex(@"\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?(?:Z|\+00:00)\z", RegexOptions.CultureInvariant);
        private readonly string publicKeyXml;
        private readonly string channel;
        private readonly UpdateRequest request;

        public UpdateClient(string publicKeyXml, string channel) : this(publicKeyXml, channel, OpenRequest) { }

        internal UpdateClient(string publicKeyXml, string channel, UpdateRequest request)
        {
            ValidateChannel(channel);
            if (string.IsNullOrEmpty(publicKeyXml)) throw new ArgumentException("An update public key is required.");
            if (request == null) throw new ArgumentNullException("request");
            this.publicKeyXml = publicKeyXml; this.channel = channel; this.request = request;
        }

        public UpdateManifest VerifyEnvelope(byte[] envelopeBytes, string expectedChannel)
        {
            ValidateChannel(expectedChannel);
            if (!string.Equals(channel, expectedChannel, StringComparison.Ordinal))
                throw new InvalidDataException("The update channel does not match this installation.");
            if (envelopeBytes == null || envelopeBytes.Length == 0 || envelopeBytes.Length > MaximumEnvelopeBytes)
                throw new InvalidDataException("The update envelope is empty or too large.");
            envelopeBytes = (byte[])envelopeBytes.Clone();
            UpdateEnvelope envelope = ReadJson<UpdateEnvelope>(envelopeBytes, MaximumEnvelopeBytes,
                new string[] { "payload", "signature" });
            if (string.IsNullOrEmpty(envelope.Payload) || envelope.Payload.Length > ((MaximumPayloadBytes + 2) / 3) * 4 ||
                string.IsNullOrEmpty(envelope.Signature) || envelope.Signature.Length > 2048)
                throw new InvalidDataException("The update envelope is too large or incomplete.");
            byte[] payload, signature;
            try { payload = Convert.FromBase64String(envelope.Payload); signature = Convert.FromBase64String(envelope.Signature); }
            catch (FormatException error) { throw new InvalidDataException("The update envelope has invalid base64.", error); }
            if (payload.Length == 0 || payload.Length > MaximumPayloadBytes)
                throw new InvalidDataException("The update payload is too large or empty.");
            using (RSACryptoServiceProvider rsa = new RSACryptoServiceProvider())
            {
                rsa.PersistKeyInCsp = false;
                rsa.FromXmlString(publicKeyXml);
                if (signature.Length != rsa.KeySize / 8 || !rsa.VerifyData(payload, CryptoConfig.MapNameToOID("SHA256"), signature))
                    throw new InvalidDataException("The update signature is invalid.");
            }
            UpdateManifest manifest = ReadJson<UpdateManifest>(payload, MaximumPayloadBytes,
                new string[] { "schema", "application", "platform", "channel", "version", "installerUrl", "sha256", "size", "publishedUtc" });
            ValidateManifest(manifest, expectedChannel);
            manifest.SignatureVerified = true;
            manifest.PreserveEnvelope(envelopeBytes);
            return manifest;
        }

        public UpdateManifest FindUpdate(string installedVersion)
        {
            ParseVersion(installedVersion);
            Uri feed = new Uri("https://raw.githubusercontent.com/life423/tablefront/main/Updates/" + channel + ".json");
            Stopwatch clock = Stopwatch.StartNew();
            using (UpdateResponse response = request(feed, Remaining(clock, FeedTimeoutMilliseconds)))
            {
                // The feed is a fixed endpoint; a redirect cannot change its owner or channel.
                RequireSuccess(response);
                byte[] envelope = ReadCapped(response, MaximumEnvelopeBytes, clock, FeedTimeoutMilliseconds);
                UpdateManifest manifest = VerifyEnvelope(envelope, channel);
                return CompareVersions(manifest.Version, installedVersion) > 0 ? manifest : null;
            }
        }

        public void DownloadInstaller(UpdateManifest manifest, string destination)
        {
            RequireVerifiedManifest(manifest);
            string target = Path.GetFullPath(destination);
            string directory = Path.GetDirectoryName(target);
            if (string.IsNullOrEmpty(directory)) throw new ArgumentException("An installer destination directory is required.");
            Directory.CreateDirectory(directory);
            string partial = target + "." + Guid.NewGuid().ToString("N") + ".part";
            try
            {
                Stopwatch clock = Stopwatch.StartNew();
                using (UpdateResponse response = OpenInstaller(new Uri(manifest.InstallerUrl), clock))
                {
                    if (response.ContentLength >= 0 && response.ContentLength != manifest.Size)
                        throw new InvalidDataException("The installer size does not match the signed update.");
                    using (FileStream output = new FileStream(partial, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                    using (SHA256 hash = SHA256.Create())
                    {
                        byte[] buffer = new byte[64 * 1024];
                        long length = 0;
                        int count;
                        while ((count = response.Body.Read(buffer, 0, buffer.Length)) != 0)
                        {
                            Remaining(clock, InstallerTimeoutMilliseconds);
                            length += count;
                            if (length > manifest.Size || length > MaximumInstallerBytes)
                                throw new InvalidDataException("The installer exceeds its signed size.");
                            hash.TransformBlock(buffer, 0, count, buffer, 0);
                            output.Write(buffer, 0, count);
                        }
                        Remaining(clock, InstallerTimeoutMilliseconds);
                        hash.TransformFinalBlock(new byte[0], 0, 0);
                        if (length != manifest.Size || !HashEquals(hash.Hash, manifest.Sha256))
                            throw new InvalidDataException("The installer failed its signed size or SHA-256 check.");
                        output.Flush(true);
                    }
                }
                // The unique staging file is a sibling, so this move is atomic and never replaces an existing file.
                File.Move(partial, target);
            }
            finally
            {
                try { if (File.Exists(partial)) File.Delete(partial); }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }

        public bool IsVerifiedInstaller(UpdateManifest manifest, string path)
        {
            RequireVerifiedManifest(manifest);
            try
            {
                using (FileStream input = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
                using (SHA256 hash = SHA256.Create())
                {
                    if (input.Length != manifest.Size) return false;
                    return HashEquals(hash.ComputeHash(input), manifest.Sha256);
                }
            }
            catch (IOException) { return false; }
            catch (UnauthorizedAccessException) { return false; }
        }

        public static int CompareVersions(string left, string right) { return ParseVersion(left).CompareTo(ParseVersion(right)); }

        internal static void ValidateInstallerUrl(string value, string version)
        {
            Uri uri;
            if (!Uri.TryCreate(value, UriKind.Absolute, out uri)) throw new InvalidDataException("Invalid installer URL.");
            ValidateHttps(uri);
            if (!string.Equals(uri.Host, "github.com", StringComparison.OrdinalIgnoreCase) || value.IndexOf('?') >= 0)
                throw new InvalidDataException("The installer must be a Tablefront GitHub release asset.");
            string[] parts = uri.AbsolutePath.Split('/');
            if (parts.Length != 7 || parts[1] != "life423" || parts[2] != "tablefront" || parts[3] != "releases" ||
                parts[4] != "download" || !Regex.IsMatch(parts[5], @"\A[A-Za-z0-9][A-Za-z0-9._-]*\z", RegexOptions.CultureInvariant) ||
                parts[6] != "Tablefront-Setup-v" + version + ".exe" || value.IndexOf('\\') >= 0)
                throw new InvalidDataException("The installer path or version is not a Tablefront release asset.");
        }

        internal static void ValidateRedirect(Uri uri)
        {
            ValidateHttps(uri);
            if (!string.Equals(uri.Host, "github.com", StringComparison.OrdinalIgnoreCase) &&
                !uri.Host.EndsWith(".githubusercontent.com", StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("The installer redirect left GitHub's download hosts.");
            // GitHub's release CDN uses a signed query string. Only redirect hops may have one.
        }

        private void RequireVerifiedManifest(UpdateManifest manifest)
        {
            if (manifest == null || !manifest.SignatureVerified) throw new InvalidDataException("A verified signed manifest is required.");
            ValidateManifest(manifest, channel);
        }

        private static void ValidateManifest(UpdateManifest manifest, string expectedChannel)
        {
            if (manifest.Schema != 1 || manifest.Application != "tablefront" || manifest.Platform != "windows-x64")
                throw new InvalidDataException("The update schema, application or platform is unsupported.");
            ValidateChannel(manifest.Channel);
            if (!string.Equals(manifest.Channel, expectedChannel, StringComparison.Ordinal)) throw new InvalidDataException("The update channel is incorrect.");
            ParseVersion(manifest.Version);
            ValidateInstallerUrl(manifest.InstallerUrl, manifest.Version);
            if (manifest.Size <= 0 || manifest.Size > MaximumInstallerBytes || manifest.Sha256 == null || !HashPattern.IsMatch(manifest.Sha256))
                throw new InvalidDataException("The signed installer size or SHA-256 is invalid.");
            DateTimeOffset published;
            if (manifest.PublishedUtc == null || !TimestampPattern.IsMatch(manifest.PublishedUtc) ||
                !DateTimeOffset.TryParse(manifest.PublishedUtc, CultureInfo.InvariantCulture, DateTimeStyles.None, out published))
                throw new InvalidDataException("The update publication time must be an ISO-8601 UTC timestamp.");
        }

        private static Version ParseVersion(string value)
        {
            Version parsed;
            if (value == null || value.Length > 64 || !VersionPattern.IsMatch(value) || !Version.TryParse(value, out parsed))
                throw new InvalidDataException("A numeric three- or four-part update version is required.");
            return new Version(parsed.Major, parsed.Minor, parsed.Build, parsed.Revision < 0 ? 0 : parsed.Revision);
        }

        private static void ValidateChannel(string value)
        {
            if (value != "preview" && value != "stable") throw new InvalidDataException("The update channel must be preview or stable.");
        }

        private static void ValidateHttps(Uri uri)
        {
            if (uri == null || !uri.IsAbsoluteUri || uri.Scheme != Uri.UriSchemeHttps || uri.Port != 443 ||
                uri.UserInfo.Length != 0 || uri.OriginalString.IndexOf('#') >= 0 || uri.OriginalString.IndexOf('\\') >= 0)
                throw new InvalidDataException("Updates require HTTPS on port 443 without credentials or fragments.");
            string authority = uri.OriginalString.Substring(uri.OriginalString.IndexOf("://", StringComparison.Ordinal) + 3).Split('/', '?', '#')[0];
            if (authority.IndexOf('@') >= 0) throw new InvalidDataException("Update URLs cannot contain user information.");
        }

        private UpdateResponse OpenInstaller(Uri uri, Stopwatch clock)
        {
            int redirects = 0;
            for (;;)
            {
                UpdateResponse response = request(uri, Remaining(clock, InstallerTimeoutMilliseconds));
                if (response.StatusCode == 301 || response.StatusCode == 302 || response.StatusCode == 303 || response.StatusCode == 307 || response.StatusCode == 308)
                {
                    string location = response.Location;
                    response.Dispose();
                    Uri next;
                    if (++redirects > MaximumRedirects || string.IsNullOrEmpty(location) || !Uri.TryCreate(uri, location, out next))
                        throw new InvalidDataException("The installer has too many redirects or an invalid redirect.");
                    ValidateRedirect(next);
                    uri = next;
                }
                else
                {
                    try { RequireSuccess(response); return response; }
                    catch { response.Dispose(); throw; }
                }
            }
        }

        private static UpdateResponse OpenRequest(Uri uri, int remainingMilliseconds)
        {
            // .NET Framework 4 lacks a named TLS 1.2 enum value, but updated Windows supports it.
            // Failure on an unpatched system is an offline update failure, never a TLS downgrade.
            ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072;
            HttpWebRequest web = (HttpWebRequest)WebRequest.Create(uri);
            web.AllowAutoRedirect = false;
            web.UserAgent = "Tablefront-Updater/1.0";
            web.Accept = "application/octet-stream, application/json";
            web.UseDefaultCredentials = false;
            web.Credentials = null;
            web.Timeout = Math.Min(FeedTimeoutMilliseconds, remainingMilliseconds);
            web.ReadWriteTimeout = Math.Min(15000, remainingMilliseconds);
            Timer deadline = new Timer(delegate(object ignored) { web.Abort(); }, null, remainingMilliseconds, Timeout.Infinite);
            try
            {
                HttpWebResponse response = (HttpWebResponse)web.GetResponse();
                return new UpdateResponse((int)response.StatusCode, response.GetResponseStream(), response.ContentLength,
                    response.Headers[HttpResponseHeader.Location], response, deadline);
            }
            catch { deadline.Dispose(); web.Abort(); throw; }
        }

        private static void RequireSuccess(UpdateResponse response)
        {
            if (response == null || response.StatusCode != 200 || response.Body == null)
                throw new InvalidDataException("The update server did not return a complete successful response.");
        }

        private static int Remaining(Stopwatch clock, int maximumMilliseconds)
        {
            long remaining = maximumMilliseconds - clock.ElapsedMilliseconds;
            if (remaining <= 0) throw new TimeoutException("The update request timed out.");
            return (int)remaining;
        }

        private static byte[] ReadCapped(UpdateResponse response, int maximumBytes, Stopwatch clock, int timeout)
        {
            if (response.ContentLength > maximumBytes) throw new InvalidDataException("The update feed is too large.");
            using (MemoryStream output = new MemoryStream())
            {
                byte[] buffer = new byte[8192]; int count;
                while ((count = response.Body.Read(buffer, 0, buffer.Length)) != 0)
                {
                    Remaining(clock, timeout);
                    if (output.Length + count > maximumBytes) throw new InvalidDataException("The update feed is too large.");
                    output.Write(buffer, 0, count);
                }
                Remaining(clock, timeout);
                return output.ToArray();
            }
        }

        private static bool HashEquals(byte[] actual, string hex)
        {
            int difference = 0;
            for (int index = 0; index < actual.Length; index++)
                difference |= actual[index] ^ byte.Parse(hex.Substring(index * 2, 2), NumberStyles.HexNumber, CultureInfo.InvariantCulture);
            return difference == 0;
        }

        private static T ReadJson<T>(byte[] bytes, int maximumBytes, string[] fields)
        {
            if (bytes == null || bytes.Length == 0 || bytes.Length > maximumBytes) throw new InvalidDataException("The update JSON is empty or too large.");
            // DataContractJsonSerializer alone accepts trailing input and unknown properties.
            // Validate a flat, exact schema first, including escaped duplicate property names.
            new StrictJson(bytes).Validate(fields);
            try
            {
                using (MemoryStream input = new MemoryStream(bytes, false))
                    return (T)new DataContractJsonSerializer(typeof(T)).ReadObject(input);
            }
            catch (SerializationException error) { throw new InvalidDataException("The update JSON does not match its schema.", error); }
        }

        private sealed class StrictJson
        {
            private readonly string value;
            private int position;
            internal StrictJson(byte[] bytes)
            {
                try { value = new UTF8Encoding(false, true).GetString(bytes); }
                catch (DecoderFallbackException error) { throw new InvalidDataException("Update JSON must be valid UTF-8.", error); }
            }
            internal void Validate(string[] fields)
            {
                HashSet<string> remaining = new HashSet<string>(fields, StringComparer.Ordinal);
                Take('{');
                for (int index = 0; index < fields.Length; index++)
                {
                    if (index != 0) Take(',');
                    string key = ReadString();
                    if (!remaining.Remove(key)) Fail();
                    Take(':');
                    if (key == "schema" || key == "size") ReadInteger();
                    else ReadString();
                }
                Take('}'); SkipSpace();
                if (position != value.Length || remaining.Count != 0) Fail();
            }
            private void ReadInteger()
            {
                SkipSpace();
                if (position < value.Length && value[position] == '-') position++;
                if (position >= value.Length || value[position] < '0' || value[position] > '9') Fail();
                if (value[position++] != '0')
                    while (position < value.Length && value[position] >= '0' && value[position] <= '9') position++;
            }
            private string ReadString()
            {
                Take('"'); StringBuilder result = new StringBuilder();
                while (position < value.Length)
                {
                    char current = value[position++];
                    if (current == '"') return result.ToString();
                    if (current < 32) Fail();
                    if (current == '\\')
                    {
                        if (position >= value.Length) Fail();
                        char escape = value[position++];
                        switch (escape)
                        {
                            case '"': current = '"'; break;
                            case '\\': current = '\\'; break;
                            case '/': current = '/'; break;
                            case 'b': current = '\b'; break;
                            case 'f': current = '\f'; break;
                            case 'n': current = '\n'; break;
                            case 'r': current = '\r'; break;
                            case 't': current = '\t'; break;
                            case 'u':
                                ushort code;
                                if (position + 4 > value.Length || !ushort.TryParse(value.Substring(position, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out code))
                                    throw new InvalidDataException("Invalid JSON unicode escape.");
                                current = (char)code; position += 4; break;
                            default: throw new InvalidDataException("Invalid JSON string escape.");
                        }
                    }
                    result.Append(current);
                }
                throw new InvalidDataException("Unterminated JSON string.");
            }
            private void SkipSpace() { while (position < value.Length && (value[position] == ' ' || value[position] == '\t' || value[position] == '\n' || value[position] == '\r')) position++; }
            private void Take(char expected) { SkipSpace(); if (position >= value.Length || value[position++] != expected) Fail(); }
            private static void Fail() { throw new InvalidDataException("Update JSON must contain exactly the unique properties of its schema."); }
        }
    }
}
