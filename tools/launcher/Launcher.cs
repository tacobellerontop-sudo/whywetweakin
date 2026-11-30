// WhyWeTweakin.exe: a small Windows launcher for the release build of wwt.ps1.
// The script is embedded as a resource and runs in Windows PowerShell 5.1 with no console window.
//
// Administrator rights, asked for once:
//   The app needs administrator rights. The first time it opens, Windows asks (UAC). With that approval
//   the launcher copies itself to %ProgramFiles%\WhyWeTweakin, a folder only administrators can change,
//   and registers the scheduled task \WhyWeTweakin\Open (run with highest privileges, for this user
//   only) that starts that copy. Later opens from the shortcuts run the task, so there is no prompt.
//   If the task or the protected copy is missing, or the installed copy is older than this one (after
//   reinstalling), Windows asks again and the launcher refreshes them.
//   "WhyWeTweakin.exe --remove-elevation" removes the task and the protected copy (used by the uninstaller).
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Management;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security;
using System.Security.Principal;
using System.Text;
using System.Windows.Forms;

[assembly: AssemblyTitle("WhyWeTweakin")]
[assembly: AssemblyProduct("WhyWeTweakin")]
[assembly: AssemblyDescription("Lightweight Windows tweaks utility")]

static class WwtLauncher
{
    const string TaskName = @"\WhyWeTweakin\Open";
    const string SignInTaskName = @"\WhyWeTweakin\Open at sign-in";

    [DllImport("user32.dll")] static extern bool AllowSetForegroundWindow(int processId);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool MoveFileEx(string existing, string newName, int flags);

    static string ProtectedDir
    {
        get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "WhyWeTweakin"); }
    }
    static string ProtectedExe { get { return Path.Combine(ProtectedDir, "WhyWeTweakin.exe"); } }

    [STAThread]
    static int Main(string[] args)
    {
        string self = Assembly.GetExecutingAssembly().Location;
        bool elevated = IsElevated();

        if (args.Length == 1 && args[0] == "--remove-elevation")
        {
            if (!elevated) return RunElevated(self, "--remove-elevation", true);
            RemoveElevation(self);
            return 0;
        }

        if (!elevated)
        {
            // Normal open from a shortcut: start the protected copy through the task, with no prompt.
            if (args.Length == 0 && TryRunTask(self)) return 0;
            StringBuilder a = new StringBuilder();
            foreach (string x in args) a.Append(" \"").Append(x.Replace("\"", "")).Append('"');
            return RunElevated(self, a.ToString().Trim(), false);
        }

        // Elevated: the user approved this exe (or it is the protected copy). Keep the task in place.
        string protectedExe = null;
        try { protectedExe = EnsureTask(self); }
        catch (Exception e) { Trace("Could not set up opening without a prompt: " + e.Message); }

        return RunApp(self, args, protectedExe);
    }

    static bool IsElevated()
    {
        using (WindowsIdentity id = WindowsIdentity.GetCurrent())
            return new WindowsPrincipal(id).IsInRole(WindowsBuiltInRole.Administrator);
    }

    static int RunElevated(string exe, string args, bool wait)
    {
        ProcessStartInfo psi = new ProcessStartInfo(exe, args);
        psi.UseShellExecute = true;
        psi.Verb = "runas";
        psi.WorkingDirectory = Path.GetDirectoryName(exe);
        try
        {
            using (Process p = Process.Start(psi))
            {
                if (wait && p != null) { p.WaitForExit(); return p.ExitCode; }
            }
            return 0;
        }
        catch (Win32Exception e)
        {
            if (e.NativeErrorCode == 1223) return 1223; // the user said no to the prompt
            Fail("WhyWeTweakin could not start with administrator rights.\n\n" + e.Message);
            return 1;
        }
    }

    static Version FileVersionOf(string path)
    {
        try { return new Version(FileVersionInfo.GetVersionInfo(path).FileVersion); }
        catch { return new Version(0, 0); }
    }

    static int Schtasks(string args)
    {
        ProcessStartInfo psi = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "schtasks.exe"), args);
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.RedirectStandardOutput = true;
        psi.RedirectStandardError = true;
        using (Process p = Process.Start(psi))
        {
            p.StandardOutput.ReadToEnd();
            p.StandardError.ReadToEnd();
            p.WaitForExit();
            return p.ExitCode;
        }
    }

    static bool TryRunTask(string self)
    {
        try
        {
            if (!File.Exists(ProtectedExe)) return false;
            if (FileVersionOf(ProtectedExe) < Assembly.GetExecutingAssembly().GetName().Version) return false;
            if (Schtasks("/query /tn \"" + TaskName + "\"") != 0) return false;
            AllowSetForegroundWindow(-1); // let the app bring its window to the front
            return Schtasks("/run /tn \"" + TaskName + "\"") == 0;
        }
        catch { return false; }
    }

    static bool SameFile(string a, string b)
    {
        return String.Equals(Path.GetFullPath(a).TrimEnd('\\'), Path.GetFullPath(b).TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);
    }

    static bool SameContent(string a, string b)
    {
        if (!File.Exists(b)) return false;
        byte[] x = File.ReadAllBytes(a), y = File.ReadAllBytes(b);
        if (x.Length != y.Length) return false;
        for (int i = 0; i < x.Length; i++) if (x[i] != y[i]) return false;
        return true;
    }

    // Copies this exe to the protected folder (when it is not already running from there) and registers
    // the task. Returns the protected exe path.
    static string EnsureTask(string self)
    {
        string target = ProtectedExe;
        if (SameFile(self, target) && Schtasks("/query /tn \"" + TaskName + "\"") == 0) return target;
        if (!SameFile(self, target) && !SameContent(self, target))
        {
            Directory.CreateDirectory(ProtectedDir);
            string tmp = target + ".new", old = target + ".old";
            File.Copy(self, tmp, true);
            if (File.Exists(target))
            {
                // A running exe can't be overwritten, but it can be renamed out of the way.
                try { if (File.Exists(old)) File.Delete(old); } catch { }
                File.Move(target, old);
            }
            File.Move(tmp, target);
            try { File.Delete(old); } catch { }
        }
        if (!File.Exists(target)) return null;

        string sid;
        using (WindowsIdentity id = WindowsIdentity.GetCurrent()) sid = id.User.Value;
        string xml =
            "<?xml version=\"1.0\" encoding=\"UTF-16\"?>\r\n" +
            "<Task version=\"1.2\" xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\">\r\n" +
            "  <RegistrationInfo><Description>Opens WhyWeTweakin with administrator rights without asking each time. You approved this once; uninstalling WhyWeTweakin removes it.</Description></RegistrationInfo>\r\n" +
            "  <Principals><Principal id=\"Author\"><UserId>" + sid + "</UserId><LogonType>InteractiveToken</LogonType><RunLevel>HighestAvailable</RunLevel></Principal></Principals>\r\n" +
            "  <Settings><MultipleInstancesPolicy>Parallel</MultipleInstancesPolicy><DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>" +
            "<StopIfGoingOnBatteries>false</StopIfGoingOnBatteries><AllowStartOnDemand>true</AllowStartOnDemand><ExecutionTimeLimit>PT0S</ExecutionTimeLimit><Priority>4</Priority></Settings>\r\n" +
            "  <Actions Context=\"Author\"><Exec><Command>" + SecurityElement.Escape(target) + "</Command><WorkingDirectory>" + SecurityElement.Escape(ProtectedDir) + "</WorkingDirectory></Exec></Actions>\r\n" +
            "</Task>\r\n";
        string xmlPath = Path.Combine(ProtectedDir, "open-task.xml");
        File.WriteAllText(xmlPath, xml, Encoding.Unicode);
        try
        {
            int code = Schtasks("/create /tn \"" + TaskName + "\" /xml \"" + xmlPath + "\" /f");
            if (code != 0) throw new Exception("schtasks exit code " + code);
        }
        finally { try { File.Delete(xmlPath); } catch { } }
        return target;
    }

    static void RemoveElevation(string self)
    {
        try { Schtasks("/delete /tn \"" + TaskName + "\" /f"); } catch { }
        try { Schtasks("/delete /tn \"" + SignInTaskName + "\" /f"); } catch { }
        // Close the app: its launchers, and the PowerShell windows running its script.
        int me = Process.GetCurrentProcess().Id;
        foreach (Process p in Process.GetProcessesByName("WhyWeTweakin"))
            try { if (p.Id != me) p.Kill(); } catch { }
        try
        {
            using (ManagementObjectSearcher q = new ManagementObjectSearcher("SELECT ProcessId, CommandLine FROM Win32_Process WHERE Name = 'powershell.exe'"))
                foreach (ManagementObject o in q.Get())
                {
                    string cmd = o["CommandLine"] as string;
                    if (cmd != null && cmd.IndexOf(@"WhyWeTweakin\app\WhyWeTweakin.ps1", StringComparison.OrdinalIgnoreCase) >= 0)
                        try { Process.GetProcessById(Convert.ToInt32(o["ProcessId"])).Kill(); } catch { }
                }
        }
        catch { }
        if (!Directory.Exists(ProtectedDir) || SameFile(self, ProtectedExe)) return;
        System.Threading.Thread.Sleep(500);
        try { Directory.Delete(ProtectedDir, true); }
        catch
        {
            // Something still has a file open: remove what is left when Windows restarts.
            foreach (string f in Directory.GetFiles(ProtectedDir, "*", SearchOption.AllDirectories))
                try { File.Delete(f); } catch { MoveFileEx(f, null, 4); }
            try { Directory.Delete(ProtectedDir, true); } catch { MoveFileEx(ProtectedDir, null, 4); }
        }
    }

    static int RunApp(string self, string[] args, string protectedExe)
    {
        string dataDir = Environment.GetEnvironmentVariable("WWT_DATA");
        string appDir;
        if (!String.IsNullOrEmpty(dataDir)) appDir = Path.Combine(dataDir, "app");
        else
        {
            dataDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "WhyWeTweakin");
            // The script runs with administrator rights, so unpack it where only administrators can change it.
            appDir = protectedExe != null ? Path.Combine(ProtectedDir, "app") : Path.Combine(dataDir, "app");
        }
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
        psi.EnvironmentVariables["WWT_APP_EXE"] = self;
        if (protectedExe != null) psi.EnvironmentVariables["WWT_PROTECTED_EXE"] = protectedExe;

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

    static void Trace(string message)
    {
        if (Environment.GetEnvironmentVariable("WWT_SCREENSHOT") != null) Console.Error.WriteLine(message);
    }

    static void Fail(string message)
    {
        if (Environment.GetEnvironmentVariable("WWT_SCREENSHOT") != null) { Console.Error.WriteLine(message); return; }
        MessageBox.Show(message, "WhyWeTweakin", MessageBoxButtons.OK, MessageBoxIcon.Error);
    }
}
