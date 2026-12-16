using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using TablefrontUpdates;

// Keep shortcut metadata out of Unity's process startup information. Windows Game Bar can
// otherwise deadlock while resolving a shortcut caller's AppUserModelID (cppwinrt issue 1133).
internal static class TablefrontLauncher
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct StartupInfo
    {
        internal int Size;
        internal string Reserved, Desktop, Title;
        internal int X, Y, Width, Height, XChars, YChars, FillAttribute;
        internal int Flags;
        internal short ShowWindow, ReservedBytes;
        internal IntPtr ReservedPointer, StandardInput, StandardOutput, StandardError;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInfo
    {
        internal IntPtr Process, Thread;
        internal int ProcessId, ThreadId;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcessW(string app, StringBuilder commandLine,
        IntPtr processSecurity, IntPtr threadSecurity, bool inheritHandles, int flags,
        IntPtr environment, string directory, ref StartupInfo startup, out ProcessInfo process);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr window);

    [STAThread]
    private static int Main(string[] args)
    {
        if (args.Length < 2 || (args[0] != "--launch" && args[0] != "--update")) return 2;
        string directory = UpdateEnvironment.CanonicalDirectory(args[1]);
        if (args[0] == "--update") return TablefrontUpdater.Run(directory);
        try
        {
            using (Mutex coordination = UpdateEnvironment.OpenMutex(directory, "apply"))
            {
                if (!WaitForUpdate(coordination)) return 0;
                try
                {
                    // A cached launcher that waited during installation must hand
                    // off to the newly installed runtime before making decisions.
                    if (TryFocusExistingGame(directory)) { ScheduleUpdates(directory, args); return 0; }
                    TablefrontUpdater.RepairPending(directory);
                    string currentRuntime = UpdateEnvironment.InstalledRuntime(directory);
                    if (!string.Equals(currentRuntime, Application.ExecutablePath, StringComparison.OrdinalIgnoreCase))
                    {
                        Process.Start(new ProcessStartInfo(currentRuntime, "--launch \"" + directory + "\"" + BenchmarkArgument(args)) {
                            UseShellExecute = false, WorkingDirectory = directory
                        });
                        return 0;
                    }
                    StartGame(directory, args);
                }
                finally { coordination.ReleaseMutex(); }
            }
            ScheduleUpdates(directory, args);
            return 0;
        }
        catch (Exception error)
        {
            MessageBox.Show("Tablefront could not open.\n\n" + error.Message,
                "Tablefront", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    private static string BenchmarkArgument(string[] args)
    {
        return Array.IndexOf(args, "-tablefront-benchmark") >= 0 ? " -tablefront-benchmark" : "";
    }

    private static bool TryFocusExistingGame(string directory)
    {
        string game = Path.Combine(directory, "Tablefront.exe");
        foreach (Process running in Process.GetProcessesByName("Tablefront"))
        using (running)
        {
            try
            {
                if (!string.Equals(running.MainModule.FileName, game, StringComparison.OrdinalIgnoreCase)) continue;
                if (running.MainWindowHandle != IntPtr.Zero)
                {
                    ShowWindow(running.MainWindowHandle, 9);
                    SetForegroundWindow(running.MainWindowHandle);
                }
                return true;
            }
            catch (Win32Exception) { }
            catch (InvalidOperationException) { }
        }
        return false;
    }

    private static void StartGame(string directory, string[] args)
    {
        string game = Path.Combine(directory, "Tablefront.exe");
        if (!File.Exists(game)) throw new FileNotFoundException("Keep StartTablefront.exe next to Tablefront.exe and the game folders.");
        var startup = new StartupInfo();
        startup.Size = Marshal.SizeOf(typeof(StartupInfo));
        startup.Title = "LumenWorkshop.Tablefront";
        startup.Flags = 0x1000 | 0x0001; // STARTF_TITLEISAPPID | STARTF_USESHOWWINDOW.
        startup.ShowWindow = 1;
        ProcessInfo child;
        // The opt-in local benchmark uses the same startup path as the desktop icon.
        // Do not forward arbitrary shell or Unity arguments through a shortcut.
        string benchmark = BenchmarkArgument(args);
        if (!CreateProcessW(game, new StringBuilder("\"" + game + "\"" + benchmark), IntPtr.Zero,
            IntPtr.Zero, false, 0, IntPtr.Zero, directory, ref startup, out child))
            throw new Win32Exception(Marshal.GetLastWin32Error());
        CloseHandle(child.Thread); CloseHandle(child.Process);
    }

    private static void ScheduleUpdates(string directory, string[] args)
    {
        try
        {
            if (BenchmarkArgument(args).Length != 0 || !UpdateEnvironment.IsRegisteredInstall(directory)) return;
            Process.Start(new ProcessStartInfo(Application.ExecutablePath, "--update \"" + directory + "\"") {
                UseShellExecute = false, WorkingDirectory = UpdateEnvironment.CacheDirectory(directory), CreateNoWindow = true
            });
        }
        catch (Exception error) { UpdateEnvironment.Log(directory, "Could not schedule update check: " + error.Message); }
    }

    private static bool WaitForUpdate(Mutex coordination)
    {
        if (UpdateEnvironment.TryOwn(coordination, 0)) return true;
        using (Form waiting = new Form())
        {
            waiting.Text = "Updating Tablefront";
            waiting.StartPosition = FormStartPosition.CenterScreen;
            waiting.FormBorderStyle = FormBorderStyle.FixedDialog;
            waiting.MinimizeBox = false;
            waiting.MaximizeBox = false;
            waiting.AutoScaleMode = AutoScaleMode.Dpi;
            waiting.ClientSize = new System.Drawing.Size(360, 112);
            Label label = new Label { Text = "Finishing an update. Tablefront will open when it is ready.", Dock = DockStyle.Fill, Padding = new Padding(20), AutoSize = false };
            waiting.Controls.Add(label);
            bool acquired = false;
            using (System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer())
            {
                timer.Interval = 200;
                timer.Tick += delegate {
                    if (UpdateEnvironment.TryOwn(coordination, 0)) { acquired = true; waiting.Close(); }
                };
                timer.Start();
                waiting.ShowDialog();
                return acquired;
            }
        }
    }
}
