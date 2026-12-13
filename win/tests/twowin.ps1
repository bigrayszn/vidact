# twowin.ps1 - two windows from one process, used to test the ambiguity guard.
# Window A holds a text box. Window B is the dialog that keeps the process alive.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$a = New-Object System.Windows.Forms.Form
$a.Text = 'winctl-guard A'
$a.Width = 360
$a.Height = 220
$a.Left = 180
$a.Top = 180

$box = New-Object System.Windows.Forms.TextBox
$box.Left = 20
$box.Top = 20
$box.Width = 300
$a.Controls.Add($box)
$a.Add_Shown({ $box.Focus() })

$b = New-Object System.Windows.Forms.Form
$b.Text = 'winctl-guard B'
$b.Width = 360
$b.Height = 220
$b.Left = 560
$b.Top = 180

# B opens first so that A is the window with the focus.
$b.Show()
Start-Sleep -Milliseconds 200
$a.Show()
$a.Activate()
[void][System.Windows.Forms.Application]::Run($a)
