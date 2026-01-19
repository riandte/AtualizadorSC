$executaveis = Get-ChildItem -Path . -Filter *.exe -File

if ($executaveis.Count -eq 0) {
    Write-Host "Nenhum arquivo .exe encontrado na pasta atual!" -ForegroundColor Yellow
    exit
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Variáveis globais para armazenar o modo e texto
$global:modoNome = "normal"
$global:textoModificador = ""

$form = New-Object System.Windows.Forms.Form
$form.Text = "Criar Atalhos"
$form.Size = New-Object System.Drawing.Size(420,500)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.Padding = New-Object System.Windows.Forms.Padding(10)

$listBox = New-Object System.Windows.Forms.CheckedListBox
$listBox.Location = New-Object System.Drawing.Point(10,10)
$listBox.Size = New-Object System.Drawing.Size(380,200)
$listBox.CheckOnClick = $true
$listBox.BorderStyle = 'Fixed3D'

foreach ($exe in $executaveis) {
    $listBox.Items.Add($exe.Name, $false) | Out-Null
}

$btnSelectAll = New-Object System.Windows.Forms.Button
$btnSelectAll.Location = New-Object System.Drawing.Point(10,220)
$btnSelectAll.Size = New-Object System.Drawing.Size(130,30)
$btnSelectAll.Text = "Selecionar Todos"
$btnSelectAll.Add_Click({
    for ($i = 0; $i -lt $listBox.Items.Count; $i++) {
        $listBox.SetItemChecked($i, $true)
    }
})
$form.Controls.Add($btnSelectAll)

$btnDeselectAll = New-Object System.Windows.Forms.Button
$btnDeselectAll.Location = New-Object System.Drawing.Point(150,220)
$btnDeselectAll.Size = New-Object System.Drawing.Size(130,30)
$btnDeselectAll.Text = "Deselecionar Todos"
$btnDeselectAll.Add_Click({
    for ($i = 0; $i -lt $listBox.Items.Count; $i++) {
        $listBox.SetItemChecked($i, $false)
    }
})
$form.Controls.Add($btnDeselectAll)

$checkboxPersonalizar = New-Object System.Windows.Forms.CheckBox
$checkboxPersonalizar.Location = New-Object System.Drawing.Point(10,260)
$checkboxPersonalizar.Size = New-Object System.Drawing.Size(200,25)
$checkboxPersonalizar.Text = "Personalizar nomes"
$checkboxPersonalizar.Add_Click({
    $textBoxNome.Enabled = $checkboxPersonalizar.Checked
    $labelInstrucao.Enabled = $checkboxPersonalizar.Checked
    $btnPrefixo.Enabled = $checkboxPersonalizar.Checked
    $btnSufixo.Enabled = $checkboxPersonalizar.Checked
    
    if (-not $checkboxPersonalizar.Checked) {
        $global:modoNome = "normal"
        $global:textoModificador = ""
        $statusLabel.Text = "Modo: Nomes originais"
        $statusLabel.ForeColor = [System.Drawing.Color]::Blue
    }
})
$form.Controls.Add($checkboxPersonalizar)

# Label para instrução
$labelInstrucao = New-Object System.Windows.Forms.Label
$labelInstrucao.Location = New-Object System.Drawing.Point(10,285)
$labelInstrucao.Size = New-Object System.Drawing.Size(380,20)
$labelInstrucao.Text = "Digite o texto para personalizar:"
$labelInstrucao.Enabled = $false
$form.Controls.Add($labelInstrucao)

$textBoxNome = New-Object System.Windows.Forms.TextBox
$textBoxNome.Location = New-Object System.Drawing.Point(10,310)
$textBoxNome.Size = New-Object System.Drawing.Size(380,25)
$textBoxNome.Enabled = $false
$form.Controls.Add($textBoxNome)

$panelBotoes = New-Object System.Windows.Forms.Panel
$panelBotoes.Location = New-Object System.Drawing.Point(10,340)
$panelBotoes.Size = New-Object System.Drawing.Size(380,35)

$btnPrefixo = New-Object System.Windows.Forms.Button
$btnPrefixo.Location = New-Object System.Drawing.Point(0,0)
$btnPrefixo.Size = New-Object System.Drawing.Size(120,30)
$btnPrefixo.Text = "Prefixar"
$btnPrefixo.Enabled = $false
$panelBotoes.Controls.Add($btnPrefixo)

$btnSufixo = New-Object System.Windows.Forms.Button
$btnSufixo.Location = New-Object System.Drawing.Point(130,0)
$btnSufixo.Size = New-Object System.Drawing.Size(120,30)
$btnSufixo.Text = "Sufixar"
$btnSufixo.Enabled = $false
$panelBotoes.Controls.Add($btnSufixo)

$btnLimpar = New-Object System.Windows.Forms.Button
$btnLimpar.Location = New-Object System.Drawing.Point(260,0)
$btnLimpar.Size = New-Object System.Drawing.Size(115,30)
$btnLimpar.Text = "Limpar"
$panelBotoes.Controls.Add($btnLimpar)

$form.Controls.Add($panelBotoes)

$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Location = New-Object System.Drawing.Point(10,385)
$statusLabel.Size = New-Object System.Drawing.Size(380,20)
$statusLabel.Text = "Modo: Nomes originais"
$statusLabel.ForeColor = [System.Drawing.Color]::Blue
$form.Controls.Add($statusLabel)

$btnCancelar = New-Object System.Windows.Forms.Button
$btnCancelar.Location = New-Object System.Drawing.Point(270,420)
$btnCancelar.Size = New-Object System.Drawing.Size(120,30)
$btnCancelar.Text = "Cancelar"
$btnCancelar.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
$form.Controls.Add($btnCancelar)

$btnConfirmar = New-Object System.Windows.Forms.Button
$btnConfirmar.Location = New-Object System.Drawing.Point(140,420)
$btnConfirmar.Size = New-Object System.Drawing.Size(120,30)
$btnConfirmar.Text = "Criar Atalhos"
$btnConfirmar.Add_Click({
    if (-not $checkboxPersonalizar.Checked) {
        $global:modoNome = "normal"
        $global:textoModificador = ""
    }
    
    $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $form.Close()
})
$form.Controls.Add($btnConfirmar)

# Eventos dos botões
$btnPrefixo.Add_Click({
    if ($textBoxNome.Text -ne "") {
        $global:modoNome = "prefixo"
        $global:textoModificador = $textBoxNome.Text
        $statusLabel.Text = "Modo: Prefixar com '$($global:textoModificador)'"
        $statusLabel.ForeColor = [System.Drawing.Color]::Green
    } else {
        $statusLabel.Text = "Digite um texto primeiro!"
        $statusLabel.ForeColor = [System.Drawing.Color]::Red
    }
})

$btnSufixo.Add_Click({
    if ($textBoxNome.Text -ne "") {
        $global:modoNome = "sufixo"
        $global:textoModificador = $textBoxNome.Text
        $statusLabel.Text = "Modo: Sufixar com '$($global:textoModificador)'"
        $statusLabel.ForeColor = [System.Drawing.Color]::Green
    } else {
        $statusLabel.Text = "Digite um texto primeiro!"
        $statusLabel.ForeColor = [System.Drawing.Color]::Red
    }
})

$btnLimpar.Add_Click({
    $global:modoNome = "normal"
    $global:textoModificador = ""
    $checkboxPersonalizar.Checked = $false
    $textBoxNome.Text = ""
    $textBoxNome.Enabled = $false
    $labelInstrucao.Enabled = $false
    $btnPrefixo.Enabled = $false
    $btnSufixo.Enabled = $false
    $statusLabel.Text = "Modo: Nomes originais"
    $statusLabel.ForeColor = [System.Drawing.Color]::Blue
})

$form.Controls.Add($listBox)
$form.AcceptButton = $btnConfirmar
$form.CancelButton = $btnCancelar

$result = $form.ShowDialog()

if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
    $desktopPath = [Environment]::GetFolderPath("Desktop")
    $contador = 0
    
    for ($i = 0; $i -lt $listBox.Items.Count; $i++) {
        if ($listBox.GetItemChecked($i)) {
            $nomeExe = $listBox.Items[$i]
            $exeCompleto = Join-Path (Get-Location).Path $nomeExe
            $nomeBase = [System.IO.Path]::GetFileNameWithoutExtension($nomeExe)
            
            switch ($global:modoNome) {
                "prefixo" {
                    # Adiciona espaço entre o prefixo e o nome
                    $nomeAtalho = "$($global:textoModificador) $nomeBase"
                }
                "sufixo" {
                    # Adiciona espaço entre o nome e o sufixo
                    $nomeAtalho = "$nomeBase $($global:textoModificador)"
                }
                default {
                    $nomeAtalho = $nomeBase
                }
            }
            
            $atalhoPath = Join-Path $desktopPath "$nomeAtalho.lnk"
            
            # Verifica se o atalho já existe para evitar sobrescrever
            $contadorAtalho = 1
            $atalhoOriginalPath = $atalhoPath
            
            while (Test-Path $atalhoPath) {
                # Adiciona número se já existir
                $nomeAtalho = "$nomeAtalho ($contadorAtalho)"
                $atalhoPath = Join-Path $desktopPath "$nomeAtalho.lnk"
                $contadorAtalho++
            }
            
            $WScriptShell = New-Object -ComObject WScript.Shell
            $atalho = $WScriptShell.CreateShortcut($atalhoPath)
            $atalho.TargetPath = $exeCompleto
            $atalho.WorkingDirectory = Split-Path $exeCompleto -Parent
            $atalho.Save()
            
            $contador++
        }
    }
    
    if ($contador -gt 0) {
        [System.Windows.Forms.MessageBox]::Show("$contador atalho(s) criado(s) na área de trabalho!", "Concluído", "OK", "Information")
    }
}