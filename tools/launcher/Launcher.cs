// WhyWeTweakin.exe: a small Windows launcher for the release build of wwt.ps1.
// The script is embedded as a resource. The launcher writes it to
// %LOCALAPPDATA%\WhyWeTweakin\app and runs it in Windows PowerShell 5.1 with no console window.
// The manifest asks for administrator rights, so Windows shows the UAC prompt when it starts.
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

[assembly: AssemblyTitle("WhyWeTweakin")]
[assembly: AssemblyProduct("WhyWeTweakin")]
[assembly: AssemblyDescription("Lightweight Windows tweaks utility")]

static class WwtLauncher
{
    [STAThread]
    static int Main(string[] args)
    {
        string dataDir = Environment.GetEnvironmentVariable("WWT_DATA");
        if (String.IsNullOrEmpty(dataDir))
            dataDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "WhyWeTweakin");
        string appDir = Path.Combine(dataDir, "app");
        string script = Path.Combine(appDir, "WhyWeTweakin.ps1");
        try
        {
            Directory.CreateDirectory(appDir);
            using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("WhyWeTweakin.ps1"))
            using (FileStream f = new FileStream(script, FileMode.Create, FileAccess.Write, FileShare.Read))
                s.CopyTo(f);
        }
        catch (Exception e)
        {
            Fail("WhyWeTweakin could not unpack its script to " + appDir + ".\n\n" + e.Message);
            return 1;
        }

        string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
        if (!File.Exists(ps)) ps = "powershell.exe";
        StringBuilder argLine = new StringBuilder("-NoProfile -ExecutionPolicy Bypass -STA -File \"" + script + "\"");
        foreach (string a in args) argLine.Append(" \"").Append(a.Replace("\"", "")).Append('"');

        ProcessStartInfo psi = new ProcessStartInfo(ps, argLine.ToString());
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.RedirectStandardError = true;
        psi.RedirectStandardOutput = true;
        psi.EnvironmentVariables["WWT_APP_EXE"] = Assembly.GetExecutingAssembly().Location;

        StringBuilder err = new StringBuilder();
        try
        {
            using (Process p = new Process())
            {
                p.StartInfo = psi;
                p.ErrorDataReceived += delegate (object sender, DataReceivedEventArgs e) { if (e.Data != null) lock (err) err.AppendLine(e.Data); };
                p.OutputDataReceived += delegate (object sender, DataReceivedEventArgs e) { };
                p.Start();
                p.BeginErrorReadLine();
                p.BeginOutputReadLine();
                p.WaitForExit();
                if (p.ExitCode != 0)
                {
                    string text;
                    lock (err) text = err.ToString().Trim();
                    if (text.Length > 1500) text = text.Substring(text.Length - 1500);
                    Fail("WhyWeTweakin stopped with an error (code " + p.ExitCode + ").\n\n" + text + "\n\nLog: " + Path.Combine(dataDir, "wwt.log"));
                }
                return p.ExitCode;
            }
        }
        catch (Exception e)
        {
            Fail("WhyWeTweakin could not start Windows PowerShell.\n\n" + e.Message);
            return 1;
        }
    }

    static void Fail(string message)
    {
        if (Environment.GetEnvironmentVariable("WWT_SCREENSHOT") != null) { Console.Error.WriteLine(message); return; }
        MessageBox.Show(message, "WhyWeTweakin", MessageBoxButtons.OK, MessageBoxIcon.Error);
    }
}
