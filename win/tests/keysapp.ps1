# keysapp.ps1 - a small window used to test the keys verb without touching other apps.
# It logs every control key it receives, so the test can prove the key arrived.
#   -Mode active    : a text box takes the keys. Ctrl+S marks the title, Ctrl+W closes.
#   -Mode disabled  : nothing can take the focus, so the keys verb must report a failure.

param(
    [string]$Name = 'winctl-keystest',
    [string]$Log = "$env:TEMP\winctl-keystest.log",
    [string]$Mode = 'active'
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$form = New-Object System.Windows.Forms.Form
$form.Text = $Name
$form.Width = 460
$form.Height = 300
$form.StartPosition = 'Manual'
$form.Left = 260
$form.Top = 200
$form.BackColor = [System.Drawing.Color]::FromArgb(32, 32, 32)

$label = New-Object System.Windows.Forms.Label
$label.Text = 'nothing pressed'
$label.Left = 20
$label.Top = 20
$label.Width = 400
$label.Height = 24
$label.ForeColor = [System.Drawing.Color]::White
$form.Controls.Add($label)

if ($Mode -eq 'active') {
    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true
    $box.Left = 20
    $box.Top = 60
    $box.Width = 400
    $box.Height = 160
    $box.BackColor = [System.Drawing.Color]::White
    $form.Controls.Add($box)
    $form.Add_Shown({ $box.Focus() })

    $form.KeyPreview = $true
    $form.Add_KeyDown({
        Add-Content -LiteralPath $Log -Value ('key ' + $_.KeyCode + ' ctrl=' + $_.Control)
        $label.Text = 'saw ' + $_.KeyCode
        if (-not $_.Control) { return }
        $key = $_.KeyCode.ToString()
        Add-Content -LiteralPath $Log -Value "ctrl+$key"
        $label.Text = "saw ctrl+$key"
        if ($key -eq 'S') {
            $form.Text = "saved:$Name"
            $_.SuppressKeyPress = $true
        }
        elseif ($key -eq 'W') {
            $_.SuppressKeyPress = $true
            $form.Close()
        }
    }.GetNewClosure())
}

[void]$form.ShowDialog()
