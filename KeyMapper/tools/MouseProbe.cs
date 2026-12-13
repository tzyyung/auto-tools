// MouseProbe: test target window used by verify.ps1.
// Logs (1) what the window actually receives in WndProc (mouse middle button + key messages)
// and (2) the low-level hook event stream (LL hooks: last installed is called first, so when
// started after KeyMapper it sees both the raw events and KeyMapper's injected ones).
// Build: verify.ps1 compiles it automatically into %TEMP%\keymapper-verify.
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

class Probe : Form
{
    delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);
    [StructLayout(LayoutKind.Sequential)] struct MSLL { public int x, y; public uint mouseData, flags, time; public UIntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct KBLL { public uint vk, scan, flags, time; public UIntPtr extra; }
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, HookProc p, IntPtr h, uint t);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int n, IntPtr w, IntPtr l);
    [DllImport("kernel32.dll")] static extern IntPtr GetModuleHandle(string n);
    [DllImport("user32.dll")] static extern IntPtr GetMessageExtraInfo();
    [DllImport("user32.dll")] static extern short GetKeyState(int vk);

    static string logPath;
    static Stopwatch sw = Stopwatch.StartNew();
    HookProc mp, kp;

    static void Log(string s)
    {
        File.AppendAllText(logPath, sw.ElapsedMilliseconds.ToString().PadLeft(7) + "ms  " + s + Environment.NewLine, Encoding.UTF8);
    }

    Probe()
    {
        Text = "MouseProbe";
        Size = new Size(600, 400);
        BackColor = Color.DarkSlateGray;
        mp = MouseLL; kp = KeyLL;
        SetWindowsHookEx(14, mp, GetModuleHandle(null), 0);
        SetWindowsHookEx(13, kp, GetModuleHandle(null), 0);
    }

    IntPtr MouseLL(int n, IntPtr w, IntPtr l)
    {
        int m = w.ToInt32();
        if (n >= 0 && (m == 0x207 || m == 0x208))
        {
            MSLL s = (MSLL)Marshal.PtrToStructure(l, typeof(MSLL));
            Log("LL-hook  " + (m == 0x207 ? "MBUTTON DOWN" : "MBUTTON UP  ") + "  injected=" + ((s.flags & 1) != 0) + "  extra=0x" + s.extra.ToUInt64().ToString("X"));
        }
        return CallNextHookEx(IntPtr.Zero, n, w, l);
    }

    IntPtr KeyLL(int n, IntPtr w, IntPtr l)
    {
        KBLL s = (KBLL)Marshal.PtrToStructure(l, typeof(KBLL));
        if (n >= 0)
        {
            int m = w.ToInt32();
            Log("LL-hook  KEY " + ((Keys)s.vk).ToString().PadRight(10) + ((m == 0x100 || m == 0x104) ? "DOWN" : "UP  ") + "  injected=" + ((s.flags & 0x10) != 0) + "  extra=0x" + s.extra.ToUInt64().ToString("X"));
        }
        return CallNextHookEx(IntPtr.Zero, n, w, l);
    }

    protected override void WndProc(ref Message msg)
    {
        if (msg.Msg == 0x207 || msg.Msg == 0x208 || msg.Msg == 0x209)
        {
            int wp = msg.WParam.ToInt32();
            string kind = msg.Msg == 0x207 ? "WM_MBUTTONDOWN" : msg.Msg == 0x209 ? "WM_MBUTTONDBLCLK" : "WM_MBUTTONUP  ";
            Log("WndProc  " + kind + "  MK_SHIFT=" + ((wp & 0x4) != 0) + "  GetKeyState(Shift)down=" + ((GetKeyState(0x10) & 0x8000) != 0) + "  extra=0x" + GetMessageExtraInfo().ToInt64().ToString("X"));
        }
        if (msg.Msg == 0x100 || msg.Msg == 0x101 || msg.Msg == 0x104 || msg.Msg == 0x105)
        {
            string kind = msg.Msg == 0x100 ? "WM_KEYDOWN   " : msg.Msg == 0x101 ? "WM_KEYUP     " : msg.Msg == 0x104 ? "WM_SYSKEYDOWN" : "WM_SYSKEYUP  ";
            Log("WndProc  " + kind + "  " + ((Keys)msg.WParam.ToInt32()).ToString().PadRight(10) + " Ctrl=" + ((GetKeyState(0x11) & 0x8000) != 0) + " Alt=" + ((GetKeyState(0x12) & 0x8000) != 0) + "  extra=0x" + GetMessageExtraInfo().ToInt64().ToString("X"));
        }
        base.WndProc(ref msg);
    }

    protected override bool ProcessCmdKey(ref Message msg, Keys keyData) { return false; }
    protected override bool ProcessDialogKey(Keys keyData) { return false; }

    [STAThread]
    static void Main(string[] args)
    {
        logPath = args.Length > 0 ? args[0] : Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "probe.log");
        Application.Run(new Probe());
    }
}
