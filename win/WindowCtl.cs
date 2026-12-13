using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;

namespace WindowCtl
{
    [StructLayout(LayoutKind.Sequential)]
    public struct POINT
    {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    public sealed class WinInfo
    {
        public long Hwnd;
        public int Pid;
        public string Process = "";
        public string Title = "";
        public string ClassName = "";
        public bool Visible;
        public bool Minimized;
        public bool Maximized;
        public int Left;
        public int Top;
        public int Width;
        public int Height;
        public int Z;

        public string Line()
        {
            string state = Visible ? "shown" : "hidden";
            if (Minimized) state = state + "/min";
            if (Maximized) state = state + "/max";
            return string.Concat(
                "0x", Hwnd.ToString("X"), " | ", Pid.ToString(), " | ", Process,
                " | ", ClassName, " | ", state,
                " | ", Left.ToString(), ",", Top.ToString(), " ", Width.ToString(), "x", Height.ToString(),
                " | ", Title);
        }
    }

    public static class Ctrl
    {
        private delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumProc cb, IntPtr l);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")]
        private static extern bool IsIconic(IntPtr h);
        [DllImport("user32.dll")]
        private static extern bool IsZoomed(IntPtr h);
        [DllImport("user32.dll")]
        private static extern bool IsWindow(IntPtr h);
        [DllImport("user32.dll")]
        private static extern bool GetWindowRect(IntPtr h, out RECT r);
        [DllImport("user32.dll")]
        private static extern bool GetClientRect(IntPtr h, out RECT r);
        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr h);
        [DllImport("user32.dll")]
        private static extern bool BringWindowToTop(IntPtr h);
        [DllImport("user32.dll")]
        private static extern bool ShowWindow(IntPtr h, int cmd);
        [DllImport("user32.dll")]
        private static extern bool AttachThreadInput(uint idAttach, uint idTarget, bool attach);
        [DllImport("user32.dll")]
        private static extern bool SwitchToThisWindow(IntPtr h, bool altTab);
        [DllImport("user32.dll")]
        private static extern bool AllowSetForegroundWindow(int pid);
        [DllImport("user32.dll")]
        private static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
        [DllImport("user32.dll")]
        private static extern bool SystemParametersInfo(uint action, uint param, IntPtr value, uint winIni);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern short VkKeyScan(char ch);
        [DllImport("kernel32.dll")]
        private static extern uint GetCurrentThreadId();
        [DllImport("user32.dll")]
        private static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
        [DllImport("user32.dll")]
        private static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
        [DllImport("user32.dll")]
        private static extern IntPtr SendMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
        [DllImport("user32.dll")]
        private static extern bool EnumChildWindows(IntPtr h, EnumProc cb, IntPtr l);
        [DllImport("user32.dll")]
        private static extern IntPtr ChildWindowFromPoint(IntPtr h, POINT pt);
        [DllImport("user32.dll")]
        private static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
        [DllImport("user32.dll")]
        private static extern bool SetCursorPos(int x, int y);

        
        [DllImport("user32.dll")]
        private static extern bool GetCursorPos(out POINT p);
        [DllImport("user32.dll")]
        private static extern bool ClientToScreen(IntPtr h, ref POINT p);
        [DllImport("user32.dll")]
        private static extern bool ScreenToClient(IntPtr h, ref POINT p);
        [DllImport("user32.dll")]
        private static extern IntPtr WindowFromPoint(POINT p);
        [DllImport("user32.dll")]
        private static extern IntPtr ChildWindowFromPointEx(IntPtr h, POINT p, uint flags);
        [DllImport("user32.dll")]
        private static extern IntPtr GetParent(IntPtr h);
        [DllImport("user32.dll")]
        private static extern IntPtr GetAncestor(IntPtr h, uint flags);
        [DllImport("user32.dll")]
        private static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
        [DllImport("user32.dll", SetLastError = true)]
        private static extern uint SendInput(uint count, INPUT[] inputs, int size);
        [DllImport("user32.dll")]
        private static extern uint MapVirtualKey(uint code, uint mapType);

        private const int SW_RESTORE = 9;
        private const int SW_MINIMIZE = 6;
        private const int SW_MAXIMIZE = 3;

        private const uint SWP_NOSIZE = 0x0001;
        private const uint SWP_NOMOVE = 0x0002;
        private const uint SWP_NOZORDER = 0x0004;
        private const uint SWP_NOACTIVATE = 0x0010;
        private const uint SWP_SHOWWINDOW = 0x0040;

        private const uint GA_ROOT = 2;

        private const uint WM_CLOSE = 0x0010;
        private const uint WM_LBUTTONDOWN = 0x0201;
        private const uint WM_LBUTTONUP = 0x0202;
        private const uint WM_MOUSEMOVE = 0x0200;
        private const uint WM_KEYDOWN = 0x0100;
        private const uint WM_KEYUP = 0x0101;
        private const uint WM_CHAR = 0x0102;
        private const uint BM_CLICK = 0x00F5;

        private const uint CWP_SKIPINVISIBLE = 0x0001;
        private const uint CWP_SKIPDISABLED = 0x0002;
        private const uint CWP_SKIPTRANSPARENT = 0x0004;

        private const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
        private const uint MOUSEEVENTF_LEFTUP = 0x0004;
        private const uint MOUSEEVENTF_MOVE = 0x0001;

        private const uint KEYEVENTF_UNICODE = 0x0004;
        private const uint KEYEVENTF_KEYUP = 0x0002;

        [StructLayout(LayoutKind.Sequential)]
        private struct GUITHREADINFO
        {
            public int cbSize;
            public int flags;
            public IntPtr hwndActive;
            public IntPtr hwndFocus;
            public IntPtr hwndCapture;
            public IntPtr hwndMenuOwner;
            public IntPtr hwndMoveSize;
            public IntPtr hwndCaret;
            public RECT rcCaret;
        }

        [DllImport("user32.dll")]
        private static extern bool GetGUIThreadInfo(uint threadId, ref GUITHREADINFO info);

        [StructLayout(LayoutKind.Sequential)]
        private struct INPUT
        {
            public uint type;
            public INPUTUNION u;
        }

        [StructLayout(LayoutKind.Explicit)]
        private struct INPUTUNION
        {
            [FieldOffset(0)] public MOUSEINPUT mi;
            [FieldOffset(0)] public KEYBDINPUT ki;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct KEYBDINPUT
        {
            public ushort wVk;
            public ushort wScan;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct MOUSEINPUT
        {
            public int dx;
            public int dy;
            public uint mouseData;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        private static readonly Dictionary<int, string> ProcNames = new Dictionary<int, string>();

        private static string ProcName(int pid)
        {
            string name;
            if (ProcNames.TryGetValue(pid, out name)) return name;
            try
            {
                name = Process.GetProcessById(pid).ProcessName;
            }
            catch
            {
                name = "?";
            }
            ProcNames[pid] = name;
            return name;
        }

        private static WinInfo Read(IntPtr h, int z)
        {
            WinInfo w = new WinInfo();
            w.Hwnd = h.ToInt64();
            w.Z = z;

            StringBuilder sb = new StringBuilder(512);
            GetWindowText(h, sb, sb.Capacity);
            w.Title = sb.ToString();

            sb = new StringBuilder(256);
            GetClassName(h, sb, sb.Capacity);
            w.ClassName = sb.ToString();

            uint pid;
            GetWindowThreadProcessId(h, out pid);
            w.Pid = (int)pid;
            w.Process = ProcName(w.Pid);
            w.Visible = IsWindowVisible(h);
            w.Minimized = IsIconic(h);
            w.Maximized = IsZoomed(h);

            RECT r;
            if (GetWindowRect(h, out r))
            {
                w.Left = r.Left;
                w.Top = r.Top;
                w.Width = r.Right - r.Left;
                w.Height = r.Bottom - r.Top;
            }
            return w;
        }

        public static WinInfo[] List(bool visibleOnly)
        {
            List<WinInfo> found = new List<WinInfo>(256);
            int z = 0;
            EnumWindows(delegate(IntPtr h, IntPtr l)
            {
                z++;
                if (!IsWindow(h)) return true;
                WinInfo w = Read(h, z);
                if (visibleOnly && !w.Visible) return true;
                if (w.Title.Length == 0) return true;
                found.Add(w);
                return true;
            }, IntPtr.Zero);
            return found.ToArray();
        }

        public static WinInfo Get(long hwnd)
        {
            IntPtr h = new IntPtr(hwnd);
            if (!IsWindow(h)) return null;
            return Read(h, 0);
        }

        public static long Foreground()
        {
            IntPtr h = GetForegroundWindow();
            return h.ToInt64();
        }

        public static bool Exists(long hwnd)
        {
            return IsWindow(new IntPtr(hwnd));
        }

        /// <summary>The keyboard focus window of this window's UI thread,
        /// or 0 when that thread has no focus window.</summary>
        public static long FocusedWindow(long hwnd)
        {
            uint pid;
            uint tid = GetWindowThreadProcessId(new IntPtr(hwnd), out pid);
            if (tid == 0) return 0;
            GUITHREADINFO info = new GUITHREADINFO();
            info.cbSize = Marshal.SizeOf(typeof(GUITHREADINFO));
            if (!GetGUIThreadInfo(tid, ref info)) return 0;
            return info.hwndFocus.ToInt64();
        }

        /// <summary>Move the mouse without a click, so a control that shows
        /// itself only on hover can appear.</summary>
        public static bool Hover(int x, int y)
        {
            return SetCursorPos(x, y);
        }

        public static long RootWindow(long hwnd)
        {
            IntPtr root = GetAncestor(new IntPtr(hwnd), GA_ROOT);
            return root.ToInt64();
        }

        /// <summary>Mouse position as "x,y", or "" when it cannot be read.</summary>
        public static string CursorPosition()
        {
            POINT p;
            if (!GetCursorPos(out p)) return "";
            return p.X.ToString() + "," + p.Y.ToString();
        }

        /// <summary>Child window that would receive a click at this client point,
        /// or 0 when the point is outside this window's client area. Uses
        /// ChildWindowFromPoint (not WindowFromPoint) so covered windows are
        /// reported correctly when clicked in the background.</summary>
        public static long WindowAt(long hwnd, int clientX, int clientY)
        {
            IntPtr h = new IntPtr(hwnd);
            RECT cr;
            if (!GetClientRect(h, out cr)) return 0;
            if (clientX < cr.Left || clientY < cr.Top || clientX >= cr.Right || clientY >= cr.Bottom) return 0;
            POINT p = new POINT();
            p.X = clientX;
            p.Y = clientY;
            IntPtr child = ChildWindowFromPoint(h, p);
            if (child == IntPtr.Zero || GetAncestor(child, GA_ROOT) != h) return 0;
            // Resolve through this window's own hierarchy (covered-safe) to the
            // deepest non-transparent control, skipping STATIC labels the mouse
            // would see through. WindowFromPoint would hit the covering window.
            POINT screen = p;
            if (ClientToScreen(h, ref screen)) return ClickTarget(child, screen).ToInt64();
            return child.ToInt64();
        }

        /// <summary>The window that should get the click: the deepest control under
        /// the point, but never a label, which the mouse sees through.</summary>
        private static IntPtr ClickTarget(IntPtr child, POINT screen)
        {
            IntPtr target = DeepestChild(child, screen);
            for (int guard = 0; guard < 4; guard++)
            {
                string cls = ClassName(target.ToInt64()).ToUpperInvariant();
                if (!cls.Contains("STATIC")) break;
                IntPtr parent = GetParent(target);
                if (parent == IntPtr.Zero) break;
                target = parent;
            }
            return target;
        }

        /// <summary>The control under a screen point, as deep as child windows go.
        /// A panel or group box can sit over the button; the button is the target.</summary>
        private static IntPtr DeepestChild(IntPtr top, POINT screen)
        {
            IntPtr probe = top;
            for (int guard = 0; guard < 8; guard++)
            {
                POINT q = screen;
                if (!ScreenToClient(probe, ref q)) break;
                IntPtr next = ChildWindowFromPointEx(probe, q,
                    CWP_SKIPINVISIBLE | CWP_SKIPDISABLED | CWP_SKIPTRANSPARENT);
                if (next == IntPtr.Zero || next == probe) break;
                probe = next;
            }
            return probe;
        }

        /// <summary>Window class, such as "Button" or "Edit", or "" when unknown.</summary>
        public static string ClassName(long hwnd)
        {
            if (hwnd == 0) return "";
            StringBuilder sb = new StringBuilder(256);
            GetClassName(new IntPtr(hwnd), sb, sb.Capacity);
            return sb.ToString();
        }

        public static bool Focus(long hwnd)
        {
            IntPtr h = new IntPtr(hwnd);
            if (!IsWindow(h)) return false;
            if (GetForegroundWindow() == h) return true;

            const uint ASFW_ANY = 0xFFFFFFFF;
            const uint SPI_GETFOREGROUNDLOCKTIMEOUT = 0x2000;
            const uint SPI_SETFOREGROUNDLOCKTIMEOUT = 0x2001;
            const uint SPIF_SENDCHANGE = 0x0002;
            AllowSetForegroundWindow(unchecked((int)ASFW_ANY));

            // Lower the foreground lock timeout while we work, then put it back.
            IntPtr oldTimeout = Marshal.AllocHGlobal(4);
            bool haveTimeout = false;
            try
            {
                haveTimeout = SystemParametersInfo(SPI_GETFOREGROUNDLOCKTIMEOUT, 0, oldTimeout, 0);
                IntPtr zero = Marshal.AllocHGlobal(4);
                Marshal.WriteInt32(zero, 0);
                SystemParametersInfo(SPI_SETFOREGROUNDLOCKTIMEOUT, 0, zero, SPIF_SENDCHANGE);
                Marshal.FreeHGlobal(zero);
            }
            catch { }

            try
            {
                return FocusLoop(h);
            }
            finally
            {
                if (haveTimeout)
                {
                    SystemParametersInfo(SPI_SETFOREGROUNDLOCKTIMEOUT, 0, oldTimeout, SPIF_SENDCHANGE);
                }
                Marshal.FreeHGlobal(oldTimeout);
            }
        }

        private static bool FocusLoop(IntPtr h)
        {
            for (int attempt = 0; attempt < 12; attempt++)
            {
                if (IsIconic(h)) ShowWindow(h, SW_RESTORE);

                IntPtr fg = GetForegroundWindow();
                uint fgPid;
                uint fgThread = GetWindowThreadProcessId(fg, out fgPid);
                uint myThread = GetCurrentThreadId();
                bool attached = false;

                if (fgThread != myThread && fgThread != 0)
                    attached = AttachThreadInput(myThread, fgThread, true);

                // A key press from this process lifts the foreground lock.
                keybd_event(0x12, 0, 0, UIntPtr.Zero);
                keybd_event(0x12, 0, 2, UIntPtr.Zero);

                BringWindowToTop(h);
                SetForegroundWindow(h);

                if (attached) AttachThreadInput(myThread, fgThread, false);

                if (GetForegroundWindow() == h) return true;

                // Fallback: the shell's own switch call.
                SwitchToThisWindow(h, true);
                if (GetForegroundWindow() == h) return true;

                // Last resort: minimise and restore, which makes Windows hand over
                // the foreground. Without it a click on a covered window fails.
                if (attempt >= 3 && !IsIconic(h))
                {
                    ShowWindow(h, SW_MINIMIZE);
                    System.Threading.Thread.Sleep(70);
                    ShowWindow(h, SW_RESTORE);
                    SetForegroundWindow(h);
                    if (GetForegroundWindow() == h) return true;
                }

                System.Threading.Thread.Sleep(60);
            }
            return GetForegroundWindow() == h;
        }

        public static bool Close(long hwnd)
        {
            return PostMessage(new IntPtr(hwnd), WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
        }

        public static bool Move(long hwnd, int x, int y, int width, int height)
        {
            uint flags = SWP_NOZORDER | SWP_SHOWWINDOW;
            if (width <= 0 || height <= 0) flags |= SWP_NOSIZE;
            return SetWindowPos(new IntPtr(hwnd), IntPtr.Zero, x, y, width, height, flags);
        }

        /// <summary>Type straight into a window's focused control with WM_CHAR.
        /// Used when another app holds the foreground, so SendInput would land
        /// in the wrong place. No foreground change is needed.</summary>
        public static bool TypeTextDirect(long hwnd, string text)
        {
            IntPtr h = new IntPtr(hwnd);
            if (!IsWindow(h)) return false;
            long focus = FocusedWindow(hwnd);
            if (focus == 0 || RootWindow(focus) != hwnd) focus = hwnd;
            IntPtr target = new IntPtr(focus);
            const uint WM_CHAR = 0x0102;
            const uint WM_KEYDOWN = 0x0100;
            const uint WM_KEYUP = 0x0101;
            bool any = false;
            foreach (char c in text)
            {
                if (c == '\r') continue;
                if (c == '\n' || c == '\t')
                {
                    int vk = c == '\n' ? 13 : 9;
                    PostMessage(target, WM_KEYDOWN, new IntPtr(vk), IntPtr.Zero);
                    PostMessage(target, WM_CHAR, new IntPtr(c), new IntPtr(1));
                    PostMessage(target, WM_KEYUP, new IntPtr(vk), IntPtr.Zero);
                }
                else
                {
                    PostMessage(target, WM_CHAR, new IntPtr(c), new IntPtr(1));
                }
                any = true;
            }
            return any;
        }

        public static bool TypeText(long hwnd, string text, int delayMs)
        {
            if (!Focus(hwnd)) return false;
            INPUT[] batch = new INPUT[2];
            for (int i = 0; i < text.Length; i++)
            {
                char c = text[i];
                if (c == '\r') continue;
                if (c == '\n')
                {
                    batch[0] = KeyInput(13, 0, 0);
                    batch[1] = KeyInput(13, 0, KEYEVENTF_KEYUP);
                }
                else if (c == '\t')
                {
                    batch[0] = KeyInput(9, 0, 0);
                    batch[1] = KeyInput(9, 0, KEYEVENTF_KEYUP);
                }
                else
                {
                    batch[0] = KeyInput(0, (ushort)c, KEYEVENTF_UNICODE);
                    batch[1] = KeyInput(0, (ushort)c, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP);
                }
                SendInput(2, batch, Marshal.SizeOf(typeof(INPUT)));
                if (delayMs > 0) System.Threading.Thread.Sleep(delayMs);
            }
            return true;
        }

        private const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
        private const uint KEYEVENTF_SCANCODE = 0x0008;
        private const ushort VK_SHIFT = 0x10;
        private const ushort VK_CONTROL = 0x11;
        private const ushort VK_MENU = 0x12;
        private static readonly HashSet<ushort> ExtendedKeys = new HashSet<ushort>
        {
            0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E,
        };

        /// <summary>Send a shortcut with real key input (SendInput with scan codes).
        /// Accepts SendKeys-style text: ^S means Ctrl+S, %{F4} means Alt+F4,
        /// +{TAB} means Shift+Tab, {ENTER} and {F5} are named keys.</summary>
        public static bool SendCombo(long hwnd, string keys)
        {
            if (string.IsNullOrEmpty(keys)) return false;
            if (!Focus(hwnd)) return false;

            int i = 0;
            while (i < keys.Length)
            {
                bool ctrl = false, alt = false, shift = false;
                while (i < keys.Length && (keys[i] == '^' || keys[i] == '%' || keys[i] == '+'))
                {
                    if (keys[i] == '^') ctrl = true;
                    else if (keys[i] == '%') alt = true;
                    else shift = true;
                    i++;
                }
                if (i >= keys.Length) return false;

                int repeat = 1;
                ushort vk = 0;
                if (keys[i] == '{')
                {
                    int end = keys.IndexOf('}', i);
                    if (end < 0) return false;
                    string body = keys.Substring(i + 1, end - i - 1);
                    i = end + 1;
                    int space = body.IndexOf(' ');
                    if (space > 0)
                    {
                        int parsed;
                        if (int.TryParse(body.Substring(space + 1), out parsed)) repeat = parsed;
                        body = body.Substring(0, space);
                    }
                    vk = NameToVk(body);
                }
                else
                {
                    // Respect the shift state VkKeyScan reports, so capitals and
                    // symbols such as ? : @ type correctly instead of their base key.
                    short scan = VkKeyScan(keys[i]);
                    if (scan == -1) return false;
                    vk = (ushort)(scan & 0xFF);
                    if ((scan & 0x100) != 0) shift = true;
                    i++;
                }
                if (vk == 0) return false;

                if (shift) KeyScan(VK_SHIFT, false);
                if (ctrl) KeyScan(VK_CONTROL, false);
                if (alt) KeyScan(VK_MENU, false);

                for (int n = 0; n < repeat; n++)
                {
                    KeyScan(vk, false);
                    KeyScan(vk, true);
                    if (repeat > 1) System.Threading.Thread.Sleep(12);
                }

                if (alt) KeyScan(VK_MENU, true);
                if (ctrl) KeyScan(VK_CONTROL, true);
                if (shift) KeyScan(VK_SHIFT, true);
                System.Threading.Thread.Sleep(15);
            }
            return true;
        }

        private static void KeyScan(ushort vk, bool up)
        {
            INPUT inp = new INPUT();
            inp.type = 1;
            // Send the virtual key as well as the scan code. Scan-code-only events
            // are ignored by Chromium/Electron windows (Chrome, Freebuff, OpenCode),
            // which is why Ctrl+S used to report success and do nothing.
            inp.u.ki.wVk = vk;
            inp.u.ki.wScan = (ushort)MapVirtualKey(vk, 0);
            uint flags = 0;
            if (ExtendedKeys.Contains(vk)) flags |= KEYEVENTF_EXTENDEDKEY;
            if (up) flags |= KEYEVENTF_KEYUP;
            inp.u.ki.dwFlags = flags;
            SendInput(1, new INPUT[] { inp }, Marshal.SizeOf(typeof(INPUT)));
        }

        private static ushort CharToVk(char c)
        {
            if (c >= 'a' && c <= 'z') return (ushort)(0x41 + (c - 'a'));
            if (c >= 'A' && c <= 'Z') return (ushort)(0x41 + (c - 'A'));
            if (c >= '0' && c <= '9') return (ushort)(0x30 + (c - '0'));
            if (c == ' ') return 0x20;
            short scan = VkKeyScan(c);
            if (scan == -1) return 0;
            return (ushort)(scan & 0xFF);
        }

        private static ushort NameToVk(string name)
        {
            switch (name.ToUpperInvariant())
            {
                case "ENTER": case "RETURN": return 0x0D;
                case "TAB": return 0x09;
                case "ESC": case "ESCAPE": return 0x1B;
                case "SPACE": return 0x20;
                case "BACKSPACE": case "BS": return 0x08;
                case "DELETE": case "DEL": return 0x2E;
                case "INSERT": case "INS": return 0x2D;
                case "HOME": return 0x24;
                case "END": return 0x23;
                case "PGUP": case "PAGEUP": return 0x21;
                case "PGDN": case "PAGEDOWN": return 0x22;
                case "UP": return 0x26;
                case "DOWN": return 0x28;
                case "LEFT": return 0x25;
                case "RIGHT": return 0x27;
                case "F1": return 0x70; case "F2": return 0x71; case "F3": return 0x72;
                case "F4": return 0x73; case "F5": return 0x74; case "F6": return 0x75;
                case "F7": return 0x76; case "F8": return 0x77; case "F9": return 0x78;
                case "F10": return 0x79; case "F11": return 0x7A; case "F12": return 0x7B;
                default:
                    if (name.Length == 1) return CharToVk(name[0]);
                    return 0;
            }
        }

        private static INPUT KeyInput(ushort vk, ushort scan, uint flags)
        {
            INPUT i = new INPUT();
            i.type = 1;
            i.u.ki.wVk = vk;
            i.u.ki.wScan = scan;
            i.u.ki.dwFlags = flags;
            return i;
        }

        public static bool ClickAt(long hwnd, int clientX, int clientY, bool moveCursor)
        {
            IntPtr h = new IntPtr(hwnd);
            if (!IsWindow(h)) return false;
            if (!Focus(hwnd)) return false;

            POINT screen = new POINT();
            screen.X = clientX;
            screen.Y = clientY;
            if (!ClientToScreen(h, ref screen)) return false;

            if (moveCursor)
            {
                // Let the window finish coming to the front. A click that lands
                // during the switch only activates the window, and is lost.
                System.Threading.Thread.Sleep(150);
                SetCursorPos(screen.X, screen.Y);
                System.Threading.Thread.Sleep(60);
                // Hold the button for a moment. Explorer and other modern UIs drop
                // a press and release that arrive in the same instant.
                mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, UIntPtr.Zero);
                System.Threading.Thread.Sleep(80);
                mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, UIntPtr.Zero);
                return true;
            }

            // Post to the control under the point, not to the top-level window,
            // or a button never sees the click.
            IntPtr child = WindowFromPoint(screen);
            if (child == IntPtr.Zero || GetAncestor(child, GA_ROOT) != h) child = h;
            child = ClickTarget(child, screen);

            POINT local = new POINT();
            local.X = screen.X;
            local.Y = screen.Y;
            if (!ScreenToClient(child, ref local)) { child = h; local.X = clientX; local.Y = clientY; }

            // The child gets the same pair of mouse messages a real click makes,
            // with the point in its own client coordinates.
            IntPtr xy = new IntPtr((local.Y << 16) | (local.X & 0xFFFF));
            PostMessage(child, WM_LBUTTONDOWN, new IntPtr(1), xy);
            PostMessage(child, WM_LBUTTONUP, IntPtr.Zero, xy);
            return true;
        }

        // ---- Background input: posted messages, no Focus(), no cursor. ----
        // These never raise the target window or move the real pointer, so the
        // user can keep working elsewhere. Some apps (Chromium/Electron, games,
        // raw-input apps) ignore posted input; callers must verify the effect
        // by reading the window back and report honestly when nothing landed.

        private static IntPtr TextTarget(IntPtr h)
        {
            IntPtr found = IntPtr.Zero;
            EnumChildWindows(h, delegate(IntPtr child, IntPtr l)
            {
                StringBuilder cn = new StringBuilder(256);
                GetClassName(child, cn, cn.Capacity);
                string cls = cn.ToString().ToUpperInvariant();
                if (cls.IndexOf("EDIT") >= 0 || cls.IndexOf("RICHEDIT") >= 0)
                {
                    found = child;
                    return false;
                }
                return true;
            }, IntPtr.Zero);
            if (found != IntPtr.Zero) return found;

            RECT wr;
            if (GetWindowRect(h, out wr))
            {
                POINT center;
                center.X = (wr.Left + wr.Right) / 2;
                center.Y = (wr.Top + wr.Bottom) / 2;
                IntPtr at = WindowFromPoint(center);
                if (at != IntPtr.Zero && GetAncestor(at, GA_ROOT) == h) return at;
            }
            return h;
        }

        private static IntPtr KeyLParam(ushort vk, bool alt, bool up)
        {
            int scan = (int)MapVirtualKey(vk, 0);
            int lp = 1 | (scan << 16);
            if (ExtendedKeys.Contains(vk)) lp |= (1 << 24);
            if (alt) lp |= (1 << 29);
            if (up) lp |= (1 << 30) | unchecked((int)0x80000000);
            return new IntPtr(lp);
        }

        private static bool PostKey(IntPtr target, ushort vk, bool alt, bool up)
        {
            return PostMessage(target, up ? WM_KEYUP : WM_KEYDOWN, new IntPtr(vk), KeyLParam(vk, alt, up));
        }

        public static bool PostText(long hwnd, string text, int delayMs)
        {
            IntPtr h = new IntPtr(hwnd);
            if (!IsWindow(h) || text == null || text.Length == 0) return false;
            IntPtr target = TextTarget(h);
            bool ok = true;
            for (int i = 0; i < text.Length; i++)
            {
                char c = text[i];
                if (c == '\r') continue;
                if (c == '\n')
                {
                    ok = PostKey(target, 0x0D, false, false) && ok;
                    ok = PostMessage(target, WM_CHAR, new IntPtr(13), IntPtr.Zero) && ok;
                    ok = PostKey(target, 0x0D, false, true) && ok;
                }
                else if (c == '\t')
                {
                    ok = PostKey(target, 0x09, false, false) && ok;
                    ok = PostKey(target, 0x09, false, true) && ok;
                }
                else
                {
                    ok = PostMessage(target, WM_CHAR, new IntPtr(c), IntPtr.Zero) && ok;
                }
                if (delayMs > 0) System.Threading.Thread.Sleep(delayMs);
            }
            return ok;
        }

        /// <summary>Background version of SendCombo: same SendKeys-style syntax
        /// (^S, %{F4}, +{TAB}, {ENTER}), delivered as posted messages instead of
        /// SendInput. Posted modifiers are not visible to GetAsyncKeyState, so
        /// apps that read physical key state may not see Ctrl/Alt/Shift; the
        /// caller verifies the visible effect.</summary>
        public static bool PostCombo(long hwnd, string keys)
        {
            if (string.IsNullOrEmpty(keys)) return false;
            IntPtr h = new IntPtr(hwnd);
            if (!IsWindow(h)) return false;
            IntPtr target = TextTarget(h);

            int i = 0;
            while (i < keys.Length)
            {
                bool ctrl = false, alt = false, shift = false;
                while (i < keys.Length && (keys[i] == '^' || keys[i] == '%' || keys[i] == '+'))
                {
                    if (keys[i] == '^') ctrl = true;
                    else if (keys[i] == '%') alt = true;
                    else shift = true;
                    i++;
                }
                if (i >= keys.Length) return false;

                int repeat = 1;
                ushort vk = 0;
                if (keys[i] == '{')
                {
                    int end = keys.IndexOf('}', i);
                    if (end < 0) return false;
                    string body = keys.Substring(i + 1, end - i - 1);
                    i = end + 1;
                    int space = body.IndexOf(' ');
                    if (space > 0)
                    {
                        int parsed;
                        if (int.TryParse(body.Substring(space + 1), out parsed)) repeat = parsed;
                        body = body.Substring(0, space);
                    }
                    vk = NameToVk(body);
                }
                else
                {
                    short scan = VkKeyScan(keys[i]);
                    if (scan == -1) return false;
                    vk = (ushort)(scan & 0xFF);
                    if ((scan & 0x100) != 0) shift = true;
                    i++;
                }
                if (vk == 0) return false;

                if (shift) PostKey(target, VK_SHIFT, false, false);
                if (ctrl) PostKey(target, VK_CONTROL, false, false);
                if (alt) PostKey(target, VK_MENU, true, false);

                for (int n = 0; n < repeat; n++)
                {
                    PostKey(target, vk, alt, false);
                    PostKey(target, vk, alt, true);
                    if (repeat > 1) System.Threading.Thread.Sleep(12);
                }

                if (alt) PostKey(target, VK_MENU, true, true);
                if (ctrl) PostKey(target, VK_CONTROL, false, true);
                if (shift) PostKey(target, VK_SHIFT, false, true);
                System.Threading.Thread.Sleep(15);
            }
            return true;
        }

        private static bool PostClickToChild(IntPtr h, POINT topClient)
        {
            IntPtr child = ChildWindowFromPoint(h, topClient);
            POINT local = topClient;
            if (child != IntPtr.Zero && child != h && GetAncestor(child, GA_ROOT) == h)
            {
                POINT screen = topClient;
                if (ClientToScreen(h, ref screen) && ScreenToClient(child, ref screen)) local = screen;
                else child = h;
            }
            else
            {
                child = h;
            }
            // Real buttons often ignore posted mouse messages (they need the
            // capture a physical click sets). BM_CLICK is the message a button
            // sends itself when clicked, so posting it to a BUTTON-class child
            // is the reliable background click for buttons and checkboxes.
            StringBuilder cn = new StringBuilder(256);
            GetClassName(child, cn, cn.Capacity);
            if (cn.ToString().ToUpperInvariant().IndexOf("BUTTON") >= 0)
            {
                SendMessage(child, BM_CLICK, IntPtr.Zero, IntPtr.Zero);
                return true;
            }
            IntPtr xy = new IntPtr((local.Y << 16) | (local.X & 0xFFFF));
            PostMessage(child, WM_MOUSEMOVE, IntPtr.Zero, xy);
            PostMessage(child, WM_LBUTTONDOWN, new IntPtr(1), xy);
            System.Threading.Thread.Sleep(30);
            PostMessage(child, WM_LBUTTONUP, IntPtr.Zero, xy);
            return true;
        }

        public static bool PostClickAt(long hwnd, int clientX, int clientY)
        {
            IntPtr h = new IntPtr(hwnd);
            if (!IsWindow(h) || IsIconic(h)) return false;
            RECT cr;
            if (!GetClientRect(h, out cr)) return false;
            if (clientX < cr.Left || clientY < cr.Top || clientX >= cr.Right || clientY >= cr.Bottom) return false;
            POINT pt;
            pt.X = clientX;
            pt.Y = clientY;
            return PostClickToChild(h, pt);
        }

        public static long PostClickAtScreen(long hwnd, int screenX, int screenY)
        {
            IntPtr h = new IntPtr(hwnd);
            if (!IsWindow(h) || IsIconic(h)) return 0;
            POINT pt;
            pt.X = screenX;
            pt.Y = screenY;
            if (!ScreenToClient(h, ref pt)) return 0;
            if (!PostClickAt(hwnd, pt.X, pt.Y)) return 0;
            return WindowAt(hwnd, pt.X, pt.Y);
        }

        /// <summary>Post a click at a screen point to whichever window owns it.
        /// Returns the child that received it, or 0. For background
        /// findtext --screen --click --bg: no cursor move, no focus change.</summary>
        public static long PostClickAtPoint(int screenX, int screenY)
        {
            POINT pt;
            pt.X = screenX;
            pt.Y = screenY;
            IntPtr at = WindowFromPoint(pt);
            if (at == IntPtr.Zero) return 0;
            IntPtr root = GetAncestor(at, GA_ROOT);
            if (root == IntPtr.Zero) root = at;
            POINT client = pt;
            if (!ScreenToClient(root, ref client)) return 0;
            if (!PostClickToChild(root, client)) return 0;
            return WindowAt(root.ToInt64(), client.X, client.Y);
        }

        /// <summary>Post a click straight to one control. It works while another
        /// window covers the app, where a real screen click would hit the cover.</summary>
        public static bool ClickHwnd(long hwnd)
        {
            IntPtr h = new IntPtr(hwnd);
            if (!IsWindow(h) || !IsWindowVisible(h)) return false;
            RECT c;
            if (!GetClientRect(h, out c)) return false;
            int x = (c.Right - c.Left) / 2;
            int y = (c.Bottom - c.Top) / 2;
            IntPtr xy = new IntPtr((y << 16) | (x & 0xFFFF));
            PostMessage(h, WM_LBUTTONDOWN, new IntPtr(1), xy);
            PostMessage(h, WM_LBUTTONUP, IntPtr.Zero, xy);
            return true;
        }

        public static bool ClickScreen(int x, int y)
        {
            SetCursorPos(x, y);
            System.Threading.Thread.Sleep(15);
            mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, UIntPtr.Zero);
            System.Threading.Thread.Sleep(80);
            mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, UIntPtr.Zero);
            return true;
        }

        /// <summary>Save a window picture at full size: PrintWindow first, so a
        /// covered window still works, then live pixels if that fails.</summary>
        public static bool SaveShot(long hwnd, string path)
        {
            return CaptureScaled(hwnd, path, 1.0, 2) || CaptureScaled(hwnd, path, 1.0, 1);
        }

        // Pixel-accurate capture of the window as it actually looks on screen.
        // PrintWindow gives stale or half-painted frames for WinUI/Electron
        // windows, which is what made OCR read "The iick" instead of "The quick".
        // Use this whenever the window is visible; it copies real screen pixels.
        /// <summary>Capture a window and scale it in one pass, so OCR gets one file.
        /// mode 0 = live pixels when the window is in front, else PrintWindow;
        /// mode 1 = live pixels only; mode 2 = PrintWindow only (window may be covered).</summary>
        public static bool CaptureScaled(long hwnd, string path, double scale, int mode)
        {
            IntPtr h = new IntPtr(hwnd);
            RECT r;
            if (!IsWindow(h) || !GetWindowRect(h, out r)) return false;
            int w = r.Right - r.Left;
            int ht = r.Bottom - r.Top;
            if (w <= 0 || ht <= 0) return false;
            return CaptureRegion(h, r.Left, r.Top, w, ht, path, scale, mode);
        }

        /// <summary>Capture part of the desktop and scale it.</summary>
        public static bool CaptureScreenScaled(int x, int y, int w, int ht, string path, double scale)
        {
            if (w <= 0 || ht <= 0) return false;
            return CaptureRegion(IntPtr.Zero, x, y, w, ht, path, scale, 1);
        }

        private static bool CaptureRegion(IntPtr h, int x, int y, int w, int ht, string path, double scale, int mode)
        {
            if (scale <= 0) scale = 1.0;
            try
            {
                using (Bitmap full = new Bitmap(w, ht, PixelFormat.Format32bppArgb))
                {
                    bool live = mode == 1 || (mode == 0 && h != IntPtr.Zero && Foreground() == h.ToInt64());
                    using (Graphics g = Graphics.FromImage(full))
                    {
                        if (live || h == IntPtr.Zero)
                        {
                            g.CopyFromScreen(x, y, 0, 0, new Size(w, ht));
                        }
                        else
                        {
                            IntPtr hdc = g.GetHdc();
                            bool ok = PrintWindow(h, hdc, 2);
                            g.ReleaseHdc(hdc);
                            if (!ok) return false;
                        }
                    }

                    int bw = Math.Max(1, (int)Math.Round(w * scale));
                    int bh = Math.Max(1, (int)Math.Round(ht * scale));
                    if (bw == w && bh == ht)
                    {
                        full.Save(path, ImageFormat.Png);
                        return true;
                    }
                    using (Bitmap big = new Bitmap(bw, bh, PixelFormat.Format32bppArgb))
                    {
                        using (Graphics g = Graphics.FromImage(big))
                        {
                            g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
                            g.PixelOffsetMode = System.Drawing.Drawing2D.PixelOffsetMode.HighQuality;
                            g.DrawImage(full, 0, 0, bw, bh);
                        }
                        big.Save(path, ImageFormat.Png);
                    }
                }
                return true;
            }
            catch
            {
                return false;
            }
        }

    }
}
