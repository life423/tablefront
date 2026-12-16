using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.Serialization.Json;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading;
using Microsoft.Win32;

namespace TablefrontUpdates
{
    internal static class UpdateEnvironment
    {
        internal const string RegistrationPath = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\{6EBC15BC-6E51-4390-B9A5-8A20F5A904BA}_is1";
        internal const string EnrollmentPath = @"Software\LumenWorkshop\Tablefront\{6EBC15BC-6E51-4390-B9A5-8A20F5A904BA}";

        internal static string CanonicalDirectory(string path)
        {
            return Path.GetFullPath(path).TrimEnd('\\');
        }

        internal static string CacheKey(string directory)
        {
            using (SHA256 sha = SHA256.Create())
                return BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(CanonicalDirectory(directory).ToUpperInvariant()))).Replace("-", "").ToLowerInvariant();
        }

        internal static string CacheDirectory(string directory)
        {
            string cache = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tablefront", "Updates", CacheKey(directory));
            Directory.CreateDirectory(cache);
            return cache;
        }

        internal static Mutex OpenMutex(string directory, string purpose)
        {
            return new Mutex(false, "Global\\Tablefront-" + WindowsIdentity.GetCurrent().User.Value + "-" + CacheKey(directory) + "-" + purpose);
        }

        internal static bool TryOwn(Mutex mutex, int timeout)
        {
            try { return mutex.WaitOne(timeout); }
            catch (AbandonedMutexException) { return true; }
        }

        internal static bool IsRegisteredInstall(string directory)
        {
            using (RegistryKey registration = Registry.CurrentUser.OpenSubKey(RegistrationPath))
            {
                string installed = registration == null ? null : registration.GetValue("Inno Setup: App Path") as string;
                return !string.IsNullOrEmpty(installed) && string.Equals(CanonicalDirectory(installed), CanonicalDirectory(directory), StringComparison.OrdinalIgnoreCase);
            }
        }

        internal static string RegisteredChannel()
        {
            using (RegistryKey registration = Registry.CurrentUser.OpenSubKey(EnrollmentPath))
            {
                string channel = registration == null ? null : registration.GetValue("UpdateChannel") as string;
                if (channel != "stable" && channel != "preview") throw new InvalidDataException("Unknown installed update channel.");
                return channel;
            }
        }

        internal static string ManualInstallId()
        {
            using (RegistryKey registration = Registry.CurrentUser.OpenSubKey(EnrollmentPath))
                return registration == null ? "" : (registration.GetValue("ManualInstallId") as string ?? "");
        }

        internal static string InstalledRuntime(string directory)
        {
            byte[] bytes = File.ReadAllBytes(Path.Combine(directory, "TablefrontRuntime.exe"));
            string digest;
            using (SHA256 sha = SHA256.Create())
                digest = BitConverter.ToString(sha.ComputeHash(bytes)).Replace("-", "").ToLowerInvariant();
            string cache = CacheDirectory(directory);
            string name = "runtime-" + digest + ".exe";
            string path = Path.Combine(cache, name);
            if (!File.Exists(path)) File.WriteAllBytes(path, bytes);
            string pointer = Path.Combine(cache, "current-runtime.txt");
            bool same = false;
            try
            {
                using (FileStream input = new FileStream(pointer, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (StreamReader reader = new StreamReader(input)) same = reader.ReadToEnd().Trim() == name;
            }
            catch (IOException) { }
            if (!same)
            {
                string temporary = pointer + "." + Guid.NewGuid().ToString("N") + ".tmp";
                File.WriteAllText(temporary, name, Encoding.ASCII);
                if (File.Exists(pointer)) File.Replace(temporary, pointer, null);
                else File.Move(temporary, pointer);
            }
            return path;
        }

        internal static InstalledRelease ReadRelease(string directory)
        {
            using (FileStream input = File.OpenRead(Path.Combine(directory, "TablefrontUpdate.json")))
            {
                if (input.Length > 4096) throw new InvalidDataException("Invalid installed release metadata.");
                return (InstalledRelease)new DataContractJsonSerializer(typeof(InstalledRelease)).ReadObject(input);
            }
        }

        internal static string PublicKey()
        {
            using (Stream stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("TablefrontUpdatePublicKey"))
            using (StreamReader reader = new StreamReader(stream)) return reader.ReadToEnd();
        }

        // Inaccessible process information postpones an update; it never licenses
        // writing over a game whose location could not be established.
        internal static bool GameMayBeRunning(string directory)
        {
            string game = Path.Combine(directory, "Tablefront.exe");
            foreach (Process process in Process.GetProcessesByName("Tablefront"))
            using (process)
            {
                try
                {
                    if (!process.HasExited && string.Equals(process.MainModule.FileName, game, StringComparison.OrdinalIgnoreCase)) return true;
                }
                catch { return true; }
            }
            return false;
        }

        internal static void Log(string directory, string message)
        {
            try { File.AppendAllText(Path.Combine(CacheDirectory(directory), "updates.log"), DateTime.UtcNow.ToString("o") + " " + message + Environment.NewLine); }
            catch { }
        }
    }
}
