using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("Locked In Flight")]
[assembly: AssemblyDescription("A study flight timer with Apple Maps")]
[assembly: AssemblyProduct("Locked In Flight")]
[assembly: AssemblyVersion("2.2.0.0")]

internal static class Launcher
{
    // Edge and Chrome scope file storage by URL. Keep both the URL and profile
    // stable when a user downloads a new executable or moves it to another folder.
    private const string Page = "Locked In Flight.html";

    private static string FindBrowser()
    {
        foreach (var browser in new[] { @"Microsoft\Edge\Application\msedge.exe", @"Google\Chrome\Application\chrome.exe" })
        {
            foreach (var folder in new[] { Environment.SpecialFolder.ProgramFilesX86, Environment.SpecialFolder.ProgramFiles, Environment.SpecialFolder.LocalApplicationData })
            {
                var root = Environment.GetFolderPath(folder);
                if (String.IsNullOrEmpty(root)) continue;
                var exe = Path.Combine(root, browser);
                if (File.Exists(exe)) return exe;
            }
        }
        return null;
    }

    [STAThread]
    private static int Main()
    {
        try
        {
            var root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Locked In Flight");
            Directory.CreateDirectory(root);
            var target = Path.Combine(root, Page);
            using (var mutex = new Mutex(false, @"Local\LockedInFlightPageUpdate"))
            {
                try { if (!mutex.WaitOne(TimeSpan.FromSeconds(15))) throw new IOException("Another copy is still starting. Please try again."); }
                catch (AbandonedMutexException) { }
                try
                {
                    var temp = Path.Combine(root, Guid.NewGuid().ToString("N") + ".tmp");
                    try
                    {
                        using (var source = Assembly.GetExecutingAssembly().GetManifestResourceStream("FlightPage"))
                        using (var dest = File.Create(temp)) source.CopyTo(dest);
                        if (File.Exists(target)) File.Replace(temp, target, null);
                        else File.Move(temp, target);
                    }
                    finally { if (File.Exists(temp)) File.Delete(temp); }
                }
                finally { mutex.ReleaseMutex(); }
            }

            var browser = FindBrowser();
            if (browser == null) throw new InvalidOperationException("Install Microsoft Edge or Google Chrome, or download the portable HTML edition and open it in a compatible browser.");
            var args = "--no-first-run --no-default-browser-check --user-data-dir=\"" + Path.Combine(root, "Browser Profile") + "\" --app=\"" + new Uri(target).AbsoluteUri + "\"";
            Process.Start(new ProcessStartInfo(browser, args) { UseShellExecute = false });
            return 0;
        }
        catch (Exception ex)
        {
            MessageBox.Show(ex.Message, "Locked In Flight", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
