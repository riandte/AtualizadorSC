Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ====================================================
# CONFIGURAÇÕES E UTILITÁRIOS
# ====================================================
function Get-ScriptPath {
    if ($PSScriptRoot) {
        return $PSScriptRoot
    }
    elseif ($MyInvocation.MyCommand.Path) {
        return Split-Path -Parent $MyInvocation.MyCommand.Path
    }
    else {
        # Fallback para o diretório atual se nada mais funcionar
        return Get-Location
    }
}

$BasePath = Get-ScriptPath
$ConfigFile = Join-Path $BasePath "backup.config.json"

function Select-Folder($Title, $StartPath = "") {
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = $Title
    if ($StartPath) { $dlg.SelectedPath = $StartPath }
    if ($dlg.ShowDialog() -ne "OK") { return $null }
    return $dlg.SelectedPath
}

function Select-File($Title, $Filter = "Todos os arquivos (*.*)|*.*") {
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = $Title
    $dlg.Filter = $Filter
    if ($dlg.ShowDialog() -ne "OK") { return $null }
    return $dlg.FileName
}

function Find-Program($DefaultPaths) {
    foreach ($path in $DefaultPaths) {
        if (Test-Path $path) { return $path }
    }
    return $null
}

# ====================================================
# GERENCIAMENTO DE CONFIGURAÇÃO
# ====================================================
function Load-Or-Create-Config {
    $Defaults = @{
        FB_User     = "SYSDBA"
        FB_Password = "masterkey"
        MaxBackups  = 10
    }

    # Tenta carregar se existir
    if (Test-Path $ConfigFile) {
        try {
            $Loaded = Get-Content $ConfigFile -Raw | ConvertFrom-Json
            
            # Validação simples
            if (-not $Loaded.BackupDir) { throw "Configuração inválida (sem BackupDir)" }
            
            # Mesclar defaults
            foreach ($key in $Defaults.Keys) {
                if (-not $Loaded.PSObject.Properties[$key]) {
                    Add-Member -InputObject $Loaded -MemberType NoteProperty -Name $key -Value $Defaults[$key]
                }
            }
            return $Loaded
        }
        catch {
            # Se der erro, renomeia o inválido e prossegue para criar um novo
            Rename-Item $ConfigFile "$ConfigFile.invalid.$(Get-Date -Format 'yyyyMMddHHmm').json" -Force -ErrorAction SilentlyContinue
        }
    }

    # Se chegou aqui, precisa criar a configuração
    [System.Windows.Forms.MessageBox]::Show("Configuração inicial necessária.`nO arquivo será criado em: $ConfigFile", "Backup ShopCash", "OK", "Information")

    $BackupDir = Select-Folder "Selecione a pasta onde ficarão os backups"
    if (-not $BackupDir) { exit }

    $LogDir = Join-Path $BackupDir "logs"
    if (!(Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir | Out-Null }

    $DB_File = Select-File "Selecione o banco Firebird (.FDB)" "Firebird DB (*.fdb)|*.fdb"
    if (-not $DB_File) { exit }

    $Gbak = Find-Program @(
        "C:\Program Files\Firebird\Firebird_4_0\gbak.exe",
        "C:\Program Files (x86)\Firebird\Firebird_4_0\gbak.exe",
        "C:\Program Files\Firebird\Firebird_3_0\bin\gbak.exe",
        "C:\Program Files (x86)\Firebird\Firebird_3_0\bin\gbak.exe",
        "C:\Program Files\Firebird\Firebird_2_5\bin\gbak.exe",
        "C:\Program Files (x86)\Firebird\Firebird_2_5\bin\gbak.exe"
    )
    if (-not $Gbak) { $Gbak = Select-File "Localize o gbak.exe" "Executáveis (*.exe)|*.exe" }

    $SevenZip = Find-Program @(
        "C:\Program Files\7-Zip\7z.exe",
        "C:\Program Files (x86)\7-Zip\7z.exe"
    )
    if (-not $SevenZip) { $SevenZip = Select-File "Localize o 7z.exe" "Executáveis (*.exe)|*.exe" }

    $Config = @{
        BackupDir   = $BackupDir
        LogDir      = $LogDir
        DB_File     = $DB_File
        GBAK_EXE    = $Gbak
        SevenZip    = $SevenZip
        FB_User     = $Defaults.FB_User
        FB_Password = $Defaults.FB_Password
        MaxBackups  = $Defaults.MaxBackups
    }

    # Salva estritamente no local do EXE
    try {
        $Config | ConvertTo-Json -Depth 3 | Set-Content -Path $ConfigFile -Encoding UTF8 -ErrorAction Stop
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show("Erro ao salvar configuração em: $ConfigFile`n`n$_", "Erro Fatal", "OK", "Error")
        exit 1
    }

    return $Config
}

$Config = Load-Or-Create-Config

# ====================================================
# PREPARAÇÃO
# ====================================================
# Apenas define variáveis que não dependem do JSON para serem usadas posteriormente
# Paths finais serão definidos na execução para garantir frescor

# ====================================================
# INTERFACE GRÁFICA
# ====================================================
$form = New-Object System.Windows.Forms.Form
$form.Text = "Backup ShopCash"
$form.Size = New-Object System.Drawing.Size(420, 160)
$form.StartPosition = "CenterScreen"
# Topmost removido para permitir minimizar
$form.FormBorderStyle = "FixedDialog"
$form.MaximizeBox = $false

$label = New-Object System.Windows.Forms.Label
$label.Size = New-Object System.Drawing.Size(380, 20)
$label.Location = New-Object System.Drawing.Point(20, 20)
$form.Controls.Add($label)

$progress = New-Object System.Windows.Forms.ProgressBar
$progress.Size = New-Object System.Drawing.Size(380, 20)
$progress.Location = New-Object System.Drawing.Point(20, 50)
$progress.Style = "Continuous"
$form.Controls.Add($progress)

# ====================================================
# CORREÇÃO TÉCNICA: GERENCIAMENTO DE ESTADO DA JANELA
# ====================================================
# Corrige o problema da "janela zumbi" ao restaurar da barra de tarefas.
# O evento Resize é disparado pelo OS quando o usuário clica para restaurar.
$form.Add_Resize({
    # Se o estado NÃO for minimizado (significa que o usuário tentou restaurar)
    if ($form.WindowState -ne [System.Windows.Forms.FormWindowState]::Minimized) {
        # Força o estado Normal (resetando qualquer flag de maximização incorreta)
        $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
        # Força a janela para o topo da pilha de renderização do Windows
        $form.BringToFront()
        # Garante o foco para forçar a repintura (WM_PAINT)
        $form.Activate()
    }
})

$form.Show()
$form.Refresh()

function Update-Status($Msg, $IsMarquee = $false) {
    $label.Text = $Msg
    if ($IsMarquee) {
        if ($progress.Style -ne "Marquee") {
            $progress.Style = "Marquee"
            $progress.MarqueeAnimationSpeed = 30
        }
    } else {
        if ($progress.Style -ne "Continuous") {
            $progress.Style = "Continuous"
        }
        $progress.Value = 100
    }
    [System.Windows.Forms.Application]::DoEvents()
}

# ====================================================
# EXECUÇÃO
# ====================================================
try {
    # 1. Validação Robusta de Variáveis Críticas
    # Garante que as variáveis do JSON existam e sejam strings válidas
    if (-not $Config.BackupDir -or [string]::IsNullOrWhiteSpace($Config.BackupDir)) { throw "Diretório de Backup não definido." }
    if (-not $Config.DB_File -or [string]::IsNullOrWhiteSpace($Config.DB_File)) { throw "Arquivo de Banco de Dados não definido." }
    if (-not $Config.GBAK_EXE -or [string]::IsNullOrWhiteSpace($Config.GBAK_EXE)) { throw "Executável GBAK não definido." }
    if (-not $Config.SevenZip -or [string]::IsNullOrWhiteSpace($Config.SevenZip)) { throw "Executável 7-Zip não definido." }

    # 2. Geração Automática de Caminhos Derivados
    # Garante que os caminhos existam e sejam válidos no momento da execução
    $timestamp    = Get-Date -Format "yyyyMMdd_HHmm"
    $TempFBK      = Join-Path $Config.BackupDir "shopcash120.fbk"
    $ZipFile      = Join-Path $Config.BackupDir "shopcash120_$timestamp.zip"
    $LogFile      = Join-Path $Config.LogDir "backup_$timestamp.log"
    $ErrFile      = Join-Path $Config.LogDir "backup_$timestamp.err"

    # Define credenciais explicitamente (String)
    # Prioriza config se existir, senão usa fixo, garantindo nunca ser null
    $FB_User     = if (-not [string]::IsNullOrWhiteSpace($Config.FB_User)) { [string]$Config.FB_User } else { "SYSDBA" }
    $FB_Password = if (-not [string]::IsNullOrWhiteSpace($Config.FB_Password)) { [string]$Config.FB_Password } else { "masterkey" }

    # Função Helper para Execução Segura
    function Run-Task-Safe($ExePath, $Arguments, $LogPath, $ErrPath, $ErrorMsg, $VerifyFile = $null) {
        # Validação final de nulos no array de argumentos
        if ($Arguments -contains $null) {
            throw "ArgumentList contém valores nulos. Abortando execução externa."
        }

        $workDir = Split-Path -Parent $ExePath
        
        # Arquivos temporários para capturar saída sem sobrescrever o log principal
        $tempOut = [System.IO.Path]::GetTempFileName()
        $tempErr = [System.IO.Path]::GetTempFileName()

        try {
            # Removemos -Wait para poder atualizar a UI
            $p = Start-Process `
                -FilePath $ExePath `
                -ArgumentList $Arguments `
                -WorkingDirectory $workDir `
                -NoNewWindow `
                -PassThru `
                -RedirectStandardOutput $tempOut `
                -RedirectStandardError $tempErr
            
            # Loop manual para manter a UI responsiva (Marquee)
            while (-not $p.HasExited) {
                [System.Windows.Forms.Application]::DoEvents()
                Start-Sleep -Milliseconds 50
            }
            
            # Garante que o processo finalizou e o ExitCode está disponível
            $p.WaitForExit()

            # Anexa saída padrão ao log principal
            if (Test-Path $tempOut) {
                $outContent = Get-Content $tempOut -Raw
                if (-not [string]::IsNullOrWhiteSpace($outContent)) {
                    Add-Content $LogPath "`n=== OUTPUT: $(Split-Path $ExePath -Leaf) ===`n$outContent"
                }
            }

            # Anexa erros ao log principal
            if (Test-Path $tempErr) {
                $errContent = Get-Content $tempErr -Raw
                if (-not [string]::IsNullOrWhiteSpace($errContent)) {
                    Add-Content $LogPath "`n=== ERROR: $(Split-Path $ExePath -Leaf) ===`n$errContent"
                }
            }
        }
        finally {
            Remove-Item $tempOut -ErrorAction SilentlyContinue
            Remove-Item $tempErr -ErrorAction SilentlyContinue
        }

        # Lógica de Validação Híbrida
        if ($VerifyFile) {
            # Modo Verificação de Arquivo (GBAK e 7-Zip): Valida existência e tamanho, ignora ExitCode (útil se ExitCode for null)
            if (-not (Test-Path $VerifyFile)) {
                throw "$ErrorMsg`nMotivo: O arquivo de saída não foi encontrado: $VerifyFile"
            }
            
            $fItem = Get-Item $VerifyFile
            # Validação de tamanho mínimo (1MB para DB, 1KB para logs/outros se fosse o caso, mantendo 1MB pois é backup)
            if ($fItem.Length -lt 1MB) {
                throw "$ErrorMsg`nMotivo: O arquivo gerado é inválido ou muito pequeno ($($fItem.Length) bytes). Esperado > 1MB."
            }
        }
        else {
            # Modo Padrão: Aceita 0 (Sucesso) e 1 (Warning)
            # Verifica se ExitCode é nulo antes de comparar
            if ($null -eq $p.ExitCode) {
                 Add-Content $LogPath "AVISO: ExitCode não retornado pelo processo."
            }
            elseif ($p.ExitCode -ne 0 -and $p.ExitCode -ne 1) {
                throw "$ErrorMsg`nExitCode: $($p.ExitCode)"
            }
        }
    }

    # Etapa 1: Firebird Backup
    Update-Status "Gerando backup do banco de dados..." $true
    Add-Content $LogFile "Iniciando backup do Firebird..."
    
    # Construção do Array de Argumentos (GBAK)
    $gbakArgs = @(
        "-b",
        "-SE", "localhost:service_mgr",
        "-user", $FB_User,
        "-password", $FB_Password,
        $Config.DB_File,
        $TempFBK
    )
    
    # Passa $TempFBK como arquivo de verificação para ignorar ExitCode do GBAK
    Run-Task-Safe $Config.GBAK_EXE $gbakArgs $LogFile $ErrFile "Falha ao gerar backup do Firebird (GBAK). Verifique o log." $TempFBK
    Add-Content $LogFile "Backup do Firebird concluído com sucesso."

    # Etapa 2: Compactação
    Update-Status "Compactando arquivo de backup..." $true
    Add-Content $LogFile "Iniciando compactação..."
    
    # Construção do Array de Argumentos (7-Zip)
    $zipArgs = @(
        "a",
        "-tzip",
        $ZipFile,
        $TempFBK,
        "-mx=3"
    )

    # Passamos $ZipFile para validar se o arquivo foi criado, contornando o erro de ExitCode vazio
    Run-Task-Safe $Config.SevenZip $zipArgs $LogFile $ErrFile "Falha ao compactar o arquivo (7-Zip)." $ZipFile
    Add-Content $LogFile "Compactação concluída com sucesso."

    # Limpeza Temp
    if (Test-Path $TempFBK) { Remove-Item $TempFBK -Force -ErrorAction SilentlyContinue }

    # Etapa 3: Rotação de Logs e Backups
    Update-Status "Limpando arquivos antigos..." $true
    
    # Limpar Zips
    Get-ChildItem $Config.BackupDir -Filter "shopcash_*.zip" | 
        Sort-Object LastWriteTime -Descending | 
        Select-Object -Skip $Config.MaxBackups | 
        Remove-Item -Force -ErrorAction SilentlyContinue

    # Limpar Logs
    Get-ChildItem $Config.LogDir -Filter "backup_*.log" | 
        Sort-Object LastWriteTime -Descending | 
        Select-Object -Skip $Config.MaxBackups | 
        Remove-Item -Force -ErrorAction SilentlyContinue

    Update-Status "Concluído!" 100
    Start-Sleep -Seconds 1
    
    # Foco na janela antes de mostrar a mensagem
    $form.Activate()
    [System.Windows.Forms.MessageBox]::Show($form, "Backup realizado com sucesso!", "Sucesso", "OK", "Information")
    
    $form.Close()
}
catch {
    $form.Close()
    [System.Windows.Forms.MessageBox]::Show("Erro fatal durante a execução:`n$_", "Erro Crítico", "OK", "Error")
}

exit 0
