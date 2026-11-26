using System;
using System.Diagnostics;
using System.IO;
using System.Windows.Forms;

// Minimal launcher: no console window, hands control to src\AxcyOS-Gui.ps1.
// Compiled by tools\build-exe.ps1 into AxcyOS.exe in the repository root.
class AxcyOSLauncher
{
    [STAThread]
    static void Main()
    {
        try
        {
            string baseDir = AppDomain.CurrentDomain.BaseDirectory;
            string gui = Path.Combine(baseDir, "src", "AxcyOS-Gui.ps1");
            if (!File.Exists(gui))
            {
                MessageBox.Show("src\\AxcyOS-Gui.ps1 is missing next to AxcyOS.exe.\nKeep the repository folder intact.",
                                "AxcyOS", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }

            string args = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + gui + "\"";
            ProcessStartInfo psi = new ProcessStartInfo("powershell.exe", args);
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.WorkingDirectory = baseDir;
            Process.Start(psi);
        }
        catch (Exception ex)
        {
            MessageBox.Show(ex.Message, "AxcyOS", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }
}
