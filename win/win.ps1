# win.ps1 - find, focus and script open desktop windows.
# Fast path: the Win32 code is compiled once into WindowCtl.dll, then loaded.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File win.ps1 <verb> [args]

param([Parameter(ValueFromRemainingArguments = $true)]$Rest)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$src = Join-Path $here 'WindowCtl.cs'
$dll = Join-Path $here 'WindowCtl.dll'

if (-not (Test-Path $dll) -or (Get-Item $src).LastWriteTime -gt (Get-Item $dll).LastWriteTime) {
    $code = Get-Content -LiteralPath $src -Raw
    Add-Type -TypeDefinition $code -Language CSharp -OutputAssembly $dll -OutputType Library `
        -ReferencedAssemblies 'System.Drawing.dll', 'System.Windows.Forms.dll'
}

Add-Type -Path $dll

# Make this process DPI aware before anything reads the screen. On a scaled
# display an unaware process sees a shrunken desktop (e.g. 1707x1067 instead of
# 2560x1600), so screenshots come back downscaled, OCR misses small text and
# clicks land in the wrong place.
try {
    if (-not ('WinCtlDpi' -as [type])) {
        Add-Type -Namespace WinCtl -Name Dpi -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetProcessDPIAware();
'@
    }
    [void][WinCtl.Dpi]::SetProcessDPIAware()
} catch { }

function Get-Windows {
    param([bool]$IncludeHidden = $false)
    $all = if ($IncludeHidden) { [WindowCtl.Ctrl]::List($false) } else { [WindowCtl.Ctrl]::List($true) }
    # WinUI and UWP apps create a bridge window per fly-out. One Notepad document
    # came back as 42 windows, so pid: looked ambiguous and was refused.
    return @($all | Where-Object { $_.ClassName -notmatch 'PopupWindowSiteBridge' -and $_.Title -ne 'Pop-upHost' })
}

# Snapshot of visible hwnd -> title, used to prove that an action changed something.
function Get-WindowKeys {
    $map = @{}
    foreach ($w in (Get-Windows)) { $map[[string]$w.Hwnd] = [string]$w.Title }
    return $map
}

function Test-Match {
    param($Win, [string]$Selector)
    if ($Selector -like 'hwnd:*') { return $Win.Hwnd -eq [long]$Selector.Substring(5) }
    if ($Selector -like 'pid:*') { return $Win.Pid -eq [int]$Selector.Substring(4) }
    if ($Selector -like 'class:*') { return $Win.ClassName -ieq $Selector.Substring(6) }
    if ($Selector -like 'proc:*') {
        $name = $Selector.Substring(5)
        $bare = $name -replace '\.exe$', ''
        return ($Win.Process -ieq $bare) -or ($Win.Process -ieq $name)
    }
    if ($Selector.StartsWith('0x')) { return $Win.Hwnd -eq [long]$Selector }
    if ($Win.Title.Length -eq 0) { return $false }
    if ($Selector -match '[*?]') { return $Win.Title -like $Selector }
    return $Win.Title.IndexOf($Selector, [StringComparison]::OrdinalIgnoreCase) -ge 0
}

# The last window a verb resolved. '@' (or 'last') names it again, so one
# handle serves many commands without a new lookup.
$script:lastWin = $null

function Test-LastSelector {
    param([string]$Selector)
    return ($Selector -eq '@' -or $Selector -eq 'last')
}

function Get-LastTarget {
    if (-not $script:lastWin) {
        throw "Refused: no window to reuse yet. Name a window once, then use @ for the same window."
    }
    if (-not [WindowCtl.Ctrl]::Exists($script:lastWin.Hwnd)) {
        throw "Refused: 0x$($script:lastWin.Hwnd.ToString('X')) is gone. Name a window again."
    }
    return $script:lastWin
}

function Find-Target {
    param([string]$Selector, [bool]$IncludeHidden = $false, [switch]$First)
    if (Test-LastSelector $Selector) { return Get-LastTarget }
    if (-not $Selector) { throw 'No window selector given. Use a title part, 0xHWND, pid:1234, proc:notepad or class:Notepad.' }
    $matches = @(Get-Windows -IncludeHidden $IncludeHidden | Where-Object { Test-Match -Win $_ -Selector $Selector })
    if ($matches.Count -eq 0) { throw "No window matched '$Selector'." }
    if ($matches.Count -gt 1 -and -not $First) {
        $lines = ($matches | ForEach-Object { '    ' + $_.Line() }) -join "`n"
        throw "Selector '$Selector' matched $($matches.Count) windows, so nothing was done.`nUse 0xHWND or pid: for one window, or add --first to take the first one.`n$lines"
    }
    $best = $matches | Where-Object { -not $_.Minimized } | Select-Object -First 1
    if (-not $best) { $best = $matches[0] }
    $script:lastWin = $best
    return $best
}

# Windows shell and overlay windows: acting on them closes the desktop or a system flyout.
$script:ShellClasses = @(
    'Progman', 'WorkerW', 'Shell_TrayWnd', 'Shell_SecondaryTrayWnd',
    'Windows.UI.Core.CoreWindow', 'SHELLDLL_DefView', 'SysListView32'
)
$script:ShellProcesses = @('LockApp', 'TextInputHost', 'ShellExperienceHost', 'StartMenuExperienceHost', 'SearchHost')

function Assert-Actable {
    param($Win, [bool]$Force)
    if ($Force) { return }
    if ($script:ShellClasses -contains $Win.ClassName) {
        throw "Refused: '$($Win.Title)' is a Windows shell window (class $($Win.ClassName)). Add --force to act on it anyway."
    }
    if ($script:ShellProcesses -contains $Win.Process) {
        throw "Refused: '$($Win.Title)' is a Windows system window (process $($Win.Process)). Add --force to act on it anyway."
    }
}

function Show-Win {
    param($Win)
    Write-Output $Win.Line()
}

function Load-Uia {
    if (-not ('System.Windows.Automation.AutomationElement' -as [type])) {
        Add-Type -AssemblyName UIAutomationClient
        Add-Type -AssemblyName UIAutomationTypes
    }
}

function Get-UiaRoot {
    param([long]$Hwnd)
    Load-Uia
    return [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]$Hwnd)
}

function Get-UiaRows {
    param([long]$Hwnd, [int]$Max = 60)
    $root = Get-UiaRoot -Hwnd $Hwnd
    if (-not $root) { return @() }
    $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        [System.Windows.Automation.Condition]::TrueCondition)
    $shown = New-Object System.Collections.ArrayList
    $hidden = New-Object System.Collections.ArrayList
    foreach ($el in $all) {
        if (($shown.Count + $hidden.Count) -ge ($Max * 4)) { break }
        $c = $el.Current
        $name = $c.Name
        $id = $c.AutomationId
        if (-not $name -and -not $id) { continue }
        $type = $c.ControlType.ProgrammaticName -replace 'ControlType\.', ''
        $flags = ''
        if ($c.IsOffscreen) { $flags += ' offscreen' }
        if (-not $c.IsEnabled) { $flags += ' disabled' }
        $line = ('- {0} "{1}" id={2}{3}' -f $type, $name, $id, $flags)
        if ($c.IsOffscreen) { [void]$hidden.Add($line) } else { [void]$shown.Add($line) }
    }
    $rows = New-Object System.Collections.ArrayList
    foreach ($line in $shown) { if ($rows.Count -ge $Max) { break }; [void]$rows.Add($line) }
    foreach ($line in $hidden) { if ($rows.Count -ge $Max) { break }; [void]$rows.Add($line) }
    return $rows
}

function Find-UiaElement {
    param([long]$Hwnd, [string]$Name, $Parent)
    $root = if ($Parent) { $Parent } else { Get-UiaRoot -Hwnd $Hwnd }
    if (-not $root) { return $null }
    $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        [System.Windows.Automation.Condition]::TrueCondition)
    $exactOff = $null
    $containsOn = $null
    $containsOff = $null
    foreach ($el in $all) {
        $c = $el.Current
        if (-not $c.Name) { continue }
        $exact = $c.Name -ieq $Name
        $partial = $c.Name.IndexOf($Name, [StringComparison]::OrdinalIgnoreCase) -ge 0
        if ($exact) {
            if (-not $c.IsOffscreen) { return $el }
            if (-not $exactOff) { $exactOff = $el }
        } elseif ($partial) {
            if (-not $c.IsOffscreen -and -not $containsOn) { $containsOn = $el }
            elseif (-not $containsOff) { $containsOff = $el }
        }
    }
    if ($exactOff) { return $exactOff }
    if ($containsOn) { return $containsOn }
    return $containsOff
}

function Get-UiaParent {
    param($Element)
    try { return [System.Windows.Automation.TreeWalker]::ControlViewWalker.GetParent($Element) }
    catch { return $null }
}

# A name search can land on the text inside a tab. Climb to the control that
# holds children, so a child search can find the button beside the text.
function Get-UiaContainer {
    param($Element)
    $el = $Element
    for ($i = 0; $i -lt 3; $i++) {
        try { $child = [System.Windows.Automation.TreeWalker]::ControlViewWalker.GetFirstChild($el) }
        catch { $child = $null }
        if ($child) { return $el }
        $el = Get-UiaParent -Element $el
        if (-not $el) { break }
    }
    return $Element
}

# A point inside one control, or $null when Windows gives no usable box.
function Get-UiaClickPoint {
    param($Element)
    try {
        $r = $Element.Current.BoundingRectangle
        if (-not [double]::IsInfinity($r.X) -and $r.Width -gt 2 -and $r.Height -gt 2) {
            return @([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2))
        }
    } catch { }
    try {
        $pt = $Element.GetClickablePoint()
        return @([int]$pt.X, [int]$pt.Y)
    } catch { }
    return $null
}

# Click a control no pattern can press. A hidden control appears on hover,
# so hover the parent first, then read the box again.
function Click-UiaElement {
    param($Element, [long]$Hwnd)
    # A control with its own window takes a posted click, and that still works
    # while another window covers the app. A screen click would hit the cover.
    try {
        $nat = [long]$Element.Current.NativeWindowHandle
        if ($nat -ne 0 -and [WindowCtl.Ctrl]::ClickHwnd($nat)) {
            return "posted 0x$($nat.ToString('X'))"
        }
    }
    catch { }
    $offscreen = $false
    try { $offscreen = $Element.Current.IsOffscreen } catch { }
    $pt = $null
    $parent = Get-UiaParent -Element $Element
    if ($offscreen -and $parent) {
        $pp = Get-UiaClickPoint -Element $parent
        if ($pp) {
            [void][WindowCtl.Ctrl]::Hover($pp[0], $pp[1])
            Start-Sleep -Milliseconds 400
        }
        $pt = Get-UiaClickPoint -Element $Element
    } else {
        $pt = Get-UiaClickPoint -Element $Element
    }
    if (-not $pt) { return '' }
    # No control window: this is a drawn control, so the window must be in front.
    if ($Hwnd -ne 0) {
        [void][WindowCtl.Ctrl]::Focus($Hwnd)
        Start-Sleep -Milliseconds 150
    }
    if (-not [WindowCtl.Ctrl]::ClickScreen($pt[0], $pt[1])) { return '' }
    return "$($pt[0]),$($pt[1])"
}

# Press one control. Returns how it was done, or '' when nothing worked.
# Each pattern test is guarded: a pattern that this .NET does not know must not
# stop the later ones.
function Invoke-UiaElement {
    param($Element, [long]$Hwnd)
    $pattern = $null
    try {
        if ($Element.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pattern)) {
            $pattern.Invoke()
            return 'invoked'
        }
    } catch { }
    try {
        if ($Element.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$pattern)) {
            $pattern.Select()
            return 'selected'
        }
    } catch { }
    try {
        if ($Element.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$pattern)) {
            $pattern.Toggle()
            return 'toggled'
        }
    } catch { }
    $at = Click-UiaElement -Element $Element -Hwnd $Hwnd
    if ($at) { return "clicked $at" }
    return ''
}

function Get-UiaText {
    param([long]$Hwnd)
    $root = Get-UiaRoot -Hwnd $Hwnd
    if (-not $root) { return '' }
    $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        [System.Windows.Automation.Condition]::TrueCondition)
    $parts = New-Object System.Collections.ArrayList
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($el in $all) {
        $pattern = $null
        if ($el.TryGetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern, [ref]$pattern)) {
            try {
                $t = $pattern.DocumentRange.GetText(-1)
                if ($t) { [void]$parts.Add($t.Trim()) }
            } catch { }
            continue
        }
        if ($el.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) {
            try {
                $v = $pattern.Current.Value
                if ($v -and $seen.Add($v)) { [void]$parts.Add($v) }
            } catch { }
            continue
        }
        $n = $el.Current.Name
        if ($n -and $seen.Add($n)) { [void]$parts.Add($n) }
    }
    return ($parts -join ' | ')
}

function Split-ArgLine {
    param([string]$Line)
    $list = New-Object System.Collections.ArrayList
    $sb = New-Object System.Text.StringBuilder
    $inQuote = $false
    foreach ($ch in $Line.ToCharArray()) {
        if ($ch -eq '"') { $inQuote = -not $inQuote; continue }
        if (-not $inQuote -and [char]::IsWhiteSpace($ch)) {
            if ($sb.Length -gt 0) { [void]$list.Add($sb.ToString()); [void]$sb.Clear() }
            continue
        }
        [void]$sb.Append($ch)
    }
    if ($sb.Length -gt 0) { [void]$list.Add($sb.ToString()) }
    return $list.ToArray()
}

# --- screen text (Windows built-in OCR, no download needed) ---

function Load-Ocr {
    if ($script:ocrReady) { return }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
    $null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime]
    $null = [Windows.Storage.StorageFile, Windows.Foundation, ContentType = WindowsRuntime]
    $script:asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    })[0]
    $script:ocrReady = $true
}

function Await-Op {
    param($Operation, [Type]$ResultType)
    $asTask = $script:asTaskGeneric.MakeGenericMethod($ResultType)
    $netTask = $asTask.Invoke($null, @($Operation))
    $netTask.Wait(-1) | Out-Null
    return $netTask.Result
}

function Invoke-OcrFile {
    param([string]$Path)
    Load-Ocr
    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
    if (-not $engine) {
        $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage([Windows.Globalization.Language]::new('en-US'))
    }
    if (-not $engine) { throw 'No OCR language is installed on this PC.' }

    $file = Await-Op ([Windows.Storage.StorageFile]::GetFileFromPathAsync($Path)) ([Windows.Storage.StorageFile])
    $stream = Await-Op ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
    $decoder = Await-Op ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $bitmap = Await-Op ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
    $result = Await-Op ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
    # Release the decoded bitmap before the caller deletes the file, or the file
    # stays locked and the next capture to the same path fails with GDI+ error.
    $bitmap.Dispose()
    $stream.Dispose()

    # Words come back in image pixels; the caller maps them onto screen pixels.
    $lines = New-Object System.Collections.ArrayList
    foreach ($line in $result.Lines) {
        $words = New-Object System.Collections.ArrayList
        foreach ($word in $line.Words) {
            $r = $word.BoundingRect
            [void]$words.Add([pscustomobject]@{
                Text = $word.Text
                X    = [double]($r.X + $r.Width / 2)
                Y    = [double]($r.Y + $r.Height / 2)
            })
        }
        [void]$lines.Add([pscustomobject]@{ Text = $line.Text; Words = $words })
    }
    return $lines
}

# Small text needs a bigger picture. A huge picture costs time, so the work
# stays under about 8 million pixels.
function Get-OcrScale {
    param([int]$Width, [int]$Height, [double]$Wanted = 0)
    if ($Wanted -gt 0) { return $Wanted }
    if ($Width -le 0) { return 2.0 }
    $s = 2.0
    if ($Width -lt 700) { $s = 3.0 } elseif ($Width -ge 1400) { $s = 1.0 }
    while ((($Width * $s) * ($Height * $s)) -gt 8000000 -and $s -gt 1.0) {
        $s = $s - 0.5
        if ($s -lt 1.0) { $s = 1.0 }
    }
    return $s
}

# Read one window. -Mode behind captures a covered window without raising it.
function Get-OcrWords {
    param([long]$Hwnd, [double]$Scale = 0, [string]$Mode = 'auto')
    Load-Ocr
    $win = [WindowCtl.Ctrl]::Get($Hwnd)
    if (-not $win) { throw 'The window is gone.' }
    $s = Get-OcrScale -Width $win.Width -Height $win.Height -Wanted $Scale
    $script:lastOcrScale = $s
    $m = switch ($Mode) { 'live' { 1 } 'behind' { 2 } default { 0 } }
    $tag = 'winctl-ocr-' + $Hwnd + '-' + [Guid]::NewGuid().ToString('N')
    $shot = Join-Path $env:TEMP ($tag + '.png')
    if (-not [WindowCtl.Ctrl]::CaptureScaled($Hwnd, $shot, $s, $m)) {
        Remove-Item -LiteralPath $shot -Force -ErrorAction SilentlyContinue
        if ($m -eq 2) { throw 'Could not capture that window without raising it. Try it without --behind, or use "see --screen".' }
        throw 'Could not capture the window for OCR.'
    }
    $lines = Invoke-OcrFile -Path $shot
    foreach ($line in $lines) {
        foreach ($word in $line.Words) {
            $word.X = [int]($win.Left + $word.X / $s)
            $word.Y = [int]($win.Top + $word.Y / $s)
        }
    }
    Remove-Item -LiteralPath $shot -Force -ErrorAction SilentlyContinue
    return $lines
}

# Look at the whole desktop, or one part of it, in one pass. Coordinates are
# screen pixels, so any word a model reads here can be clicked directly.
function Get-OcrScreen {
    param([int]$X = 0, [int]$Y = 0, [int]$W = 0, [int]$H = 0, [double]$Scale = 0)
    Load-Ocr
    Add-Type -AssemblyName System.Windows.Forms
    if ($W -le 0 -or $H -le 0) {
        $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
        $X = $vs.X
        $Y = $vs.Y
        $W = $vs.Width
        $H = $vs.Height
    }
    $s = Get-OcrScale -Width $W -Height $H -Wanted $Scale
    $script:lastOcrScale = $s
    $shot = Join-Path $env:TEMP ('winctl-ocr-screen-' + [Guid]::NewGuid().ToString('N') + '.png')
    if (-not [WindowCtl.Ctrl]::CaptureScreenScaled($X, $Y, $W, $H, $shot, $s)) {
        throw 'Could not capture the screen.'
    }
    $lines = Invoke-OcrFile -Path $shot
    foreach ($line in $lines) {
        foreach ($word in $line.Words) {
            $word.X = [int]($X + $word.X / $s)
            $word.Y = [int]($Y + $word.Y / $s)
        }
    }
    Remove-Item -LiteralPath $shot -Force -ErrorAction SilentlyContinue
    return $lines
}

# Read any picture file: a saved screenshot, a photo, a captured frame.
function Get-OcrImageFile {
    param([string]$Path, [double]$Scale = 0)
    Load-Ocr
    Add-Type -AssemblyName System.Drawing
    if (-not (Test-Path -LiteralPath $Path)) { throw "No image at '$Path'." }
    $full = (Resolve-Path -LiteralPath $Path).Path
    $img = [System.Drawing.Image]::FromFile($full)
    $w = $img.Width
    $h = $img.Height
    $img.Dispose()
    $s = Get-OcrScale -Width $w -Height $h -Wanted $Scale
    $script:lastOcrScale = $s
    $use = $full
    $temp = $null
    if ([Math]::Abs($s - 1.0) -gt 0.01) {
        $temp = Join-Path $env:TEMP ('winctl-ocr-file-' + [Guid]::NewGuid().ToString('N') + '.png')
        $img = [System.Drawing.Image]::FromFile($full)
        $bmp = New-Object System.Drawing.Bitmap([int]($w * $s), [int]($h * $s))
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $g.DrawImage($img, 0, 0, $bmp.Width, $bmp.Height)
        $bmp.Save($temp, [System.Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose()
        $bmp.Dispose()
        $img.Dispose()
        $use = $temp
    }
    $lines = Invoke-OcrFile -Path $use
    foreach ($line in $lines) {
        foreach ($word in $line.Words) {
            $word.X = [int]($word.X / $s)
            $word.Y = [int]($word.Y / $s)
        }
    }
    if ($temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    return $lines
}

function Find-TextInLines {
    param($Lines, [string]$Needle)
    if (-not $Needle) { return $null }

    # Flatten every OCR word into one reading-order stream, keeping the word it
    # came from. Searching that stream lets a phrase match even when OCR wraps
    # it across lines ("lazy" / "dogs .") or splits punctuation ("report. txt").
    $flat = New-Object System.Collections.ArrayList
    foreach ($line in $Lines) {
        foreach ($word in $line.Words) {
            if ($word.Text) { [void]$flat.Add($word) }
        }
    }
    if ($flat.Count -eq 0) { return $null }

    $compact = New-Object System.Text.StringBuilder
    $owner = New-Object System.Collections.ArrayList
    foreach ($word in $flat) {
        foreach ($ch in $word.Text.ToLowerInvariant().ToCharArray()) {
            if ([char]::IsLetterOrDigit($ch)) {
                [void]$compact.Append($ch)
                [void]$owner.Add($word)
            }
        }
    }

    $needle = ($Needle.ToLowerInvariant() -replace '[^a-z0-9]', '')
    if (-not $needle) { return $null }
    $pos = $compact.ToString().IndexOf($needle, [StringComparison]::Ordinal)
    if ($pos -ge 0 -and $pos -lt $owner.Count) { return $owner[$pos] }

    # Partial: the longest distinctive word of the phrase on its own.
    $anchor = @($Needle.ToLowerInvariant() -split '[^a-z0-9]+' | Where-Object { $_.Length -ge 4 } | Sort-Object Length -Descending | Select-Object -First 1)
    if ($anchor.Count -gt 0) {
        $pos = $compact.ToString().IndexOf($anchor[0], [StringComparison]::Ordinal)
        if ($pos -ge 0 -and $pos -lt $owner.Count) { return $owner[$pos] }
    }
    return $null
}

# --- look / find / click, with no flags, for small models ---

function Show-ScreenText {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $lines = Get-OcrScreen
    Add-Type -AssemblyName System.Windows.Forms
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $words = 0
    foreach ($l in $lines) { $words += $l.Words.Count }
    $sw.Stop()
    Write-Output ("see screen=" + $vs.Width + "x" + $vs.Height + " lines=" + $lines.Count + " words=" + $words + " scale=$($script:lastOcrScale) ms=$($sw.ElapsedMilliseconds)")
    foreach ($line in $lines) {
        if ($line.Words.Count -eq 0) { continue }
        $first = $line.Words[0]
        Write-Output ("[" + $first.X + "," + $first.Y + "] " + $line.Text)
    }
}

function Show-WindowText {
    param($Win, [string]$Mode = 'auto')
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $lines = Get-OcrWords -Hwnd $Win.Hwnd -Mode $Mode
    $words = 0
    foreach ($l in $lines) { $words += $l.Words.Count }
    $sw.Stop()
    Write-Output ("see hwnd=0x" + $Win.Hwnd.ToString('X') + " title='" + $Win.Title + "' lines=" + $lines.Count + " words=" + $words + " scale=$($script:lastOcrScale) ms=$($sw.ElapsedMilliseconds)")
    foreach ($line in $lines) {
        if ($line.Words.Count -eq 0) { continue }
        $first = $line.Words[0]
        Write-Output ("[" + $first.X + "," + $first.Y + "] " + $line.Text)
    }
}

function Test-ExplicitSelector {
    param([string]$Selector)
    if (-not $Selector) { return $false }
    if ($Selector -match '^0x[0-9A-Fa-f]+$') { return $true }
    if ($Selector -like 'hwnd:*') { return $true }
    if ($Selector -like 'pid:*') { return $true }
    return $false
}

function Get-WindowTextSafe {
    param([long]$Hwnd)
    try { return (Get-UiaText -Hwnd $Hwnd) } catch { return '' }
}

# ------------------------------------------------------------------ clipboard
# The clipboard belongs to the person at the keyboard. Every change saves the
# old text first, so a command can never cost you what you had copied.
function Get-ClipboardDir {
    $d = Join-Path $env:TEMP 'Vidact\clipboard'
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
    return $d
}

function Save-ClipboardText {
    $old = Get-Clipboard -Raw -ErrorAction SilentlyContinue
    if ($null -eq $old) { $old = '' }
    $dir = Get-ClipboardDir
    $file = Join-Path $dir ('clip-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '.txt')
    [System.IO.File]::WriteAllText($file, [string]$old, [System.Text.Encoding]::UTF8)
    Set-Content -LiteralPath (Join-Path $dir 'last.txt') -Value $file -Encoding UTF8
    return @{ Path = $file; Text = [string]$old }
}

# Typing, clicking and closing need one window that the command names by handle
# or process. A title part is refused, and so is any selector that fits more
# than one window: that is how a command lands on a window you did not mean.
function Get-NamedTarget {
    param([string]$Selector, [string]$Verb, [bool]$Force)
    if (Test-LastSelector $Selector) {
        $last = Get-LastTarget
        Assert-Actable -Win $last -Force $Force
        return $last
    }
    if (-not $Selector) { throw "Give a window for '$Verb': 0xHWND, hwnd:0x..., or pid:N." }
    if ($Force) {
        return Get-ActionTarget -Selector $Selector -First -Force
    }
    if (-not (Test-ExplicitSelector $Selector)) {
        throw "Refused: '$Verb' needs the window you mean. Use 0xHWND, hwnd:0x..., or pid:N. A title part like '$Selector' can land on a window you did not mean. Add --force only if you mean it."
    }
    $hits = @(Get-Windows | Where-Object { Test-Match -Win $_ -Selector $Selector })
    if ($hits.Count -eq 0) { throw "No window matched '$Selector'." }
    if ($hits.Count -gt 1) {
        $lines = ($hits | ForEach-Object { '    ' + $_.Line() }) -join "`n"
        throw "Refused: '$Selector' fits $($hits.Count) windows, so nothing was done. Name one with 0xHWND.`n$lines"
    }
    Assert-Actable -Win $hits[0] -Force $false
    $script:lastWin = $hits[0]
    return $hits[0]
}

function Get-ActionTarget {
    param([string]$Selector, [switch]$First, [switch]$Force)
    $w = Find-Target -Selector $Selector -First:$First
    Assert-Actable -Win $w -Force:$Force
    $script:lastWin = $w
    return $w
}

# ---------------------------------------------------------------------------
# Oblast: the one-time admin helper.
#
# Windows will not let a normal-integrity process type into or click an elevated
# window (UIPI). To give the agent real hands on those windows too, one scheduled
# task ("Vidact-Elevated") runs this same toolkit at high integrity inside your
# interactive session. It is created once with a single UAC approval, logs every
# call, and can be removed with `elevate off`.
# ---------------------------------------------------------------------------

$script:ElevateTask = 'Vidact-Elevated'

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-ElevateDir {
    $d = Join-Path $env:LOCALAPPDATA 'Vidact'
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
    return $d
}

function Get-ElevateTask {
    try { return Get-ScheduledTask -TaskName $script:ElevateTask -ErrorAction Stop } catch { return $null }
}

function Show-ElevateStatus {
    $task = Get-ElevateTask
    if (-not $task) { return 'elevate=off (no task; run: elevate setup)' }
    $state = try { [string]$task.State } catch { 'unknown' }
    $level = try { [string]$task.Principal.RunLevel } catch { 'unknown' }
    $last = try { [string]$task.LastRunTime } catch { '' }
    $code = try { [string]$task.LastTaskResult } catch { '' }
    return "elevate=on task=$($script:ElevateTask) runlevel=$level state=$state last_run='$last' last_result=$code"
}

function Start-ElevateSetup {
    $setup = Join-Path $here 'elevate-setup.ps1'
    if (-not (Test-Path $setup)) { throw "Missing $setup" }
    if (Test-IsAdmin) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $setup
        if ($LASTEXITCODE -ne 0) { throw "Setup failed with exit code $LASTEXITCODE." }
        $task = Get-ElevateTask
        return "elevate-setup=ok task=$($script:ElevateTask) runlevel=$($task.Principal.RunLevel)"
    }
    Write-Output 'Approval needed once: click Yes on the Windows prompt.'
    try {
        $p = Start-Process -FilePath 'powershell.exe' -Verb RunAs -PassThru -Wait `
            -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $setup)
    } catch {
        throw 'Approval was declined. Nothing changed. Run "elevate setup" again whenever you want it.'
    }
    $task = Get-ElevateTask
    if (-not $task) { throw "Setup was cancelled or failed (exit $($p.ExitCode)). Nothing was changed." }
    $level = try { [string]$task.Principal.RunLevel } catch { 'unknown' }
    return "elevate-setup=ok task=$($script:ElevateTask) runlevel=$level (no more prompts)"
}

function Stop-Elevate {
    $task = Get-ElevateTask
    if (-not $task) { return 'elevate-off=ok (it was not set up)' }
    $removed = $false
    try {
        Unregister-ScheduledTask -TaskName $script:ElevateTask -Confirm:$false -ErrorAction Stop
        $removed = $true
    } catch { }
    if (-not $removed) {
        $setup = Join-Path $here 'elevate-setup.ps1'
        Write-Output 'Approval needed once to remove it: click Yes on the Windows prompt.'
        try {
            $p = Start-Process -FilePath 'powershell.exe' -Verb RunAs -PassThru -Wait `
                -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $setup, '-Remove')
        } catch {
            throw 'Approval was declined, so the task is still there. Run "elevate off" again to retry.'
        }
        $removed = -not (Get-ElevateTask)
    }
    if (-not $removed) {
        throw 'The task is still there. Run elevate-setup.ps1 -Remove from an elevated PowerShell.'
    }
    return 'elevate-off=ok (task removed; nothing runs as admin any more)'
}

function Invoke-Elevated {
    param([string[]]$ArgList, [int]$TimeoutSeconds = 120)

    if ($ArgList.Count -eq 0) { throw 'Give a verb to run elevated, for example: elevate list Taskmgr' }

    if (Test-IsAdmin) {
        # Already elevated: no need to go round the task.
        $out = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here 'win.ps1') @ArgList 2>&1 |
            ForEach-Object { "$_" })
        $code = $LASTEXITCODE
        foreach ($l in $out) { Write-Output $l }
        if ($code -ne 0) {
            $last = if ($out.Count) { $out[-1] } else { '' }
            throw "elevate failed (already admin) verb=$($ArgList[0]) code=$code $last"
        }
        return "elevate=ok local=True admin=True verb=$($ArgList[0]) code=0"
    }

    if (-not (Get-ElevateTask)) {
        throw "The elevated helper is not set up. Run once: powershell -NoProfile -ExecutionPolicy Bypass -File `"$here\win.ps1`" elevate setup"
    }

    $dir = Get-ElevateDir
    $jobFile = Join-Path $dir 'job.json'
    if (Test-Path $jobFile) {
        $age = (Get-Date) - (Get-Item $jobFile).LastWriteTime
        if ($age.TotalSeconds -lt 60) { throw 'Another elevated call is still running. Wait for it to finish.' }
        Remove-Item -LiteralPath $jobFile -Force -ErrorAction SilentlyContinue
    }

    $id = [guid]::NewGuid().ToString('N')
    $inner = @()
    if ($ArgList.Count -gt 1) { $inner = $ArgList[1..($ArgList.Count - 1)] }
    $job = [ordered]@{
        id   = $id
        verb = [string]$ArgList[0]
        args = @($inner)
        at   = (Get-Date).ToString('o')
    }
    $tmp = Join-Path $dir 'job.tmp'
    [System.IO.File]::WriteAllText($tmp, ($job | ConvertTo-Json -Depth 5),
        (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $jobFile -Force

    $run = & schtasks.exe /Run /TN $script:ElevateTask 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Could not start the elevated task: $($run -join ' ')" }

    $resultFile = Join-Path $dir ("result-" + $id + ".json")
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $res = $null
    while ((Get-Date) -lt $deadline) {
        if (Test-Path $resultFile) {
            try { $res = Get-Content -Raw -Encoding UTF8 -LiteralPath $resultFile | ConvertFrom-Json } catch { $res = $null }
            if ($res) { break }
        }
        Start-Sleep -Milliseconds 120
    }
    if (-not $res) {
        throw "The elevated helper did not answer within $TimeoutSeconds seconds. Try: elevate status"
    }
    Remove-Item -LiteralPath $resultFile -Force -ErrorAction SilentlyContinue

    $lines = @()
    if ($res.lines) { $lines = @($res.lines | ForEach-Object { [string]$_ }) }
    foreach ($l in $lines) { Write-Output $l }

    $meta = "admin=$($res.admin) integrity=$($res.integrity) ms=$($res.ms)"
    if ($res.error) {
        throw "elevate failed verb=$($ArgList[0]) code=$($res.code) $meta error=$($res.error)"
    }
    if ([int]$res.code -ne 0) {
        $last = if ($lines.Count) { $lines[-1] } else { '' }
        throw "elevate failed verb=$($ArgList[0]) code=$($res.code) $meta $last"
    }
    return "elevate=ok verb=$($ArgList[0]) code=0 $meta"
}

function Invoke-Verb {
    param([string[]]$ArgList)

                if ($ArgList.Count -eq 0) { throw 'Give a verb: list, active, find, focus, type, keys, click, rect, move, close, shot, wait, see, ocr, findtext, run, clip-get, clip-set, clip-restore, uia, uia-text, uia-click, uia-set, elevate.' }

    $verb = $ArgList[0].ToLowerInvariant()
    $rest = @()
    if ($ArgList.Count -gt 1) { $rest = $ArgList[1..($ArgList.Count - 1)] }
    $rawRest = @($rest)

    $first = $false
    $force = $false
    $bg = $false
    $clean = New-Object System.Collections.ArrayList
    foreach ($a in $rest) {
        if ($a -eq '--first') { $first = $true; continue }
        if ($a -eq '--force') { $force = $true; continue }
        # --bg: deliver input by posted messages. Never focuses a window and
        # never moves the real cursor, so the user keeps working elsewhere.
        if ($a -eq '--bg') { $bg = $true; continue }
        [void]$clean.Add($a)
    }
    $rest = $clean.ToArray()

    switch ($verb) {
        'list' {
            $hidden = $false
            $filter = $null
            foreach ($a in $rest) {
                if ($a -eq '--all') { $hidden = $true } else { $filter = $a }
            }
            $rows = @(Get-Windows -IncludeHidden $hidden)
            if ($filter) { $rows = @($rows | Where-Object { Test-Match -Win $_ -Selector $filter }) }
            foreach ($w in $rows) { Show-Win -Win $w }
            return "count=$($rows.Count)"
        }
        'active' {
            $h = [WindowCtl.Ctrl]::Foreground()
            $w = [WindowCtl.Ctrl]::Get($h)
            if ($w) { Show-Win -Win $w } else { 'no foreground window' }
            return
        }
        'find' {
            $w = Get-ActionTarget -Selector $rest[0] -First:$first -Force:$force
            Show-Win -Win $w
            return "hwnd=0x$($w.Hwnd.ToString('X'))"
        }
        'focus' {
            $w = Get-ActionTarget -Selector $rest[0] -First:$first -Force:$force
            if ($bg) {
                return "focus=refused 0x$($w.Hwnd.ToString('X')) mode=bg reason=background_runs_never_take_focus"
            }
            $ok = [WindowCtl.Ctrl]::Focus($w.Hwnd)
            return "focus=$ok 0x$($w.Hwnd.ToString('X')) $($w.Title)"
        }
        'type' {
            $w = Get-NamedTarget -Selector $rest[0] -Verb 'type' -Force $force
            # 12 ms between keys: fast, and no dropped characters in Notepad and Explorer.
            $delay = 12
            $parts = New-Object System.Collections.ArrayList
            for ($i = 1; $i -lt $rest.Count; $i++) {
                if ($rest[$i] -eq '--delay') { $i++; $delay = [int]$rest[$i]; continue }
                [void]$parts.Add($rest[$i])
            }
            $text = ($parts -join ' ')
            if (-not $text) { throw 'Give the text to type.' }
            if ($bg) {
                # Posted straight to the window's own edit control: the window
                # is never focused and the user is never interrupted.
                $beforeBg = Get-WindowTextSafe -Hwnd $w.Hwnd
                if (-not [WindowCtl.Ctrl]::PostText($w.Hwnd, $text, $delay)) {
                    return "type=failed 0x$($w.Hwnd.ToString('X')) chars=$($text.Length) mode=bg"
                }
                Start-Sleep -Milliseconds 250
                $afterBg = Get-WindowTextSafe -Hwnd $w.Hwnd
                if ($afterBg.Length -gt 0 -and $afterBg.Contains($text.Trim())) {
                    return "type=ok 0x$($w.Hwnd.ToString('X')) chars=$($text.Length) verified=yes mode=bg"
                }
                $proofBg = if ($afterBg -ne $beforeBg) { 'verified=changed' } else { 'verified=no' }
                $statusBg = if ($afterBg -ne $beforeBg) { 'ok' } else { 'sent' }
                return "type=$statusBg 0x$($w.Hwnd.ToString('X')) chars=$($text.Length) $proofBg mode=bg"
            }
            $before = Get-WindowTextSafe -Hwnd $w.Hwnd
            $how = 'input'
            if (-not [WindowCtl.Ctrl]::TypeText($w.Hwnd, $text, $delay)) {
                # Another app holds the foreground. Type into the window's own
                # control instead of giving up.
                if (-not [WindowCtl.Ctrl]::TypeTextDirect($w.Hwnd, $text)) {
                    return "type=failed 0x$($w.Hwnd.ToString('X'))"
                }
                $how = 'posted'
            }
            Start-Sleep -Milliseconds 250
            $after = Get-WindowTextSafe -Hwnd $w.Hwnd
            if ($after.Length -gt 0 -and $after.Contains($text.Trim())) {
                return "type=ok 0x$($w.Hwnd.ToString('X')) chars=$($text.Length) verified=yes how=$how"
            }
            $proof = if ($after -ne $before) { 'verified=changed' } else { 'verified=no' }
            $status = if ($after -ne $before) { 'ok' } else { 'sent' }
            return "type=$status 0x$($w.Hwnd.ToString('X')) chars=$($text.Length) $proof how=$how"
        }
        'keys' {
            if ($rest.Count -lt 2) { throw 'Give a window and the keys, for example: keys 0x1A2B "^s"' }
            $w = Get-NamedTarget -Selector $rest[0] -Verb 'keys' -Force $force
            $keys = ($rest[1..($rest.Count - 1)] -join ' ')
            $hex = '0x' + $w.Hwnd.ToString('X')

            $focus = [WindowCtl.Ctrl]::FocusedWindow($w.Hwnd)
            if ($bg) {
                # Background: the combo is posted to the window's own focused
                # control below. No focus change, and success still requires
                # visible evidence (the checks after sending decide).
            } else {
                # A key press reaches the window only when that window holds the keyboard
                # focus. SendInput sends to the focused thread, so check the focus first.
                # Another app can take the foreground back, so try three times.
                $fg = 0
                for ($try = 1; $try -le 3; $try++) {
                    [void][WindowCtl.Ctrl]::Focus($w.Hwnd)
                    Start-Sleep -Milliseconds 200
                    $fg = [WindowCtl.Ctrl]::Foreground()
                    if ($fg -eq $w.Hwnd) { break }
                }
                if ($fg -ne $w.Hwnd) {
                    $who = [WindowCtl.Ctrl]::Get($fg)
                    $name = if ($who) { "'$($who.Title)'" } else { 'none' }
                    return "keys=failed $hex keys=$keys reason=not_foreground focus=$name"
                }
                # The focus value read before the loop is stale when the window
                # was in the background, and focus can lag the foreground
                # switch. Re-read it now, refocusing while it settles.
                for ($try = 1; $try -le 5; $try++) {
                    $focus = [WindowCtl.Ctrl]::FocusedWindow($w.Hwnd)
                    if ($focus -ne 0) { break }
                    Start-Sleep -Milliseconds 200
                    [void][WindowCtl.Ctrl]::Focus($w.Hwnd)
                    Start-Sleep -Milliseconds 200
                }
                if ($focus -eq 0) {
                    return "keys=failed $hex keys=$keys reason=no_focus_control (this window turned input off)"
                }
                if ([WindowCtl.Ctrl]::RootWindow($focus) -ne $w.Hwnd) {
                    return "keys=failed $hex keys=$keys reason=focus_in_other_window focus=0x$($focus.ToString('X'))"
                }
            }

            $before = Get-WindowKeys
            $textBefore = Get-WindowTextSafe -Hwnd $w.Hwnd
            # Tab, Shift+Tab and F6 move the focus and change nothing else, so
            # the focus is evidence too. Without this they read as effect=none.
            $focusAtStart = [WindowCtl.Ctrl]::FocusedWindow($w.Hwnd)
            if ($bg) {
                if (-not [WindowCtl.Ctrl]::PostCombo($w.Hwnd, $keys)) {
                    return "keys=failed $hex keys=$keys mode=bg reason=post_refused"
                }
            } elseif (-not [WindowCtl.Ctrl]::SendCombo($w.Hwnd, $keys)) {
                return "keys=failed $hex keys=$keys reason=send_input_refused"
            }
            Start-Sleep -Milliseconds 500

            $evidence = New-Object System.Collections.ArrayList
            if (-not [WindowCtl.Ctrl]::Exists($w.Hwnd)) {
                [void]$evidence.Add('window_closed=yes')
            } else {
                $after = Get-WindowKeys
                $titleAfter = $after[[string]$w.Hwnd]
                $titleBefore = $before[[string]$w.Hwnd]
                $newWindows = @($after.Keys | Where-Object { -not $before.ContainsKey($_) })
                if ($newWindows.Count -gt 0) {
                    $titles = ($newWindows | ForEach-Object { $after[$_] }) -join ' | '
                    [void]$evidence.Add("new_window=$titles")
                }
                if ($titleAfter -and $titleBefore -and $titleAfter -ne $titleBefore) {
                    [void]$evidence.Add("title_changed='$titleAfter'")
                }
                $textAfter = Get-WindowTextSafe -Hwnd $w.Hwnd
                if ($textAfter -ne $textBefore) { [void]$evidence.Add('text_changed=yes') }
                $focusAfter = [WindowCtl.Ctrl]::FocusedWindow($w.Hwnd)
                if ($focusAfter -ne 0 -and $focusAfter -ne $focusAtStart) {
                    [void]$evidence.Add("focus_moved=0x$($focusAfter.ToString('X'))")
                }
            }
            $modeBg = if ($bg) { ' mode=bg' } else { '' }
            if ($evidence.Count -gt 0) {
                return "keys=ok $hex keys=$keys$modeBg focus=0x$($focus.ToString('X')) $($evidence -join ' ')"
            }
            return "keys=delivered $hex keys=$keys$modeBg focus=0x$($focus.ToString('X')) effect=none (key reached the window, but nothing visible changed)"
        }
        'click' {
            $w = Get-NamedTarget -Selector $rest[0] -Verb 'click' -Force $force
            $x = [int]$rest[1]
            $y = [int]$rest[2]
            $cursor = $rest -contains '--cursor'
            if ($bg -and $cursor) {
                return "click=failed 0x$($w.Hwnd.ToString('X')) at=$x,$y mode=bg reason=cursor_needs_foreground"
            }
            if ($bg) {
                # Posted to the child control under the point (buttons get
                # BM_CLICK). Works on covered windows; never moves the cursor.
                $childBg = [WindowCtl.Ctrl]::WindowAt($w.Hwnd, $x, $y)
                if ($childBg -eq 0) {
                    return "click=outside 0x$($w.Hwnd.ToString('X')) at=$x,$y mode=bg"
                }
                if (-not [WindowCtl.Ctrl]::PostClickAt($w.Hwnd, $x, $y)) {
                    return "click=failed 0x$($w.Hwnd.ToString('X')) at=$x,$y mode=bg reason=post_refused"
                }
                return "click=posted 0x$($w.Hwnd.ToString('X')) at=$x,$y into=0x$($childBg.ToString('X')) mode=bg"
            }
            if (-not [WindowCtl.Ctrl]::ClickAt($w.Hwnd, $x, $y, $cursor)) {
                return "click=failed 0x$($w.Hwnd.ToString('X')) at=$x,$y"
            }
            if ($cursor) {
                $pos = [WindowCtl.Ctrl]::CursorPosition()
                return "click=ok 0x$($w.Hwnd.ToString('X')) at=$x,$y cursor=$pos"
            }
            # A posted click is only real if a control of this window was under the point.
            $child = [WindowCtl.Ctrl]::WindowAt($w.Hwnd, $x, $y)
            if ($child -eq 0) {
                return "click=outside 0x$($w.Hwnd.ToString('X')) at=$x,$y"
            }
            $cls = [WindowCtl.Ctrl]::ClassName($child)
            # where=control means a real control got the click. where=frame means
            # there was no control under the point, so only the window got it.
            $where = if ([long]$child -eq [long]$w.Hwnd) { 'frame' } else { 'control' }
            return "click=posted 0x$($w.Hwnd.ToString('X')) at=$x,$y into=0x$($child.ToString('X')) class=$cls where=$where"
        }
        'rect' {
            $w = Get-ActionTarget -Selector $rest[0] -First:$first -Force:$force
            Show-Win -Win $w
            return "rect=$($w.Left),$($w.Top) $($w.Width)x$($w.Height)"
        }
        'move' {
            $w = Get-ActionTarget -Selector $rest[0] -First:$first -Force:$force
            $x = [int]$rest[1]
            $y = [int]$rest[2]
            $cw = 0
            $ch = 0
            if ($rest.Count -ge 4) { $cw = [int]$rest[3] }
            if ($rest.Count -ge 5) { $ch = [int]$rest[4] }
            [void][WindowCtl.Ctrl]::Move($w.Hwnd, $x, $y, $cw, $ch)
            Start-Sleep -Milliseconds 150
            $now = [WindowCtl.Ctrl]::Get($w.Hwnd)
            $moved = ([Math]::Abs($now.Left - $x) -le 2) -and ([Math]::Abs($now.Top - $y) -le 2)
            $sized = $true
            if ($cw -gt 0 -and $ch -gt 0) {
                $sized = ([Math]::Abs($now.Width - $cw) -le 4) -and ([Math]::Abs($now.Height - $ch) -le 4)
            }
            $status = if ($moved -and $sized) { 'ok' } else { 'differs' }
            return "move=$status rect=$($now.Left),$($now.Top) $($now.Width)x$($now.Height) 0x$($w.Hwnd.ToString('X'))"
        }
        'close' {
            $w = Get-NamedTarget -Selector $rest[0] -Verb 'close' -Force $force
            [void][WindowCtl.Ctrl]::Close($w.Hwnd)
            $closed = $false
            for ($i = 0; $i -lt 10; $i++) {
                Start-Sleep -Milliseconds 100
                if (-not [WindowCtl.Ctrl]::Exists($w.Hwnd)) { $closed = $true; break }
            }
            $status = if ($closed) { 'ok' } else { 'blocked' }
            return "close=$status 0x$($w.Hwnd.ToString('X')) $($w.Title)"
        }
        'shot' {
            # The path may be the second word or follow --file.
            $path = $null
            $parts = New-Object System.Collections.ArrayList
            for ($i = 0; $i -lt $rest.Count; $i++) {
                if ($rest[$i] -eq '--file') {
                    if ($i + 1 -ge $rest.Count) { throw 'Give an image path after --file.' }
                    $i++
                    $path = $rest[$i]
                    continue
                }
                [void]$parts.Add($rest[$i])
            }
            if (-not $path -and $parts.Count -ge 2) { $path = $parts[1] }
            $w = Get-ActionTarget -Selector $parts[0] -First:$first -Force:$force
            if (-not $path) { $path = Join-Path $env:TEMP ("vidact-shot-{0}.png" -f $w.Hwnd.ToString('X')) }
            if (-not [System.IO.Path]::IsPathRooted($path)) {
                $path = Join-Path (Get-Location) $path
            }
            $parent = Split-Path -Parent $path
            if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                New-Item -ItemType Directory -Force -Path $parent | Out-Null
            }
            if (-not [WindowCtl.Ctrl]::SaveShot($w.Hwnd, $path)) {
                return "shot=failed file=$path"
            }
            $bytes = (Get-Item -LiteralPath $path).Length
            $status = if ($bytes -gt 1000) { 'ok' } else { 'small' }
            return "shot=$status bytes=$bytes file=$path"
        }
        'wait' {
            $selector = $rest[0]
            $seconds = 10
            if ($rest.Count -ge 2) { $seconds = [double]$rest[1] }
            $deadline = (Get-Date).AddSeconds($seconds)
            while ((Get-Date) -lt $deadline) {
                $hit = $null
                try { $hit = Find-Target -Selector $selector -IncludeHidden $true -First } catch { }
                if ($hit) {
                    return "wait=found 0x$($hit.Hwnd.ToString('X')) $($hit.Title)"
                }
                Start-Sleep -Milliseconds 120
            }
            throw "No window matched '$selector' in $seconds seconds."
        }
        'see' {
            # One look. Prints every line with the screen position of its first
            # word, so it can be read and then clicked. --screen reads the whole
            # desktop; --behind reads a covered window without raising it.
            $screen = ($rest -contains '--screen')
            $behind = ($rest -contains '--behind')
            $sel = @($rest | Where-Object { $_ -and $_ -ne '--screen' -and $_ -ne '--behind' } | Select-Object -First 1)
            if ($screen -or $sel.Count -eq 0) {
                Show-ScreenText
                return
            }
            $w = Get-ActionTarget -Selector $sel[0] -First:$first -Force:$force
            $mode = if ($behind) { 'behind' } else { 'auto' }
            Show-WindowText -Win $w -Mode $mode
            return
        }
        'ocr' {
            # Read text from a window, a covered window, a piece of the screen,
            # or any image file.
            $behind = $rest -contains '--behind'
            $screen = $rest -contains '--screen'
            $scale = 0.0
            $file = $null
            $sel = New-Object System.Collections.ArrayList
            for ($i = 0; $i -lt $rest.Count; $i++) {
                $a = $rest[$i]
                if ($a -eq '--behind' -or $a -eq '--screen') { continue }
                if ($a -eq '--scale') {
                    if ($i + 1 -ge $rest.Count) { throw 'Give a number after --scale.' }
                    $i++
                    $scale = [double]$rest[$i]
                    continue
                }
                if ($a -eq '--file') {
                    if ($i + 1 -ge $rest.Count) { throw 'Give an image path after --file.' }
                    $i++
                    $file = $rest[$i]
                    continue
                }
                [void]$sel.Add($a)
            }
            if ($sel.Count -eq 0 -and -not $file -and -not $screen -and -not $behind) { throw 'Give a window, --file <image>, or --screen.' }

            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            if ($file) {
                $lines = Get-OcrImageFile -Path $file -Scale $scale
                $where = "file=$file"
            } elseif ($screen) {
                $lines = Get-OcrScreen -Scale $scale
                $where = 'screen'
            } else {
                $w = Get-ActionTarget -Selector $sel[0] -First:$first -Force:$force
                $mode = if ($behind) { 'behind' } else { 'auto' }
                $lines = Get-OcrWords -Hwnd $w.Hwnd -Scale $scale -Mode $mode
                $where = '0x' + $w.Hwnd.ToString('X')
            }
            foreach ($line in $lines) { Write-Output $line.Text }
            $words = 0
            foreach ($line in $lines) { $words += $line.Words.Count }
            $sw.Stop()
            $status = if ($lines.Count -eq 0) { 'empty' } else { 'ok' }
            return "ocr=$status lines=$($lines.Count) words=$words $where scale=$($script:lastOcrScale) ms=$($sw.ElapsedMilliseconds)"
        }
        'findtext' {
            if ($rest.Count -lt 2) { throw 'Give a window and the text, for example: findtext Notepad "Save As" --click' }
            $click = $rest -contains '--click'
            $modeBg = if ($bg) { ' mode=bg' } else { '' }
            $onScreen = $rest[0] -eq '--screen'
            $words = @($rest[1..($rest.Count - 1)] | Where-Object { $_ -ne '--click' })
            $needle = ($words -join ' ')
            if ($onScreen) {
                $lines = Get-OcrScreen
                $hit = Find-TextInLines -Lines $lines -Needle $needle
                if (-not $hit) { throw "Text '$needle' was not found on the screen." }
                if (-not $click) {
                    return "found='$($hit.Text)' at=$($hit.X),$($hit.Y) on=screen$modeBg"
                }
                if ($bg) {
                    # Posted to whichever window owns the point: no cursor
                    # move, no focus change.
                    $intoBg = [WindowCtl.Ctrl]::PostClickAtPoint($hit.X, $hit.Y)
                    if ($intoBg -eq 0) {
                        return "found='$($hit.Text)' at=$($hit.X),$($hit.Y) click=outside mode=bg"
                    }
                    return "found='$($hit.Text)' at=$($hit.X),$($hit.Y) click=posted mode=bg into=0x$($intoBg.ToString('X'))"
                }
                if (-not [WindowCtl.Ctrl]::ClickScreen($hit.X, $hit.Y)) {
                    return "found='$($hit.Text)' at=$($hit.X),$($hit.Y) click=failed"
                }
                return "found='$($hit.Text)' at=$($hit.X),$($hit.Y) click=ok cursor=$([WindowCtl.Ctrl]::CursorPosition())"
            }
            # A click by found text is still a click: it needs a named window.
            if ($click) { $w = Get-NamedTarget -Selector $rest[0] -Verb 'findtext --click' -Force $force }
            else { $w = Get-ActionTarget -Selector $rest[0] -First:$first -Force:$force }
            $lines = Get-OcrWords -Hwnd $w.Hwnd
            $hit = Find-TextInLines -Lines $lines -Needle $needle
            if (-not $hit) { throw "Text '$needle' was not found in that window." }
            if (-not $click) {
                return "found='$($hit.Text)' at=$($hit.X),$($hit.Y)$modeBg"
            }
            if ($bg) {
                # Posted to the child control under the found point (buttons
                # get BM_CLICK). The window is never focused or raised.
                $cxBg = [int]$hit.X - $w.Left
                $cyBg = [int]$hit.Y - $w.Top
                $intoBg = [WindowCtl.Ctrl]::WindowAt($w.Hwnd, $cxBg, $cyBg)
                if ($intoBg -eq 0 -or -not [WindowCtl.Ctrl]::PostClickAt($w.Hwnd, $cxBg, $cyBg)) {
                    return "found='$($hit.Text)' at=$($hit.X),$($hit.Y) click=outside mode=bg"
                }
                return "found='$($hit.Text)' at=$($hit.X),$($hit.Y) click=posted mode=bg into=0x$($intoBg.ToString('X'))"
            }
            [void][WindowCtl.Ctrl]::Focus($w.Hwnd)
            Start-Sleep -Milliseconds 150
            if (-not [WindowCtl.Ctrl]::ClickScreen($hit.X, $hit.Y)) {
                return "found='$($hit.Text)' at=$($hit.X),$($hit.Y) click=failed"
            }
            return "found='$($hit.Text)' at=$($hit.X),$($hit.Y) click=ok cursor=$([WindowCtl.Ctrl]::CursorPosition())"
        }
        'clip-get' {
            $t = Get-Clipboard -Raw -ErrorAction SilentlyContinue
            if ($null -eq $t) { $t = '' }
            $flat = ([string]$t) -replace "`r?`n", ' / '
            return "clip_text='$flat' chars=$($t.Length)"
        }
        'clip-set' {
            # Save the old text before anything is replaced.
            $parts = New-Object System.Collections.ArrayList
            $hold = 0
            for ($i = 0; $i -lt $rest.Count; $i++) {
                if ($rest[$i] -eq '--hold') { $i++; $hold = [int]$rest[$i]; continue }
                [void]$parts.Add($rest[$i])
            }
            $text = ($parts -join ' ')
            if (-not $text) { throw 'Give the text for clip-set.' }
            $backup = Save-ClipboardText
            Set-Clipboard -Value $text
            if ($hold -gt 0) {
                # For a paste: give the app time to read it, then put the old text back.
                Start-Sleep -Milliseconds $hold
                Set-Clipboard -Value $backup.Text
                return "clip=set chars=$($text.Length) restored=yes after=${hold}ms backup=$($backup.Path)"
            }
            return "clip=set chars=$($text.Length) restored=no (run: clip-restore) backup=$($backup.Path)"
        }
        'clip-restore' {
            $file = if ($rest.Count -ge 1 -and $rest[0]) { [string]$rest[0] } else { '' }
            if (-not $file) {
                $last = Join-Path (Get-ClipboardDir) 'last.txt'
                if (Test-Path $last) { $file = (Get-Content -LiteralPath $last -Raw).Trim() }
            }
            if (-not $file -or -not (Test-Path $file)) { throw 'No clipboard backup found. clip-set makes one.' }
            $old = [System.IO.File]::ReadAllText($file)
            Set-Clipboard -Value $old
            return "clip=restored chars=$($old.Length) from=$file"
        }
        'run' {
            $what = ($rest -join ' ')
            if (-not $what) { throw 'Give a program, file or web address to start.' }
            $p = Start-Process $what -PassThru
            return "run=ok pid=$($p.Id) $what"
        }
        'uia' {
            $w = Get-ActionTarget -Selector $rest[0] -First:$first -Force:$force
            $max = 60
            for ($i = 1; $i -lt $rest.Count; $i++) { if ($rest[$i] -eq '--max') { $i++; $max = [int]$rest[$i] } }
            $rows = Get-UiaRows -Hwnd $w.Hwnd -Max $max
            foreach ($r in $rows) { Write-Output $r }
            return "uia count=$($rows.Count) 0x$($w.Hwnd.ToString('X'))"
        }
        'uia-text' {
            $w = Get-ActionTarget -Selector $rest[0] -First:$first -Force:$force
            $text = Get-UiaText -Hwnd $w.Hwnd
            if ($text) { Write-Output $text }
            return "uia-text chars=$($text.Length)"
        }
        'uia-click' {
            # --inside <parent name> searches inside one control only. That is how
            # you reach a button that hides until its parent is active or hovered.
            $w = Get-NamedTarget -Selector $rest[0] -Verb 'uia-click' -Force $force
            $inName = $null
            $parts = New-Object System.Collections.ArrayList
            for ($i = 1; $i -lt $rest.Count; $i++) {
                if ($rest[$i] -eq '--inside') {
                    if ($i + 1 -ge $rest.Count) { throw 'Give a control name after --inside.' }
                    $i++
                    $inName = $rest[$i]
                    continue
                }
                [void]$parts.Add($rest[$i])
            }
            $name = ($parts -join ' ')
            if (-not $name) { throw 'Give a control name, for example: uia-click Notepad "Close Tab" --inside "notes.txt"' }

            $parentEl = $null
            if ($inName) {
                $parentEl = Find-UiaElement -Hwnd $w.Hwnd -Name $inName
                if (-not $parentEl) { throw "No control named '$inName' in that window." }
                $parentEl = Get-UiaContainer -Element $parentEl
            }
            $hit = Find-UiaElement -Hwnd $w.Hwnd -Name $name -Parent $parentEl

            [void][WindowCtl.Ctrl]::Focus($w.Hwnd)
            Start-Sleep -Milliseconds 200

            if ($bg) {
                # Background: no focus, no screen click, no cursor move. Only control
                # patterns and a posted click to the control's own window.
                if (-not $hit) { throw "No control named '$name' in that window." }
                $type = $hit.Current.ControlType.ProgrammaticName -replace 'ControlType\.', ''
                $bgHow = ''
                $pat = $null
                try { if ($hit.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pat)) { $pat.Invoke(); $bgHow = 'invoked' } } catch { }
                if (-not $bgHow) { try { if ($hit.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$pat)) { $pat.Select(); $bgHow = 'selected' } } catch { } }
                if (-not $bgHow) { try { if ($hit.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$pat)) { $pat.Toggle(); $bgHow = 'toggled' } } catch { } }
                if (-not $bgHow) {
                    $nat = 0
                    try { $nat = [long]$hit.Current.NativeWindowHandle } catch { }
                    if ($nat -ne 0 -and [WindowCtl.Ctrl]::ClickHwnd($nat)) { $bgHow = "posted 0x$($nat.ToString('X'))" }
                }
                if (-not $bgHow) { return "uia-click=failed name=$name type=$type mode=bg (no background method works; nothing was pressed)" }
                Start-Sleep -Milliseconds 300
                $after = Find-UiaElement -Hwnd $w.Hwnd -Name $name
                $gone = if (-not $after) { 'gone=yes' } else { 'gone=no' }
                return "uia-click=ok name=$name type=$type how=$bgHow mode=bg $gone"
            }

            if (-not $hit -and $parentEl) {
                # A tab shows its close button only while it is the active tab.
                $sel = $null
                if ($parentEl.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sel)) {
                    try {
                        $sel.Select()
                        Start-Sleep -Milliseconds 450
                        if (-not [WindowCtl.Ctrl]::Exists($w.Hwnd)) {
                            $w = Find-Target -Selector "pid:$($w.Pid)" -First
                        }
                        $parentEl = Find-UiaElement -Hwnd $w.Hwnd -Name $inName
                        if ($parentEl) {
                            $parentEl = Get-UiaContainer -Element $parentEl
                            $hit = Find-UiaElement -Hwnd $w.Hwnd -Name $name -Parent $parentEl
                        }
                    } catch { }
                }
            }
            if (-not $hit) { throw "No control named '$name' in that window." }
            $type = $hit.Current.ControlType.ProgrammaticName -replace 'ControlType\.', ''

            # No guessing clicks: a blind click can press the wrong control.
            $how = Invoke-UiaElement -Element $hit -Hwnd $w.Hwnd
            if (-not $how) {
                return "uia-click=failed name=$name type=$type (no pattern works and no safe place to click)"
            }
            Start-Sleep -Milliseconds 500
            if (-not [WindowCtl.Ctrl]::Exists($w.Hwnd)) {
                return "uia-click=ok name=$name type=$type how=$how window_closed=yes"
            }
            if ($inName) {
                # With --inside, the proof is that the parent went away.
                $parentAfter = Find-UiaElement -Hwnd $w.Hwnd -Name $inName
                if (-not $parentAfter) { return "uia-click=ok name=$name type=$type how=$how parent_gone=yes" }
                $after = Find-UiaElement -Hwnd $w.Hwnd -Name $name -Parent (Get-UiaContainer -Element $parentAfter)
                $gone = if (-not $after) { 'gone=yes' } else { 'gone=no' }
                return "uia-click=ok name=$name type=$type how=$how $gone"
            }
            $after = Find-UiaElement -Hwnd $w.Hwnd -Name $name
            $gone = if (-not $after) { 'gone=yes' } else { 'gone=no' }
            return "uia-click=ok name=$name type=$type how=$how $gone"
        }
        'uia-set' {
            if ($rest.Count -lt 3) { throw 'Give a window, a control name and a value.' }
            $w = Get-NamedTarget -Selector $rest[0] -Verb 'uia-set' -Force $force
            $name = $rest[1]
            $value = ($rest[2..($rest.Count - 1)] -join ' ')
            $hit = Find-UiaElement -Hwnd $w.Hwnd -Name $name
            if (-not $hit) { throw "No control named '$name' in that window." }
            $pattern = $null
            if (-not $hit.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) {
                throw "Control '$name' does not accept text."
            }
            $pattern.SetValue($value)
            $back = ''
            try { $back = $pattern.Current.Value } catch { }
            $status = if ($back -eq $value) { 'ok' } else { 'differs' }
            return "uia-set=$status name=$($hit.Current.Name) chars=$($value.Length)"
        }
        'elevate' {
            if ($rawRest.Count -lt 1) {
                throw 'Usage: elevate setup | status | off | <any verb> [args...]'
            }
            $sub = $rawRest[0].ToLowerInvariant()
            if ($sub -eq 'status') { return (Show-ElevateStatus) }
            if ($sub -eq 'off' -or $sub -eq 'remove') { return (Stop-Elevate) }
            if ($sub -eq 'setup') {
                if ($rawRest -contains '-Remove' -or $rawRest -contains '--remove') { return (Stop-Elevate) }
                return (Start-ElevateSetup)
            }
            return (Invoke-Elevated -ArgList $rawRest)
        }
        default {
            throw "Unknown verb '$verb'. Use: list, active, find, focus, type, keys, click, rect, move, close, shot, wait, see, ocr, findtext, run, clip-get, clip-set, clip-restore, uia, uia-text, uia-click, uia-set, elevate."
        }
    }
}

$argv = @()
foreach ($a in $Rest) { $argv += [string]$a }

if ($argv.Count -gt 0 -and $argv[0] -eq '--batch') {
    # --batch with no file reads the verbs from the pipe, so no temp file is
    # needed. "--batch -" also works, but PowerShell can eat the lone dash.
    $file = if ($argv.Count -ge 2) { [string]$argv[1] } else { '' }
    if (-not $file -or $file -eq '-') {
        if ([Console]::IsInputRedirected) { $lines = @([Console]::In.ReadToEnd() -split "\r?\n") }
        else { throw 'Give a file path after --batch, or pipe the verbs in.' }
    }
    else { $lines = [System.IO.File]::ReadAllLines($file) }
    $n = 0
    foreach ($line in $lines) {
        $t = $line.Trim()
        if ($t.Length -eq 0) { continue }
        if ($t.StartsWith('#')) { continue }
        $n++
        # Keep one verb's lines on their own lines, not run together.
        $out = Invoke-Verb -ArgList (Split-ArgLine -Line $t)
        $body = if ($null -eq $out) { '' } else { ($out | ForEach-Object { [string]$_ }) -join "`n" }
        Write-Output ("[" + $n + "] " + $body)
    }
    return
}

# ---- session mode ---------------------------------------------------------
# One PowerShell process, many verbs. Read a command line, run it, print the
# result, then print __END__ so the caller knows the answer is complete.
# The window handle and the compiled code stay loaded between commands.
if ($argv.Count -gt 0 -and $argv[0] -eq '--session') {
    # The banner and any start-up text is skipped by the caller up to this line.
    Write-Output '__READY__'
    [Console]::Out.Flush()
    while ($true) {
        $line = [Console]::In.ReadLine()
        if ($null -eq $line) { break }
        $t = $line.Trim()
        if ($t.Length -eq 0 -or $t.StartsWith('#')) { continue }
        if ($t -eq 'quit' -or $t -eq 'exit') { break }
        try {
            $out = Invoke-Verb -ArgList (Split-ArgLine -Line $t)
            if ($null -ne $out) { Write-Output (($out | ForEach-Object { [string]$_ }) -join "`n") }
        }
        catch {
            Write-Output ('__ERR ' + $_.Exception.Message.Replace("`n", ' | ').Replace("`r", ''))
        }
        Write-Output '__END__'
        [Console]::Out.Flush()
    }
    return
}

Write-Output (Invoke-Verb -ArgList $argv)
