// KeyMapper - Windows 端按鍵對應器（系統匣程式）
// 用途：Mac 透過 TeamViewer 遠端控制 Windows 時，把收到的 Alt+C / Win+C 等轉成 Ctrl+C，
//       並即時顯示收到/送出的按鍵（OSD 浮動提示 + 監看視窗）。
// 設定：exe 旁邊的 keymap.json，存檔後自動重新載入。
// 編譯：執行 build.cmd（使用 Windows 內建的 .NET Framework 4.x csc，C# 5 語法）

using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

namespace KeyMapper
{
    // ------------------------------------------------------------------ Win32
    static class Native
    {
        public const int WH_KEYBOARD_LL = 13;
        public const int WM_KEYDOWN = 0x100, WM_KEYUP = 0x101, WM_SYSKEYDOWN = 0x104, WM_SYSKEYUP = 0x105;
        public const uint KEYEVENTF_EXTENDEDKEY = 0x1, KEYEVENTF_KEYUP = 0x2;
        public const uint LLKHF_INJECTED = 0x10;
        public const uint INPUT_KEYBOARD = 1;
        public const uint INPUT_MOUSE = 0;

        public const int WH_MOUSE_LL = 14;
        public const int WM_MBUTTONDOWN = 0x207, WM_MBUTTONUP = 0x208, WM_XBUTTONDOWN = 0x20B, WM_XBUTTONUP = 0x20C;
        public const uint MOUSEEVENTF_MIDDLEDOWN = 0x20, MOUSEEVENTF_MIDDLEUP = 0x40, MOUSEEVENTF_XDOWN = 0x80, MOUSEEVENTF_XUP = 0x100;
        public const uint LLMHF_INJECTED = 0x1;

        [StructLayout(LayoutKind.Sequential)]
        public struct POINT { public int x, y; }

        [StructLayout(LayoutKind.Sequential)]
        public struct MSLLHOOKSTRUCT
        {
            public POINT pt;
            public uint mouseData, flags, time;
            public UIntPtr dwExtraInfo;
        }

        [DllImport("user32.dll")]
        public static extern IntPtr WindowFromPoint(POINT pt);
        [DllImport("user32.dll")]
        public static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
        [DllImport("user32.dll")]
        public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int InternalGetWindowText(IntPtr hwnd, StringBuilder sb, int max);

        public delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);

        [StructLayout(LayoutKind.Sequential)]
        public struct KBDLLHOOKSTRUCT
        {
            public uint vkCode, scanCode, flags, time;
            public UIntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct KEYBDINPUT
        {
            public ushort wVk, wScan;
            public uint dwFlags, time;
            public UIntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MOUSEINPUT
        {
            public int dx, dy;
            public uint mouseData, dwFlags, time;
            public UIntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Explicit)]
        public struct InputUnion
        {
            [FieldOffset(0)] public MOUSEINPUT mi;
            [FieldOffset(0)] public KEYBDINPUT ki;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct INPUT
        {
            public uint type;
            public InputUnion u;
        }

        [DllImport("user32.dll", SetLastError = true)]
        public static extern IntPtr SetWindowsHookEx(int idHook, HookProc lpfn, IntPtr hMod, uint dwThreadId);
        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool UnhookWindowsHookEx(IntPtr hhk);
        [DllImport("user32.dll")]
        public static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        public static extern IntPtr GetModuleHandle(string name);
        [DllImport("user32.dll", SetLastError = true)]
        public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
        [DllImport("user32.dll")]
        public static extern short GetAsyncKeyState(int vKey);
        [DllImport("user32.dll")]
        public static extern uint MapVirtualKey(uint uCode, uint uMapType);
        [DllImport("user32.dll")]
        public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
        [DllImport("user32.dll")]
        public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();

        public static bool IsDown(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0; }
    }

    // ------------------------------------------------------------------ 按鍵名稱 / 組合
    static class Mods
    {
        public const int Ctrl = 1, Alt = 2, Shift = 4, Win = 8;

        public static int Current()
        {
            int m = 0;
            if (Native.IsDown(0x11)) m |= Ctrl;
            if (Native.IsDown(0x12)) m |= Alt;
            if (Native.IsDown(0x10)) m |= Shift;
            if (Native.IsDown(0x5B) || Native.IsDown(0x5C)) m |= Win;
            return m;
        }

        public static int BitOf(int vk)
        {
            switch (vk)
            {
                case 0x11: case 0xA2: case 0xA3: return Ctrl;
                case 0x12: case 0xA4: case 0xA5: return Alt;
                case 0x10: case 0xA0: case 0xA1: return Shift;
                case 0x5B: case 0x5C: return Win;
            }
            return 0;
        }

        public static bool IsModifier(int vk) { return BitOf(vk) != 0; }
    }

    static class KeyNames
    {
        static readonly Dictionary<string, int> NameToVk = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        static readonly Dictionary<int, string> VkToNameMap = new Dictionary<int, string>();

        static void Add(string name, int vk, bool primary)
        {
            NameToVk[name] = vk;
            if (primary) VkToNameMap[vk] = name;
        }

        static KeyNames()
        {
            Add("Enter", 0x0D, true); Add("Return", 0x0D, false);
            Add("Tab", 0x09, true); Add("Space", 0x20, true);
            Add("Esc", 0x1B, true); Add("Escape", 0x1B, false);
            Add("Backspace", 0x08, true); Add("Delete", 0x2E, true); Add("Del", 0x2E, false);
            Add("Insert", 0x2D, true); Add("Ins", 0x2D, false);
            Add("Home", 0x24, true); Add("End", 0x23, true);
            Add("PageUp", 0x21, true); Add("PageDown", 0x22, true);
            Add("Left", 0x25, true); Add("Up", 0x26, true); Add("Right", 0x27, true); Add("Down", 0x28, true);
            Add("CapsLock", 0x14, true); Add("PrintScreen", 0x2C, true);
            Add("Ctrl", 0x11, true); Add("LCtrl", 0xA2, true); Add("RCtrl", 0xA3, true);
            Add("Alt", 0x12, true); Add("LAlt", 0xA4, true); Add("RAlt", 0xA5, true);
            Add("Shift", 0x10, true); Add("LShift", 0xA0, true); Add("RShift", 0xA1, true);
            Add("LWin", 0x5B, true); Add("RWin", 0x5C, true); Add("Apps", 0x5D, true);
            Add(",", 0xBC, true); Add(".", 0xBE, true); Add("/", 0xBF, true); Add(";", 0xBA, true);
            Add("'", 0xDE, true); Add("[", 0xDB, true); Add("]", 0xDD, true); Add("\\", 0xDC, true);
            Add("-", 0xBD, true); Add("=", 0xBB, true); Add("`", 0xC0, true);
            for (int i = 1; i <= 24; i++) Add("F" + i, 0x70 + i - 1, true);
        }

        public static int ToVk(string name)
        {
            name = name.Trim();
            if (name.Length == 1)
            {
                char c = char.ToUpperInvariant(name[0]);
                if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) return c;
            }
            int vk;
            if (NameToVk.TryGetValue(name, out vk)) return vk;
            Keys k;
            if (Enum.TryParse<Keys>(name, true, out k)) return (int)(k & Keys.KeyCode);
            throw new FormatException("不認識的按鍵名稱：「" + name + "」");
        }

        public static string ToName(int vk)
        {
            if ((vk >= 'A' && vk <= 'Z') || (vk >= '0' && vk <= '9')) return ((char)vk).ToString();
            string s;
            if (VkToNameMap.TryGetValue(vk, out s)) return s;
            return ((Keys)vk).ToString();
        }
    }

    class Combo
    {
        public int Mods;
        public int Vk;

        public int Key { get { return MakeKey(Mods, Vk); } }
        public static int MakeKey(int mods, int vk) { return (mods << 16) | (vk & 0xFFFF); }

        // 把 "Ctrl+Shift+X" 拆成修飾鍵位元與最後一個按鍵名稱
        public static string SplitMods(string text, out int mods)
        {
            if (string.IsNullOrWhiteSpace(text)) throw new FormatException("按鍵組合是空的");
            mods = 0;
            string[] parts = text.Split('+');
            for (int i = 0; i < parts.Length - 1; i++)
            {
                string low = parts[i].Trim().ToLowerInvariant();
                if (low == "ctrl" || low == "control") mods |= KeyMapper.Mods.Ctrl;
                else if (low == "alt" || low == "option") mods |= KeyMapper.Mods.Alt;
                else if (low == "shift") mods |= KeyMapper.Mods.Shift;
                else if (low == "win" || low == "windows") mods |= KeyMapper.Mods.Win;
                else throw new FormatException("「" + text + "」裡的修飾鍵「" + parts[i].Trim() + "」不認識（只能用 Ctrl / Alt / Shift / Win）");
            }
            string last = parts[parts.Length - 1].Trim();
            if (last.Length == 0) throw new FormatException("「" + text + "」最後缺少按鍵");
            return last;
        }

        public static Combo Parse(string text)
        {
            int mods;
            string last = SplitMods(text, out mods);
            Combo c = new Combo();
            c.Mods = mods;
            c.Vk = KeyNames.ToVk(last);
            if (KeyMapper.Mods.IsModifier(c.Vk)) throw new FormatException("「" + text + "」最後必須是一般按鍵（例如 Alt+C）");
            return c;
        }

        public static string ModPrefix(int mods)
        {
            StringBuilder sb = new StringBuilder();
            if ((mods & KeyMapper.Mods.Ctrl) != 0) sb.Append("Ctrl+");
            if ((mods & KeyMapper.Mods.Alt) != 0) sb.Append("Alt+");
            if ((mods & KeyMapper.Mods.Shift) != 0) sb.Append("Shift+");
            if ((mods & KeyMapper.Mods.Win) != 0) sb.Append("Win+");
            return sb.ToString();
        }

        public static string Describe(int mods, int vk)
        {
            return ModPrefix(mods) + KeyNames.ToName(vk);
        }

        public override string ToString() { return Describe(Mods, Vk); }
    }

    // ------------------------------------------------------------------ 滑鼠規則
    static class MouseButtons2
    {
        public const int Middle = 3, X1 = 4, X2 = 5;

        public static int Parse(string token)
        {
            switch (token.Trim().ToLowerInvariant())
            {
                case "middle": case "mbutton": case "中鍵": return Middle;
                case "x1": case "xbutton1": case "back": case "mouse4": return X1;
                case "x2": case "xbutton2": case "forward": case "mouse5": return X2;
            }
            return -1;
        }

        public static string Name(int b)
        {
            if (b == Middle) return "中鍵";
            if (b == X1) return "側鍵X1";
            if (b == X2) return "側鍵X2";
            return "?";
        }

        public static string Describe(int mods, int b) { return Combo.ModPrefix(mods) + Name(b); }
    }

    class MouseRule
    {
        public int FromButton, FromMods;
        public bool ToIsMouse;
        public int ToButton, ToMods;
        public Combo ToKey;
        public List<string> Processes = new List<string>();
        public string TitleStartsWith, TitleContains;

        public string ToText
        {
            get { return ToIsMouse ? MouseButtons2.Describe(ToMods, ToButton) : ToKey.ToString(); }
        }

        public bool Matches(int button, int mods, string proc, string title)
        {
            if (button != FromButton || mods != FromMods) return false;
            if (Processes.Count > 0)
            {
                bool ok = false;
                foreach (string p in Processes)
                {
                    string want = p.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) ? p : p + ".exe";
                    if (string.Equals(want, proc, StringComparison.OrdinalIgnoreCase)) { ok = true; break; }
                }
                if (!ok) return false;
            }
            if (!string.IsNullOrEmpty(TitleStartsWith) && !(title ?? "").StartsWith(TitleStartsWith, StringComparison.OrdinalIgnoreCase)) return false;
            if (!string.IsNullOrEmpty(TitleContains) && (title ?? "").IndexOf(TitleContains, StringComparison.OrdinalIgnoreCase) < 0) return false;
            return true;
        }

        public static MouseRule Parse(Dictionary<string, object> m, int idx)
        {
            object from, to, v;
            if (!m.TryGetValue("from", out from) || from == null || !m.TryGetValue("to", out to) || to == null)
                throw new FormatException("mouseMappings 第 " + idx + " 筆需要 from 和 to");
            MouseRule r = new MouseRule();

            int mods;
            string last = Combo.SplitMods(from.ToString(), out mods);
            r.FromButton = MouseButtons2.Parse(last);
            r.FromMods = mods;
            if (r.FromButton < 0)
                throw new FormatException("mouseMappings 第 " + idx + " 筆的 from「" + from + "」只能是 Middle / X1 / X2（可加修飾鍵）");

            last = Combo.SplitMods(to.ToString(), out mods);
            int tb = MouseButtons2.Parse(last);
            if (tb > 0) { r.ToIsMouse = true; r.ToButton = tb; r.ToMods = mods; }
            else r.ToKey = Combo.Parse(to.ToString());

            if (m.TryGetValue("processes", out v) && v != null)
            {
                if (v is string) r.Processes.Add((string)v);
                else if (v is IEnumerable) foreach (object p in (IEnumerable)v) r.Processes.Add(Convert.ToString(p));
            }
            if (m.TryGetValue("titleStartsWith", out v) && v != null) r.TitleStartsWith = v.ToString();
            if (m.TryGetValue("titleContains", out v) && v != null) r.TitleContains = v.ToString();
            return r;
        }
    }

    // ------------------------------------------------------------------ 設定檔
    class Config
    {
        public string Osd = "combos";          // off / mapped / combos / all
        public int OsdDurationMs = 1500;
        public string OsdPosition = "bottomRight";
        public Dictionary<int, Combo> Map = new Dictionary<int, Combo>();
        public int RuleCount;
        public List<MouseRule> MouseRules = new List<MouseRule>();

        public MouseRule FindMouseRule(int button, int mods, string proc, string title)
        {
            foreach (MouseRule r in MouseRules)
                if (r.Matches(button, mods, proc, title)) return r;
            return null;
        }

        public const string DefaultJson =
@"{
  ""說明"": ""存檔後會自動套用。from 可以寫一個或多個按鍵組合（陣列），to 是要送出的組合。修飾鍵寫法：Ctrl / Alt / Shift / Win，例如 Alt+Shift+Z。"",
  ""osd"": ""combos"",
  ""osd說明"": ""畫面浮動提示：off=不顯示、mapped=只顯示有轉換的、combos=有 Ctrl/Alt/Win 的組合都顯示、all=每個按鍵都顯示"",
  ""osdDurationMs"": 1500,
  ""osdPosition"": ""bottomRight"",
  ""osdPosition說明"": ""bottomRight / bottomCenter / topRight / topCenter"",
  ""mappings"": [
    { ""from"": [""Alt+C"", ""Win+C""], ""to"": ""Ctrl+C"", ""note"": ""複製"" },
    { ""from"": [""Alt+V"", ""Win+V""], ""to"": ""Ctrl+V"", ""note"": ""貼上"" },
    { ""from"": [""Alt+X"", ""Win+X""], ""to"": ""Ctrl+X"", ""note"": ""剪下"" },
    { ""from"": [""Alt+A"", ""Win+A""], ""to"": ""Ctrl+A"", ""note"": ""全選"" },
    { ""from"": [""Alt+Z"", ""Win+Z""], ""to"": ""Ctrl+Z"", ""note"": ""復原"" },
    { ""from"": [""Alt+Shift+Z"", ""Win+Shift+Z""], ""to"": ""Ctrl+Y"", ""note"": ""重做（Mac 的 Cmd+Shift+Z）"" },
    { ""from"": [""Alt+S"", ""Win+S""], ""to"": ""Ctrl+S"", ""note"": ""儲存"" },
    { ""from"": [""Alt+F"", ""Win+F""], ""to"": ""Ctrl+F"", ""note"": ""尋找"" }
  ],
  ""mouseMappings說明"": ""滑鼠按鍵對應。from 可用 Middle / X1 / X2（可加修飾鍵）；to 可以是滑鼠鍵（如 Shift+Middle）或鍵盤組合（如 Ctrl+Shift+V）。processes 限定游標底下視窗的程式；可再加 titleStartsWith / titleContains 限定視窗標題。"",
  ""mouseMappings"": [
    { ""from"": ""Middle"", ""to"": ""Shift+Middle"", ""processes"": [""herdr-app.exe""], ""note"": ""herdr 桌面版：中鍵 → Shift+中鍵（貼上）"" }
  ]
}
";

        public static Config Load(string path)
        {
            if (!File.Exists(path)) File.WriteAllText(path, DefaultJson, new UTF8Encoding(true));
            string text = File.ReadAllText(path, Encoding.UTF8);
            JavaScriptSerializer js = new JavaScriptSerializer();
            Dictionary<string, object> root;
            try { root = js.DeserializeObject(text) as Dictionary<string, object>; }
            catch (Exception ex) { throw new FormatException("keymap.json 的 JSON 格式錯誤：" + ex.Message); }
            if (root == null) throw new FormatException("keymap.json 最外層必須是 { ... }");

            Config c = new Config();
            object v;
            if (root.TryGetValue("osd", out v) && v != null) c.Osd = v.ToString().ToLowerInvariant();
            if (root.TryGetValue("osdDurationMs", out v) && v != null) c.OsdDurationMs = Convert.ToInt32(v);
            if (root.TryGetValue("osdPosition", out v) && v != null) c.OsdPosition = v.ToString();

            if (!root.TryGetValue("mappings", out v) || !(v is IEnumerable) || v is string)
                throw new FormatException("keymap.json 缺少 mappings 陣列");

            int idx = 0;
            foreach (object item in (IEnumerable)v)
            {
                idx++;
                Dictionary<string, object> m = item as Dictionary<string, object>;
                if (m == null) throw new FormatException("mappings 第 " + idx + " 筆不是 { ... }");
                object from, to;
                if (!m.TryGetValue("from", out from) || !m.TryGetValue("to", out to) || to == null)
                    throw new FormatException("mappings 第 " + idx + " 筆需要 from 和 to");
                Combo target = Combo.Parse(to.ToString());
                List<string> froms = new List<string>();
                if (from is string) froms.Add((string)from);
                else if (from is IEnumerable) foreach (object f in (IEnumerable)from) froms.Add(Convert.ToString(f));
                foreach (string f in froms)
                {
                    Combo src = Combo.Parse(f);
                    c.Map[src.Key] = target;
                    c.RuleCount++;
                }
            }

            if (root.TryGetValue("mouseMappings", out v) && v != null)
            {
                if (!(v is IEnumerable) || v is string) throw new FormatException("mouseMappings 必須是陣列");
                idx = 0;
                foreach (object item in (IEnumerable)v)
                {
                    idx++;
                    Dictionary<string, object> m = item as Dictionary<string, object>;
                    if (m == null) throw new FormatException("mouseMappings 第 " + idx + " 筆不是 { ... }");
                    c.MouseRules.Add(MouseRule.Parse(m, idx));
                }
            }
            return c;
        }
    }

    // ------------------------------------------------------------------ 事件
    enum EventKind { Plain, Modifier, Combo, Mapped, Mouse }

    class KeyEvent
    {
        public DateTime Time;
        public bool Injected;
        public EventKind Kind;
        public string Received;
        public string Sent;
        public string Window; // 滑鼠事件：游標底下的程式與標題
    }

    // ------------------------------------------------------------------ 鍵盤 hook
    class KeyboardHook : IDisposable
    {
        static readonly UIntPtr Magic = new UIntPtr(0x4B4D4150u); // 自己注入的事件標記
        const int VK_MASK = 0xE8;                                  // 未指派的鍵，用來避免 Alt 選單 / 開始功能表被觸發
        static readonly int[] PhysicalModVks = { 0xA2, 0xA3, 0xA4, 0xA5, 0xA0, 0xA1, 0x5B, 0x5C };

        readonly Native.HookProc proc;      // 保留參考避免被 GC
        readonly Native.HookProc mouseProc;
        IntPtr hook = IntPtr.Zero;
        IntPtr mouseHook = IntPtr.Zero;
        readonly HashSet<int> downKeys = new HashSet<int>();
        readonly HashSet<int> swallowed = new HashSet<int>();
        // 滑鼠鍵按下時已轉換 → 放開時要送的事件（空清單 = 只吞掉）
        readonly Dictionary<int, List<Native.INPUT>> pendingMouseUp = new Dictionary<int, List<Native.INPUT>>();
        readonly Dictionary<uint, string> procNames = new Dictionary<uint, string>();

        public volatile Config Config;
        public volatile bool Paused;
        public event Action<KeyEvent> KeyObserved;
        // 注入一律延到 hook 回呼返回之後才做。
        // 原因（已實測）：在低階 hook 回呼內呼叫 SendInput，注入的事件要再經過本程式自己的 hook，
        // 但本執行緒正卡在回呼裡 → 互等到 hook 逾時（約 300ms）。逾時後系統把原始事件照常往下傳，
        // 「return 1 吞掉」失效，應用程式會同時收到原始與注入的事件（重複）；逾時太多次 Windows 還會悄悄移除 hook。
        // 文件：https://learn.microsoft.com/windows/win32/winmsg/lowlevelmouseproc （Remarks：timeout）
        public Action<Action> Defer;

        void SendLater(List<Native.INPUT> ev)
        {
            if (ev.Count == 0) return;
            Defer(delegate { Send(ev); });
        }

        public KeyboardHook(Config cfg)
        {
            Config = cfg;
            proc = HookCallback;
            mouseProc = MouseCallback;
        }

        public void Install()
        {
            IntPtr hmod = Native.GetModuleHandle(null);
            hook = Native.SetWindowsHookEx(Native.WH_KEYBOARD_LL, proc, hmod, 0);
            if (hook == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            mouseHook = Native.SetWindowsHookEx(Native.WH_MOUSE_LL, mouseProc, hmod, 0);
            if (mouseHook == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        }

        public void Dispose()
        {
            if (hook != IntPtr.Zero) { Native.UnhookWindowsHookEx(hook); hook = IntPtr.Zero; }
            if (mouseHook != IntPtr.Zero) { Native.UnhookWindowsHookEx(mouseHook); mouseHook = IntPtr.Zero; }
        }

        IntPtr MouseCallback(int nCode, IntPtr wParam, IntPtr lParam)
        {
            if (nCode >= 0)
            {
                int msg = wParam.ToInt32();
                // 滑鼠移動事件非常頻繁，只處理中鍵/側鍵，其他立即放行
                if (msg == Native.WM_MBUTTONDOWN || msg == Native.WM_MBUTTONUP ||
                    msg == Native.WM_XBUTTONDOWN || msg == Native.WM_XBUTTONUP)
                {
                    Native.MSLLHOOKSTRUCT ms = (Native.MSLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(Native.MSLLHOOKSTRUCT));
                    if (ms.dwExtraInfo != Magic)
                    {
                        bool down = msg == Native.WM_MBUTTONDOWN || msg == Native.WM_XBUTTONDOWN;
                        int button = (msg == Native.WM_MBUTTONDOWN || msg == Native.WM_MBUTTONUP)
                            ? MouseButtons2.Middle
                            : ((ms.mouseData >> 16) == 1 ? MouseButtons2.X1 : MouseButtons2.X2);
                        bool injected = (ms.flags & Native.LLMHF_INJECTED) != 0;

                        if (down)
                        {
                            int mods = Mods.Current();
                            string procName, title;
                            GetWindowInfo(ms.pt, out procName, out title);
                            string recv = MouseButtons2.Describe(mods, button);
                            string win = procName + "  「" + title + "」";
                            Config cfg = Config;
                            MouseRule rule = (!Paused && cfg != null) ? cfg.FindMouseRule(button, mods, procName, title) : null;
                            if (rule != null)
                            {
                                List<Native.INPUT> post = new List<Native.INPUT>();
                                if (rule.ToIsMouse)
                                {
                                    List<Native.INPUT> pre = new List<Native.INPUT>();
                                    BuildModWrap(rule.ToMods, pre, post);
                                    pre.Add(MouseBtn(rule.ToButton, false));
                                    post.Insert(0, MouseBtn(rule.ToButton, true)); // 放開時：先放滑鼠鍵，再還原修飾鍵
                                    SendLater(pre);
                                }
                                else
                                {
                                    SendLater(BuildCombo(rule.ToKey));
                                }
                                pendingMouseUp[button] = post;
                                RaiseFull(injected, EventKind.Mapped, recv, rule.ToText, win);
                                return (IntPtr)1;
                            }
                            RaiseFull(injected, EventKind.Mouse, recv, null, win);
                        }
                        else
                        {
                            List<Native.INPUT> post;
                            if (pendingMouseUp.TryGetValue(button, out post))
                            {
                                pendingMouseUp.Remove(button);
                                SendLater(post);
                                return (IntPtr)1;
                            }
                        }
                    }
                }
            }
            return Native.CallNextHookEx(mouseHook, nCode, wParam, lParam);
        }

        void GetWindowInfo(Native.POINT pt, out string procName, out string title)
        {
            IntPtr h = Native.WindowFromPoint(pt);
            IntPtr root = h == IntPtr.Zero ? IntPtr.Zero : Native.GetAncestor(h, 2); // GA_ROOT
            if (root == IntPtr.Zero) root = h;
            // InternalGetWindowText 不會對目標視窗送訊息，視窗當掉也不會卡住 hook
            StringBuilder sb = new StringBuilder(512);
            if (root != IntPtr.Zero) Native.InternalGetWindowText(root, sb, sb.Capacity);
            title = sb.ToString();
            uint pid = 0;
            if (root != IntPtr.Zero) Native.GetWindowThreadProcessId(root, out pid);
            procName = ProcName(pid);
        }

        string ProcName(uint pid)
        {
            if (pid == 0) return "?";
            string name;
            if (procNames.TryGetValue(pid, out name)) return name;
            try { using (Process p = Process.GetProcessById((int)pid)) name = p.ProcessName + ".exe"; }
            catch { name = "?"; }
            if (procNames.Count > 200) procNames.Clear(); // PID 會被重用，偶爾清掉
            procNames[pid] = name;
            return name;
        }

        IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
        {
            if (nCode >= 0)
            {
                Native.KBDLLHOOKSTRUCT kb = (Native.KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(Native.KBDLLHOOKSTRUCT));
                if (kb.dwExtraInfo != Magic)
                {
                    int msg = wParam.ToInt32();
                    int vk = (int)kb.vkCode;
                    bool injected = (kb.flags & Native.LLKHF_INJECTED) != 0;

                    if (msg == Native.WM_KEYDOWN || msg == Native.WM_SYSKEYDOWN)
                    {
                        bool repeat = !downKeys.Add(vk);
                        if (Mods.IsModifier(vk))
                        {
                            if (!repeat) Raise(injected, EventKind.Modifier, KeyNames.ToName(vk) + "（單按）", null);
                        }
                        else
                        {
                            int mods = Mods.Current();
                            string recv = Combo.Describe(mods, vk);
                            Combo target;
                            Config cfg = Config;
                            if (!Paused && cfg != null && cfg.Map.TryGetValue(Combo.MakeKey(mods, vk), out target))
                            {
                                swallowed.Add(vk);
                                SendLater(BuildCombo(target));
                                if (!repeat) Raise(injected, EventKind.Mapped, recv, target.ToString());
                                return (IntPtr)1; // 吞掉原本的按鍵
                            }
                            if (!repeat)
                            {
                                bool isCombo = (mods & (Mods.Ctrl | Mods.Alt | Mods.Win)) != 0;
                                Raise(injected, isCombo ? EventKind.Combo : EventKind.Plain, recv, null);
                            }
                        }
                    }
                    else if (msg == Native.WM_KEYUP || msg == Native.WM_SYSKEYUP)
                    {
                        downKeys.Remove(vk);
                        if (swallowed.Remove(vk)) return (IntPtr)1;
                    }
                }
            }
            return Native.CallNextHookEx(hook, nCode, wParam, lParam);
        }

        void Raise(bool injected, EventKind kind, string recv, string sent)
        {
            RaiseFull(injected, kind, recv, sent, null);
        }

        void RaiseFull(bool injected, EventKind kind, string recv, string sent, string window)
        {
            Action<KeyEvent> h = KeyObserved;
            if (h == null) return;
            KeyEvent e = new KeyEvent();
            e.Time = DateTime.Now; e.Injected = injected; e.Kind = kind; e.Received = recv; e.Sent = sent; e.Window = window;
            h(e);
        }

        // 產生「把修飾鍵調整成 targetMods」的前置事件，以及之後還原的後置事件
        static void BuildModWrap(int targetMods, List<Native.INPUT> pre, List<Native.INPUT> post)
        {
            List<int> released = new List<int>();
            foreach (int vk in PhysicalModVks)
                if (Native.IsDown(vk) && (targetMods & Mods.BitOf(vk)) == 0) released.Add(vk);

            int held = Mods.Current();
            List<int> pressed = new List<int>();
            if ((targetMods & Mods.Ctrl) != 0 && (held & Mods.Ctrl) == 0) pressed.Add(0xA2);
            if ((targetMods & Mods.Alt) != 0 && (held & Mods.Alt) == 0) pressed.Add(0xA4);
            if ((targetMods & Mods.Shift) != 0 && (held & Mods.Shift) == 0) pressed.Add(0xA0);
            if ((targetMods & Mods.Win) != 0 && (held & Mods.Win) == 0) pressed.Add(0x5B);

            bool needMask = false;
            foreach (int r in released) if (Mods.BitOf(r) == Mods.Alt || Mods.BitOf(r) == Mods.Win) needMask = true;

            if (needMask) { pre.Add(Key(VK_MASK, false)); pre.Add(Key(VK_MASK, true)); }
            foreach (int r in released) pre.Add(Key(r, true));
            foreach (int p in pressed) pre.Add(Key(p, false));

            for (int i = pressed.Count - 1; i >= 0; i--) post.Add(Key(pressed[i], true));
            foreach (int r in released) post.Add(Key(r, false)); // 使用者仍按著，還原狀態
            if (needMask) { post.Add(Key(VK_MASK, false)); post.Add(Key(VK_MASK, true)); }
        }

        // 在 hook 回呼內「依當下的修飾鍵狀態」組好要送的事件，送出則延到回呼返回後
        static List<Native.INPUT> BuildCombo(Combo to)
        {
            List<Native.INPUT> pre = new List<Native.INPUT>();
            List<Native.INPUT> post = new List<Native.INPUT>();
            BuildModWrap(to.Mods, pre, post);
            pre.Add(Key(to.Vk, false));
            pre.Add(Key(to.Vk, true));
            pre.AddRange(post);
            return pre;
        }

        static void Send(List<Native.INPUT> ev)
        {
            if (ev.Count == 0) return;
            Native.INPUT[] arr = ev.ToArray();
            Native.SendInput((uint)arr.Length, arr, Marshal.SizeOf(typeof(Native.INPUT)));
        }

        static Native.INPUT MouseBtn(int button, bool up)
        {
            Native.INPUT i = new Native.INPUT();
            i.type = Native.INPUT_MOUSE;
            if (button == MouseButtons2.Middle)
            {
                i.u.mi.dwFlags = up ? Native.MOUSEEVENTF_MIDDLEUP : Native.MOUSEEVENTF_MIDDLEDOWN;
            }
            else
            {
                i.u.mi.dwFlags = up ? Native.MOUSEEVENTF_XUP : Native.MOUSEEVENTF_XDOWN;
                i.u.mi.mouseData = button == MouseButtons2.X1 ? 1u : 2u;
            }
            i.u.mi.dwExtraInfo = Magic;
            return i;
        }

        static bool IsExtended(int vk)
        {
            return vk == 0xA3 || vk == 0xA5 || vk == 0x5B || vk == 0x5C || vk == 0x5D ||
                   (vk >= 0x21 && vk <= 0x28) || vk == 0x2D || vk == 0x2E || vk == 0x6F || vk == 0x90;
        }

        static Native.INPUT Key(int vk, bool up)
        {
            Native.INPUT i = new Native.INPUT();
            i.type = Native.INPUT_KEYBOARD;
            i.u.ki.wVk = (ushort)vk;
            i.u.ki.wScan = (ushort)Native.MapVirtualKey((uint)vk, 0);
            i.u.ki.dwFlags = (up ? Native.KEYEVENTF_KEYUP : 0) | (IsExtended(vk) ? Native.KEYEVENTF_EXTENDEDKEY : 0);
            i.u.ki.dwExtraInfo = Magic;
            return i;
        }
    }

    // ------------------------------------------------------------------ OSD 浮動提示
    class OsdForm : Form
    {
        readonly Label label;
        readonly System.Windows.Forms.Timer hideTimer;
        bool shown;

        public OsdForm()
        {
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            BackColor = Color.FromArgb(32, 32, 32);
            Opacity = 0.88;
            label = new Label();
            label.AutoSize = true;
            label.Font = new Font("Microsoft JhengHei UI", 18f, FontStyle.Bold);
            label.ForeColor = Color.White;
            label.Location = new Point(14, 8);
            Controls.Add(label);
            hideTimer = new System.Windows.Forms.Timer();
            hideTimer.Tick += delegate { hideTimer.Stop(); Native.ShowWindow(Handle, 0); shown = false; };
            CreateHandle();
        }

        protected override bool ShowWithoutActivation { get { return true; } }

        protected override CreateParams CreateParams
        {
            get
            {
                CreateParams cp = base.CreateParams;
                // NOACTIVATE | TOOLWINDOW | TRANSPARENT(滑鼠穿透) | TOPMOST
                cp.ExStyle |= 0x08000000 | 0x80 | 0x20 | 0x8;
                return cp;
            }
        }

        public void ShowText(string text, Color color, int ms, string position)
        {
            label.Text = text;
            label.ForeColor = color;
            Size sz = label.PreferredSize;
            int w = sz.Width + 28, h = sz.Height + 16;
            Rectangle wa = Screen.PrimaryScreen.WorkingArea;
            int x, y;
            string pos = (position ?? "").ToLowerInvariant();
            if (pos == "topcenter") { x = wa.Left + (wa.Width - w) / 2; y = wa.Top + 24; }
            else if (pos == "topright") { x = wa.Right - w - 24; y = wa.Top + 24; }
            else if (pos == "bottomcenter") { x = wa.Left + (wa.Width - w) / 2; y = wa.Bottom - h - 24; }
            else { x = wa.Right - w - 24; y = wa.Bottom - h - 24; }
            // HWND_TOPMOST, SWP_NOACTIVATE | SWP_SHOWWINDOW
            Native.SetWindowPos(Handle, new IntPtr(-1), x, y, w, h, 0x0010 | 0x0040);
            if (!shown) { Native.ShowWindow(Handle, 4); shown = true; } // SW_SHOWNOACTIVATE
            hideTimer.Stop();
            hideTimer.Interval = Math.Max(200, ms);
            hideTimer.Start();
        }
    }

    // ------------------------------------------------------------------ 監看視窗
    class MonitorForm : Form
    {
        readonly ListView list;
        readonly CheckBox chkPlain;
        readonly CheckBox chkTop;
        readonly Label status;
        const int MaxRows = 500;

        public MonitorForm()
        {
            Text = "KeyMapper 按鍵監看";
            Size = new Size(900, 460);
            StartPosition = FormStartPosition.CenterScreen;
            Font = new Font("Microsoft JhengHei UI", 10f);

            list = new ListView();
            list.Dock = DockStyle.Fill;
            list.View = View.Details;
            list.FullRowSelect = true;
            list.GridLines = true;
            list.Columns.Add("時間", 100);
            list.Columns.Add("來源", 70);
            list.Columns.Add("收到", 170);
            list.Columns.Add("送出", 170);
            list.Columns.Add("視窗（滑鼠事件）", 320);

            Panel top = new Panel();
            top.Dock = DockStyle.Top;
            top.Height = 64;

            status = new Label();
            status.AutoSize = true;
            status.Location = new Point(8, 6);

            chkPlain = new CheckBox();
            chkPlain.Text = "也記錄一般按鍵（打字）";
            chkPlain.AutoSize = true;
            chkPlain.Location = new Point(8, 34);

            chkTop = new CheckBox();
            chkTop.Text = "視窗置頂";
            chkTop.AutoSize = true;
            chkTop.Location = new Point(230, 34);
            chkTop.CheckedChanged += delegate { TopMost = chkTop.Checked; };

            Button clear = new Button();
            clear.Text = "清除";
            clear.AutoSize = true;
            clear.Location = new Point(340, 30);
            clear.Click += delegate { list.Items.Clear(); };

            top.Controls.Add(status);
            top.Controls.Add(chkPlain);
            top.Controls.Add(chkTop);
            top.Controls.Add(clear);

            Controls.Add(list);
            Controls.Add(top);
            CreateHandle();
        }

        public void SetStatus(string text) { status.Text = text; }

        public void AddEvent(KeyEvent e)
        {
            if (e.Kind == EventKind.Plain && !chkPlain.Checked) return;
            ListViewItem item = new ListViewItem(new string[] {
                e.Time.ToString("HH:mm:ss.fff"),
                e.Injected ? "注入/遠端" : "實體鍵盤",
                e.Received,
                e.Sent ?? (e.Kind == EventKind.Modifier ? "" : "（原樣通過）"),
                e.Window ?? ""
            });
            if (e.Kind == EventKind.Mapped) item.ForeColor = Color.ForestGreen;
            else if (e.Kind == EventKind.Modifier) item.ForeColor = Color.Gray;
            list.Items.Insert(0, item);
            while (list.Items.Count > MaxRows) list.Items.RemoveAt(list.Items.Count - 1);
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; Hide(); }
            base.OnFormClosing(e);
        }
    }

    // ------------------------------------------------------------------ 主程式（系統匣）
    class App : ApplicationContext
    {
        readonly string configPath;
        readonly NotifyIcon tray;
        readonly MonitorForm monitor;
        readonly OsdForm osd;
        readonly KeyboardHook hook;
        readonly FileSystemWatcher watcher;
        readonly System.Windows.Forms.Timer reloadTimer;
        readonly Icon iconOn, iconOff;
        readonly ToolStripMenuItem miPause, miAutoStart;
        readonly Dictionary<string, ToolStripMenuItem> osdItems = new Dictionary<string, ToolStripMenuItem>();
        Config cfg;
        string osdMode;

        const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        const string RunName = "KeyMapper";

        public App()
        {
            configPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "keymap.json");
            iconOn = MakeIcon(Color.FromArgb(0, 120, 212));
            iconOff = MakeIcon(Color.Gray);

            monitor = new MonitorForm();
            monitor.Icon = iconOn;
            osd = new OsdForm();

            try { cfg = Config.Load(configPath); }
            catch (Exception ex)
            {
                MessageBox.Show("設定檔載入失敗，先以空規則啟動：\n" + ex.Message, "KeyMapper", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                cfg = new Config();
            }
            osdMode = cfg.Osd;

            hook = new KeyboardHook(cfg);
            hook.KeyObserved += OnKey;
            // hook 回呼與 UI 在同一執行緒；BeginInvoke 讓注入在回呼返回後才執行
            hook.Defer = delegate (Action a) { monitor.BeginInvoke(a); };

            // 系統匣選單
            ContextMenuStrip menu = new ContextMenuStrip();
            menu.Items.Add("顯示按鍵監看視窗", null, delegate { ShowMonitor(); });
            miPause = new ToolStripMenuItem("暫停對應", null, delegate { SetPaused(!hook.Paused); });
            menu.Items.Add(miPause);

            ToolStripMenuItem miOsd = new ToolStripMenuItem("畫面浮動提示 (OSD)");
            AddOsdItem(miOsd, "off", "關閉");
            AddOsdItem(miOsd, "mapped", "只顯示有轉換的");
            AddOsdItem(miOsd, "combos", "組合鍵都顯示");
            AddOsdItem(miOsd, "all", "所有按鍵都顯示");
            menu.Items.Add(miOsd);

            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("編輯設定檔 (keymap.json)", null, delegate { EditConfig(); });
            menu.Items.Add("重新載入設定", null, delegate { Reload(true); });
            miAutoStart = new ToolStripMenuItem("開機自動執行", null, delegate { ToggleAutoStart(); });
            miAutoStart.Checked = IsAutoStart();
            menu.Items.Add(miAutoStart);
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("結束", null, delegate { ExitThread(); });

            tray = new NotifyIcon();
            tray.Icon = iconOn;
            tray.ContextMenuStrip = menu;
            tray.DoubleClick += delegate { ShowMonitor(); };
            tray.Visible = true;

            // 設定檔存檔後自動重新載入
            reloadTimer = new System.Windows.Forms.Timer();
            reloadTimer.Interval = 400;
            reloadTimer.Tick += delegate { reloadTimer.Stop(); Reload(true); };
            watcher = new FileSystemWatcher(Path.GetDirectoryName(configPath), Path.GetFileName(configPath));
            watcher.SynchronizingObject = monitor;
            watcher.NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.Size;
            FileSystemEventHandler onChange = delegate { reloadTimer.Stop(); reloadTimer.Start(); };
            watcher.Changed += onChange;
            watcher.Created += onChange;
            watcher.Renamed += delegate { reloadTimer.Stop(); reloadTimer.Start(); };
            watcher.EnableRaisingEvents = true;

            try { hook.Install(); }
            catch (Exception ex)
            {
                MessageBox.Show("無法安裝鍵盤 hook：" + ex.Message, "KeyMapper", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }

            UpdateStatus();
            Log("KeyMapper 啟動，鍵盤規則 " + cfg.RuleCount + " 條、滑鼠規則 " + cfg.MouseRules.Count + " 條");
            tray.ShowBalloonTip(2500, "KeyMapper 已啟動", "已載入鍵盤 " + cfg.RuleCount + " 條、滑鼠 " + cfg.MouseRules.Count + " 條規則。雙擊圖示可看按鍵監看視窗。", ToolTipIcon.Info);
        }

        void AddOsdItem(ToolStripMenuItem parent, string mode, string text)
        {
            ToolStripMenuItem mi = new ToolStripMenuItem(text, null, delegate { osdMode = mode; UpdateOsdChecks(); });
            parent.DropDownItems.Add(mi);
            osdItems[mode] = mi;
            UpdateOsdChecks();
        }

        void UpdateOsdChecks()
        {
            foreach (KeyValuePair<string, ToolStripMenuItem> kv in osdItems) kv.Value.Checked = kv.Key == osdMode;
        }

        void Log(string line)
        {
            try
            {
                string path = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "keymapper.log");
                FileInfo fi = new FileInfo(path);
                if (fi.Exists && fi.Length > 1024 * 1024) fi.Delete();
                File.AppendAllText(path, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + "  " + line + Environment.NewLine, Encoding.UTF8);
            }
            catch { }
        }

        void OnKey(KeyEvent e)
        {
            // hook 回呼要盡快返回，UI 更新排到之後做
            monitor.BeginInvoke((MethodInvoker)delegate
            {
                monitor.AddEvent(e);
                if (e.Kind != EventKind.Plain) // 一般打字不寫進記錄檔
                    Log((e.Injected ? "[注入] " : "[實體] ") + e.Kind + "  " + e.Received + "  →  " + (e.Sent ?? "(原樣通過)") + (e.Window != null ? "  @ " + e.Window : ""));
                bool show;
                switch (osdMode)
                {
                    case "off": show = false; break;
                    case "mapped": show = e.Kind == EventKind.Mapped; break;
                    case "all": show = true; break;
                    default: show = e.Kind == EventKind.Mapped || e.Kind == EventKind.Combo; break; // 沒轉換的滑鼠鍵只在 all 顯示
                }
                if (!show) return;
                if (e.Kind == EventKind.Mapped)
                    osd.ShowText(e.Received + "  →  " + e.Sent, Color.FromArgb(120, 220, 120), cfg.OsdDurationMs, cfg.OsdPosition);
                else
                    osd.ShowText(e.Received, Color.White, cfg.OsdDurationMs, cfg.OsdPosition);
            });
        }

        void Reload(bool notify)
        {
            try
            {
                Config c = Config.Load(configPath);
                cfg = c;
                hook.Config = c;
                osdMode = c.Osd;
                UpdateOsdChecks();
                UpdateStatus();
                Log("設定已載入：鍵盤 " + c.RuleCount + " 條、滑鼠 " + c.MouseRules.Count + " 條");
                if (notify) tray.ShowBalloonTip(1500, "KeyMapper", "設定已重新載入：鍵盤 " + c.RuleCount + " 條、滑鼠 " + c.MouseRules.Count + " 條", ToolTipIcon.Info);
            }
            catch (Exception ex)
            {
                Log("設定檔錯誤：" + ex.Message);
                tray.ShowBalloonTip(5000, "KeyMapper 設定檔有錯，沿用舊設定", ex.Message, ToolTipIcon.Error);
            }
        }

        void SetPaused(bool paused)
        {
            hook.Paused = paused;
            miPause.Checked = paused;
            tray.Icon = paused ? iconOff : iconOn;
            UpdateStatus();
        }

        void UpdateStatus()
        {
            string s = (hook.Paused ? "已暫停（只監看，不轉換）" : "對應中") + "　鍵盤規則 " + cfg.RuleCount + " 條、滑鼠規則 " + cfg.MouseRules.Count + " 條";
            string tip = "KeyMapper - " + s;
            tray.Text = tip.Length > 63 ? tip.Substring(0, 63) : tip;
            monitor.SetStatus(s + "　設定檔：" + configPath);
        }

        void ShowMonitor()
        {
            monitor.Show();
            if (monitor.WindowState == FormWindowState.Minimized) monitor.WindowState = FormWindowState.Normal;
            monitor.Activate();
        }

        void EditConfig()
        {
            if (!File.Exists(configPath)) File.WriteAllText(configPath, Config.DefaultJson, new UTF8Encoding(true));
            try { Process.Start("notepad.exe", "\"" + configPath + "\""); }
            catch (Exception ex) { MessageBox.Show(ex.Message, "KeyMapper"); }
        }

        static bool IsAutoStart()
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RunKey, false))
                return k != null && k.GetValue(RunName) != null;
        }

        void ToggleAutoStart()
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RunKey, true))
            {
                if (k == null) return;
                if (k.GetValue(RunName) != null) k.DeleteValue(RunName, false);
                else k.SetValue(RunName, "\"" + Application.ExecutablePath + "\"");
            }
            miAutoStart.Checked = IsAutoStart();
        }

        static Icon MakeIcon(Color bg)
        {
            Bitmap bmp = new Bitmap(32, 32);
            using (Graphics g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                using (Brush b = new SolidBrush(bg)) g.FillEllipse(b, 1, 1, 30, 30);
                using (Font f = new Font("Segoe UI", 17f, FontStyle.Bold, GraphicsUnit.Pixel))
                using (StringFormat sf = new StringFormat())
                {
                    sf.Alignment = StringAlignment.Center;
                    sf.LineAlignment = StringAlignment.Center;
                    g.DrawString("K", f, Brushes.White, new RectangleF(0, 0, 32, 33), sf);
                }
            }
            return Icon.FromHandle(bmp.GetHicon());
        }

        protected override void ExitThreadCore()
        {
            hook.Dispose();
            watcher.Dispose();
            tray.Visible = false;
            tray.Dispose();
            osd.Dispose();
            monitor.Dispose();
            base.ExitThreadCore();
        }
    }

    static class Program
    {
        [STAThread]
        static void Main()
        {
            bool created;
            using (Mutex mutex = new Mutex(true, "KeyMapper_SingleInstance_v1", out created))
            {
                if (!created)
                {
                    MessageBox.Show("KeyMapper 已經在執行中（請看右下角系統匣）。", "KeyMapper");
                    return;
                }
                try { Native.SetProcessDPIAware(); } catch { }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new App());
            }
        }
    }
}
