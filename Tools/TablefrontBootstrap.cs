using System;
using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

// Protocol 1: this small entry point stays in place during automatic updates.
// The changing runtime runs from the user cache, leaving installed files unlocked.
internal static class TablefrontBootstrap
{
    [STAThread]
    private static int Main(string[] args)
    {
        try
        {
            string directory = Path.GetFullPath(AppDomain.CurrentDomain.BaseDirectory).TrimEnd('\\');
            string key;
            using (SHA256 sha = SHA256.Create())
                key = BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(directory.ToUpperInvariant()))).Replace("-", "").ToLowerInvariant();
            string cache = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tablefront", "Updates", key);
            Directory.CreateDirectory(cache);
            string pointer = Path.Combine(cache, "current-runtime.txt");
            string name = null;
            bool owned = false;
            string mutexName = "Global\\Tablefront-" + WindowsIdentity.GetCurrent().User.Value + "-" + key + "-apply";
            using (Mutex coordination = new Mutex(false, mutexName))
            {
                try { owned = coordination.WaitOne(0); }
                catch (AbandonedMutexException) { owned = true; }
                try
                {
                    // An interrupted installation may have removed the installed
                    // runtime. Keep its last known cached copy to run signed repair.
                    if (owned && !File.Exists(Path.Combine(cache, "pending-update.json")))
                    {
                        string source = Path.Combine(directory, "TablefrontRuntime.exe");
                        byte[] bytes = File.ReadAllBytes(source);
                        string digest;
                        using (SHA256 sha = SHA256.Create())
                            digest = BitConverter.ToString(sha.ComputeHash(bytes)).Replace("-", "").ToLowerInvariant();
                        name = "runtime-" + digest + ".exe";
                        string cached = Path.Combine(cache, name);
                        if (!File.Exists(cached)) File.WriteAllBytes(cached, bytes);
                        if (ReadPointer(pointer, false) != name)
                        {
                            string temporaryPointer = pointer + "." + Guid.NewGuid().ToString("N") + ".tmp";
                            File.WriteAllText(temporaryPointer, name, Encoding.ASCII);
                            if (File.Exists(pointer)) File.Replace(temporaryPointer, pointer, null);
                            else File.Move(temporaryPointer, pointer);
                        }
                    }
                    if (name == null) name = ReadPointer(pointer, true);
                }
                finally { if (owned) coordination.ReleaseMutex(); }
            }
            if (name == null || !Regex.IsMatch(name, "^runtime-[a-f0-9]{64}\\.exe$"))
                throw new IOException("Tablefront is updating. Please open it again in a moment.");
            string runtime = Path.Combine(cache, name);
            using (SHA256 sha = SHA256.Create())
            using (FileStream input = File.OpenRead(runtime))
                if (BitConverter.ToString(sha.ComputeHash(input)).Replace("-", "").ToLowerInvariant() != name.Substring(8, 64))
                    throw new IOException("Tablefront's launcher cache needs repair. Run the Tablefront installer again.");
            string benchmark = Array.IndexOf(args, "-tablefront-benchmark") >= 0 ? " -tablefront-benchmark" : "";
            Process.Start(new ProcessStartInfo(runtime, "--launch \"" + directory + "\"" + benchmark) {
                UseShellExecute = false, WorkingDirectory = directory
            });
            return 0;
        }
        catch (Exception error)
        {
            try
            {
                string logs = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tablefront");
                Directory.CreateDirectory(logs);
                File.AppendAllText(Path.Combine(logs, "bootstrap-errors.log"), DateTime.UtcNow.ToString("o") + " " + error + Environment.NewLine);
            }
            catch { }
            MessageBox.Show("Tablefront could not open.\n\n" + error.Message, "Tablefront", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    private static string ReadPointer(string pointer, bool retry)
    {
        // Windows can briefly deny/open no destination while ReplaceFile is
        // completing. A concurrent first launch may not have written it yet.
        for (int attempt = 0; attempt < (retry ? 100 : 1); attempt++)
        {
            try
            {
                using (FileStream input = new FileStream(pointer, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (StreamReader reader = new StreamReader(input))
                {
                    string name = reader.ReadToEnd().Trim();
                    if (Regex.IsMatch(name, "^runtime-[a-f0-9]{64}\\.exe$")) return name;
                }
            }
            catch (IOException) { }
            if (retry) Thread.Sleep(20);
        }
        return null;
    }
}
