// SPDX-License-Identifier: GPL-3.0-or-later

using System.Security.Principal;
using Meltype.Engine;
using Meltype.Tip;

namespace Meltype;

/// <summary>Separate entry point. Never enters the upstream tray, hook, updater or startup paths.</summary>
internal static class OriginalImeNativeHost
{
    public static int Run(string[] args)
    {
        const string title = "OriginalIME (native TSF trial)";
        ApplicationConfiguration.Initialize();
        if (args.Length > 1 || args.Any(a => a is not ("--learn-corrections" or "--feedback-monitor" or "--e5-monitor")))
            return Fail("Unknown option. Use --learn-corrections, --feedback-monitor or --e5-monitor.");
        var feedbackMonitor = args.Contains("--feedback-monitor");
        try
        {
            using var identity = WindowsIdentity.GetCurrent();
            if (new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator))
                return Fail("Run the companion as your ordinary Windows user, not as administrator.");
            using var mutex = new Mutex(false, @"Local\OriginalIME.StrictTip.Companion");
            bool owns;
            try { owns = mutex.WaitOne(0); } catch (AbandonedMutexException) { owns = true; }
            if (!owns) return Fail("Another OriginalIME native companion is already running.");
            try
            {
                // Check the strict TIP manifest before opening IPC or starting the converter.
                var tipDir = Path.Combine(AppContext.BaseDirectory, "tip");
                var build = new TipBuild(tipDir, System.Runtime.InteropServices.RuntimeInformation.OSArchitecture);
                if (!File.Exists(Path.Combine(tipDir, "OriginalIME.StrictTip")) || !build.HasNativeHash)
                    return Fail("The matching native OriginalIME TIP build is missing.");
                var helper = Path.Combine(AppContext.BaseDirectory, "mozc", "meltype_mozc_helper.exe");
                if (!File.Exists(helper)) return Fail("The bundled local Mozc converter is missing.");
                Meltype.Diagnostics.Log.Suppress = true;
                Meltype.Diagnostics.Log.RecordText = false;
                Meltype.Diagnostics.Log.SetFileOutput(null);
                var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                if (string.IsNullOrWhiteSpace(local)) return Fail("The local Windows application data directory is unavailable.");
                // The monitor uses a separately seeded profile so the previous
                // companion and its reading-only rollback copy remain independent.
                var profile = Path.Combine(local, "OriginalIME", args.Contains("--e5-monitor") ? "NativeE5Release" : feedbackMonitor ? "NativeFeedbackMonitor" : "NativeTrial");
                using var runtime = new OriginalImeNativeRuntime(helper, profile, args.Length == 1);
                using var window = new Form { Text = title, ClientSize = new Size(440, 104), MaximizeBox = false };
                var label = new Label { Dock = DockStyle.Fill, Padding = new Padding(12), Text = "Starting the local TSF companion…" };
                window.Controls.Add(label);
                _ = window.Handle;
                using var server = new TipServer(window, runtime, build,
                    text => window.BeginInvoke((Action)(() => label.Text = text)));
                using var timer = new System.Windows.Forms.Timer { Interval = 1500 };
                timer.Tick += (_, _) =>
                {
                    if (runtime.HasCorrectionError)
                    {
                        timer.Stop();
                        window.Text = title + " • correction storage unavailable";
                    }
                };
                window.Shown += (_, _) => { server.Start(); timer.Start(); };
                Application.Run(window);
                return 0;
            }
            finally { mutex.ReleaseMutex(); }
        }
        catch
        {
            // Never format user input, filesystem contents, or exception messages into diagnostics.
            return Fail("OriginalIME could not start. Check the native package, local Mozc files and optional space model.");
        }

        static int Fail(string message)
        {
            MessageBox.Show(message, title, MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
