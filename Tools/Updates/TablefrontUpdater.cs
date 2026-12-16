using System;
using System.Diagnostics;
using System.IO;
using System.Threading;

namespace TablefrontUpdates
{
    internal static class TablefrontUpdater
    {
        internal static Func<string, string, UpdateClient> CreateClient = delegate(string key, string channel) { return new UpdateClient(key, channel); };
        internal static int Run(string directory)
        {
            directory = UpdateEnvironment.CanonicalDirectory(directory);
            try
            {
                if (!UpdateEnvironment.IsRegisteredInstall(directory)) return 0;
                using (Mutex job = UpdateEnvironment.OpenMutex(directory, "worker"))
                {
                    if (!UpdateEnvironment.TryOwn(job, 0)) return 0;
                    try { return CheckAndApply(directory); }
                    finally { job.ReleaseMutex(); }
                }
            }
            catch (Exception error)
            {
                // Updating is optional: network, validation and installer failures
                // are logged locally and retried next launch, without blocking play.
                UpdateEnvironment.Log(directory, "Update deferred: " + error.GetType().Name + ": " + error.Message);
                return 1;
            }
        }

        private static int CheckAndApply(string directory)
        {
            if (File.Exists(PendingPath(directory)))
            {
                using (Mutex repairLock = UpdateEnvironment.OpenMutex(directory, "apply"))
                {
                    for (;;)
                    {
                        if (!UpdateEnvironment.TryOwn(repairLock, 1000)) continue;
                        try
                        {
                            if (!UpdateEnvironment.GameMayBeRunning(directory)) { RepairPending(directory); return 0; }
                        }
                        finally { repairLock.ReleaseMutex(); }
                        Thread.Sleep(1000);
                    }
                }
            }
            InstalledRelease installed = UpdateEnvironment.ReadRelease(directory);
            if (installed.Channel != UpdateEnvironment.RegisteredChannel()) throw new InvalidDataException("Installed update channel mismatch.");
            UpdateClient client = CreateClient(UpdateEnvironment.PublicKey(), installed.Channel);
            UpdateManifest update = client.FindUpdate(installed.Version);
            if (update == null)
            {
                UpdateEnvironment.Log(directory, "Already current (" + installed.Version + ", " + installed.Channel + ").");
                return 0;
            }
            string cache = UpdateEnvironment.CacheDirectory(directory);
            string installer = Path.Combine(cache, "Tablefront-Setup-" + update.Version + "-" + update.Sha256.Substring(0, 16) + ".exe");
            CacheInstaller(client, update, installer);
            UpdateEnvironment.Log(directory, "Verified " + update.Version + "; waiting for the game to close.");

            using (Mutex coordination = UpdateEnvironment.OpenMutex(directory, "apply"))
            {
                for (;;)
                {
                    if (!UpdateEnvironment.TryOwn(coordination, 1000)) continue;
                    try
                    {
                        if (UpdateEnvironment.GameMayBeRunning(directory)) continue;
                        if (!UpdateEnvironment.IsRegisteredInstall(directory)) return 0;
                        InstalledRelease current = UpdateEnvironment.ReadRelease(directory);
                        if (current.Channel != installed.Channel || UpdateClient.CompareVersions(update.Version, current.Version) <= 0) return 0;
                        Apply(directory, client, update, installer);
                        return 0;
                    }
                    finally { coordination.ReleaseMutex(); Thread.Sleep(1000); }
                }
            }
        }

        private static string PendingPath(string directory)
        {
            return Path.Combine(UpdateEnvironment.CacheDirectory(directory), "pending-update.json");
        }

        // Called only while the caller owns the per-install operation mutex.
        // A retained signed record makes interrupted upgrades repairable offline.
        internal static void RepairPending(string directory)
        {
            string pending = PendingPath(directory);
            if (!File.Exists(pending)) return;
            if (!UpdateEnvironment.IsRegisteredInstall(directory)) throw new IOException("Run the Tablefront installer to repair this installation.");
            if (UpdateEnvironment.GameMayBeRunning(directory)) throw new IOException("Close Tablefront before repairing its update.");
            string receiptPath = Path.Combine(UpdateEnvironment.CacheDirectory(directory), "pending-enrollment.txt");
            string manualReceipt = UpdateEnvironment.ManualInstallId();
            if (manualReceipt.Length != 0 && File.Exists(receiptPath) && File.ReadAllText(receiptPath) != manualReceipt)
            {
                RetirePending(directory, "A completed manual installation superseded the interrupted update.");
                return;
            }
            UpdateClient client = CreateClient(UpdateEnvironment.PublicKey(), UpdateEnvironment.RegisteredChannel());
            byte[] envelope;
            using (FileStream input = File.OpenRead(pending))
            {
                if (input.Length > 131072) throw new InvalidDataException("Invalid pending update record.");
                envelope = new byte[(int)input.Length];
                int read = 0;
                while (read < envelope.Length)
                {
                    int count = input.Read(envelope, read, envelope.Length - read);
                    if (count == 0) throw new EndOfStreamException();
                    read += count;
                }
            }
            string channel = UpdateEnvironment.RegisteredChannel();
            UpdateManifest update;
            try { update = client.VerifyEnvelope(envelope, channel); }
            catch (InvalidDataException)
            {
                // A manual channel switch may leave an authentic marker from
                // the previous channel. It must neither cross channels nor block play.
                string previousChannel = channel == "preview" ? "stable" : "preview";
                UpdateClient previous = CreateClient(UpdateEnvironment.PublicKey(), previousChannel);
                previous.VerifyEnvelope(envelope, previousChannel);
                if (UpdateEnvironment.ReadRelease(directory).Channel != channel) throw;
                RetirePending(directory, "Manual channel change superseded the previous channel's update.");
                return;
            }
            InstalledRelease current = null;
            try { current = UpdateEnvironment.ReadRelease(directory); }
            catch (IOException) { }
            catch (System.Runtime.Serialization.SerializationException) { }
            if (current != null && current.Channel == channel && UpdateClient.CompareVersions(current.Version, update.Version) > 0)
            {
                RetirePending(directory, "A newer installed version superseded the interrupted update.");
                return;
            }
            string installer = Path.Combine(UpdateEnvironment.CacheDirectory(directory), "Tablefront-Setup-" + update.Version + "-" + update.Sha256.Substring(0, 16) + ".exe");
            CacheInstaller(client, update, installer);
            UpdateEnvironment.Log(directory, "Repairing interrupted update to " + update.Version + ".");
            Apply(directory, client, update, installer);
        }

        private static void RetirePending(string directory, string reason)
        {
            File.Delete(PendingPath(directory));
            string receipt = Path.Combine(UpdateEnvironment.CacheDirectory(directory), "pending-enrollment.txt");
            if (File.Exists(receipt)) File.Delete(receipt);
            UpdateEnvironment.Log(directory, reason);
        }

        private static void CacheInstaller(UpdateClient client, UpdateManifest update, string installer)
        {
            if (client.IsVerifiedInstaller(update, installer)) return;
            if (File.Exists(installer)) File.Delete(installer);
            client.DownloadInstaller(update, installer);
        }

        private static void Apply(string directory, UpdateClient client, UpdateManifest update, string installer)
        {
            if (!client.IsVerifiedInstaller(update, installer)) throw new InvalidDataException("Cached installer verification failed.");
            string cache = UpdateEnvironment.CacheDirectory(directory);
            string pending = PendingPath(directory);
            string receipt = Path.Combine(cache, "pending-enrollment.txt");
            using (FileStream output = new FileStream(receipt, FileMode.Create, FileAccess.Write, FileShare.None))
            {
                byte[] receiptBytes = System.Text.Encoding.UTF8.GetBytes(UpdateEnvironment.ManualInstallId());
                output.Write(receiptBytes, 0, receiptBytes.Length);
                output.Flush(true);
            }
            string temporary = pending + "." + Guid.NewGuid().ToString("N") + ".tmp";
            File.WriteAllBytes(temporary, update.SignedEnvelope);
            if (File.Exists(pending)) File.Replace(temporary, pending, null);
            else File.Move(temporary, pending);
            string log = Path.Combine(cache, "install-" + update.Version + ".log");
            string arguments = "/AUTOUPDATE=1 /VERYSILENT /SUPPRESSMSGBOXES /SP- /NORESTART /NOCLOSEAPPLICATIONS /NOFORCECLOSEAPPLICATIONS /NORESTARTAPPLICATIONS /RESTARTEXITCODE=3010 /DIR=\"" + directory + "\" /LOG=\"" + log + "\"";
            UpdateEnvironment.Log(directory, "Installing " + update.Version + ".");
            using (Process setup = Process.Start(new ProcessStartInfo(installer, arguments) {
                UseShellExecute = false, WorkingDirectory = cache, CreateNoWindow = true
            }))
            {
                setup.WaitForExit();
                if (setup.ExitCode != 0) throw new IOException("Installer returned " + setup.ExitCode + "; retained installer and log for retry or repair.");
            }
            InstalledRelease completed = UpdateEnvironment.ReadRelease(directory);
            if (completed.Channel != update.Channel || UpdateClient.CompareVersions(completed.Version, update.Version) != 0)
                throw new InvalidDataException("Installed version did not match the verified update.");
            File.Delete(pending);
            File.Delete(receipt);
            UpdateEnvironment.Log(directory, "Updated successfully to " + update.Version + ".");
            // Keep the verified repair installer for the current update, while
            // bounding old download storage. Runtime cache files are small and
            // may still serve waiting launchers, so leave their lifecycle alone.
            foreach (string oldInstaller in Directory.GetFiles(cache, "Tablefront-Setup-*.exe"))
            {
                if (string.Equals(oldInstaller, installer, StringComparison.OrdinalIgnoreCase)) continue;
                if (!System.Text.RegularExpressions.Regex.IsMatch(Path.GetFileName(oldInstaller), @"\ATablefront-Setup-[0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?-[0-9a-fA-F]{16}\.exe\z")) continue;
                try { File.Delete(oldInstaller); }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }
    }
}
