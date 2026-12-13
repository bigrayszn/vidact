# window-points.ps1 - client points that are right at any display scaling.
# Dot-source it:  . (Join-Path $here 'window-points.ps1')
# Hard-coded points are wrong on a scaled screen, because Windows enlarges the
# window and the controls with it.

if (-not ('WinPts.Native' -as [type])) {
    Add-Type -Namespace WinPts -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
[StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
'@
}

# Without this, Windows reports scaled-down sizes and the points miss.
[void][WinPts.Native]::SetProcessDPIAware()

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

function ConvertTo-Hwnd { param([string]$H) [IntPtr]([Convert]::ToInt64(($H -replace '0x', ''), 16)) }

# Width and height of the window's client area, as it is now.
function Get-ClientSize {
    param([string]$Hwnd)
    $r = New-Object WinPts.Native+RECT
    [void][WinPts.Native]::GetClientRect((ConvertTo-Hwnd $Hwnd), [ref]$r)
    return @{ W = $r.Right; H = $r.Bottom }
}

# Client point of a control's centre, found by its name.
function Get-ControlCenter {
    param([string]$Hwnd, [string]$Name)
    $root = [System.Windows.Automation.AutomationElement]::FromHandle((ConvertTo-Hwnd $Hwnd))
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::NameProperty, $Name)
    $el = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
    if (-not $el) { return $null }
    $b = $el.Current.BoundingRectangle
    $p = New-Object WinPts.Native+POINT
    $p.X = [int]($b.Left + ($b.Width / 2))
    $p.Y = [int]($b.Top + ($b.Height / 2))
    [void][WinPts.Native]::ScreenToClient((ConvertTo-Hwnd $Hwnd), [ref]$p)
    return @{ X = $p.X; Y = $p.Y }
}
