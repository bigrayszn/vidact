# clicktest.ps1 - a small window that writes a line to a log on every click.
# Used to test the click verb without touching any other window.

param([string]$Log = "$env:TEMP\winctl-clicktest.log", [string]$Name = 'winctl-clicktest')

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$form = New-Object System.Windows.Forms.Form
$form.Text = $Name
$form.Width = 420
$form.Height = 320
$form.StartPosition = 'Manual'
$form.Left = 220
$form.Top = 220
$form.BackColor = [System.Drawing.Color]::FromArgb(32, 32, 32)

$button = New-Object System.Windows.Forms.Button
$button.Text = 'PRESS ME'
$button.Left = 30
$button.Top = 30
$button.Width = 200
$button.Height = 80

$label = New-Object System.Windows.Forms.Label
$label.Text = 'no click yet'
$label.Left = 30
$label.Top = 140
$label.Width = 320
$label.Height = 40
$label.ForeColor = [System.Drawing.Color]::White
$button.BackColor = [System.Drawing.Color]::White
$button.ForeColor = [System.Drawing.Color]::Black
$button.FlatStyle = 'Standard'
$button.UseVisualStyleBackColor = $false

$form.Controls.Add($button)
$form.Controls.Add($label)

$button.Add_Click({
    Add-Content -LiteralPath $Log -Value ('button ' + $this.FindForm().PointToClient([System.Windows.Forms.Cursor]::Position).ToString())
    $label.Text = 'BUTTON CLICKED'
}.GetNewClosure())

$form.Add_Click({
    $p = $this.PointToClient([System.Windows.Forms.Cursor]::Position)
    Add-Content -LiteralPath $Log -Value ('form ' + $p.X + ',' + $p.Y)
    $label.Text = 'FORM CLICKED'
}.GetNewClosure())

[void]$form.ShowDialog()
