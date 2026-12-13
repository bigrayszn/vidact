# imagewin.ps1 - a window that only paints text as pixels. It has no controls
# and no text API, so only a picture reader can see its words.

param([string]$Log = "$env:TEMP\winctl-imagewin.log")

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$form = New-Object System.Windows.Forms.Form
$form.Text = 'winctl-imagewin'
$form.Width = 560
$form.Height = 320
$form.StartPosition = 'Manual'
$form.Left = 300
$form.Top = 260
$form.BackColor = [System.Drawing.Color]::White

$form.Add_Paint({
    param($sender, $e)
    $g = $e.Graphics
    $g.Clear([System.Drawing.Color]::White)
    $big = New-Object System.Drawing.Font('Segoe UI', 22, [System.Drawing.FontStyle]::Bold)
    $mid = New-Object System.Drawing.Font('Segoe UI', 14)
    $g.DrawString('IMAGE WINDOW 42', $big, [System.Drawing.Brushes]::Black, 24, 40)
    $g.DrawString('no text api here', $mid, [System.Drawing.Brushes]::DarkSlateGray, 24, 120)
    $g.DrawRectangle([System.Drawing.Pens]::SteelBlue, 24, 170, 220, 60)
    $g.DrawString('PRESS HERE', $mid, [System.Drawing.Brushes]::Black, 44, 182)
}.GetNewClosure())

$form.Add_MouseDown({
    Add-Content -LiteralPath $Log -Value ("click " + $_.X + ',' + $_.Y)
}.GetNewClosure())

[void]$form.ShowDialog()
