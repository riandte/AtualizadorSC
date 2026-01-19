<#
.SYNOPSIS
    ShopCash Updater Launcher - Arquitetura Portable (Single Folder)
    
.DESCRIPTION
    Gerencia a verificação, download e aplicação de atualizações do ecossistema ShopCash.
    Opera em modo PORTABLE: Todos os arquivos (EXE, DLL, Scripts, Configs) residem na mesma pasta.
    Não depende de caminhos absolutos, variáveis de ambiente ou instalação prévia.

.NOTES
    Versionamento: Major.Minor.Patch.Build (App) vs Major.Minor.Build (DB)
    Estrutura: FLAT (Tudo na raiz onde o script/exe roda)
#>

# ==============================================================================
# 0. INICIALIZAÇÃO E TIPOS
# ==============================================================================

param(
    [string]$TargetApp = "ShopCash",
    [switch]$NoLaunch        # Se $true, não inicia o app após atualizar
)

Add-Type -AssemblyName PresentationFramework, System.Windows.Forms, System.IO.Compression.FileSystem
Add-Type @" 
using System; 
using System.Runtime.InteropServices; 
public static class Win32 { 
  [DllImport("user32.dll")] 
  public static extern bool SetForegroundWindow(IntPtr hWnd); 
}
"@

# Garante que erro no script pare a execução se não tratado
$ErrorActionPreference = "Stop"

# ==============================================================================
# 1. CONFIGURAÇÃO CENTRALIZADA (SINGLE SOURCE OF TRUTH)
# ==============================================================================

$Global:Config = @{
    AppName           = "ShopCash"
    
    # Definição Estrita dos Módulos
    Modules           = @(
        @{ Name="ShopCash";    Exe="ShopCash.exe";    Critical=$true  },
        @{ Name="Pedidos";     Exe="pedidos.exe";     Critical=$false },
        @{ Name="Service";     Exe="service.exe";     Critical=$false },
        @{ Name="Faturamento"; Exe="faturamento.exe"; Critical=$false },
        @{ Name="CaixaNFCe";   Exe="caixa_nfce.exe";  Critical=$false },
        @{ Name="CaixaNFe";    Exe="caixa_nfe.exe";   Critical=$false },
        @{ Name="MDFe";        Exe="mdfe.exe";        Critical=$false }
    )

    GitHubOwner       = "connectsoft-apps"
    GitHubRepo        = "shopcash-updates"
    
    HttpTimeoutSec    = 5
    DownloadTimeoutSec= 120
    CacheTTLHours     = 3
    CacheFileName     = "update.cache.json"
    
    DBUser            = "SYSDBA"
    DBPass            = "masterkey"
}

# ==============================================================================
# 2. GERENCIAMENTO DE CAMINHOS E AMBIENTE (PORTABLE)
# ==============================================================================

function Get-Base-Directory {
    # 1. Modo Script (.ps1): PSScriptRoot é mandatório para não cair no System32
    if ($PSScriptRoot) { return $PSScriptRoot }

    # 2. Modo Compilado (.exe): BaseDirectory é a pasta do executável
    return [System.AppDomain]::CurrentDomain.BaseDirectory.TrimEnd('\')
}

# Inicialização de Variáveis de Caminho - TUDO NA MESMA PASTA
try {
    $Global:BaseDir = Get-Base-Directory
    
    # Validação de Segurança: Se BaseDir for System32 (erro comum de execução sem contexto), aborta
    if ($Global:BaseDir -like "*\System32*") {
        throw "Execução insegura detectada em System32. O script deve rodar no diretório da aplicação."
    }

    # Em arquitetura Portable, todos os diretórios são o mesmo
    $Global:InstallDir = $Global:BaseDir
    $Global:BinDir     = $Global:BaseDir
    $Global:UpdaterDir = $Global:BaseDir
    
} catch {
    Write-Host "ERRO CRÍTICO: Falha ao inicializar caminhos. $_"
    exit 1
}

# ==============================================================================
# 3. SISTEMA DE LOGS E DIAGNÓSTICO
# ==============================================================================

function Log-To-File {
    param(
        [string]$Message, 
        [string]$Type="INFO"
    )
    try {
        $LogPath = Join-Path $Global:BaseDir "updater.log"
        $Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $Line = "[$Timestamp] [$Type] $Message"
        Add-Content -Path $LogPath -Value $Line -Force
    } catch {
        Write-Host "Erro de Log: $_"
    }
}

function Log-Error { param($Message) Log-To-File -Message $Message -Type "ERROR" }

# ==============================================================================
# 4. INTERFACE GRÁFICA (UX)
# ==============================================================================

$script:GUI = @{ Form=$null; Label=$null; ProgressBar=$null }

function Init-GUI {
    [System.Windows.Forms.Application]::EnableVisualStyles()
    $script:GUI.Form = New-Object System.Windows.Forms.Form
    $script:GUI.Form.Text = "Atualização ShopCash"
    $script:GUI.Form.Size = New-Object System.Drawing.Size(450, 160)
    $script:GUI.Form.StartPosition = "CenterScreen"
    $script:GUI.Form.FormBorderStyle = "FixedDialog"
    $script:GUI.Form.MaximizeBox = $false
    $script:GUI.Form.ControlBox = $false
    $script:GUI.Form.TopMost = $true
    
    $MainPanel = New-Object System.Windows.Forms.Panel
    $MainPanel.Dock = "Fill"
    $MainPanel.Padding = New-Object System.Windows.Forms.Padding(20)
    
    $script:GUI.Label = New-Object System.Windows.Forms.Label
    $script:GUI.Label.Dock = "Top"
    $script:GUI.Label.Height = 40
    $script:GUI.Label.TextAlign = "MiddleCenter"
    $script:GUI.Label.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $script:GUI.Label.Text = "Iniciando..."
    
    $script:GUI.ProgressBar = New-Object System.Windows.Forms.ProgressBar
    $script:GUI.ProgressBar.Dock = "Bottom"
    $script:GUI.ProgressBar.Height = 25
    $script:GUI.ProgressBar.Style = "Marquee"
    
    $MainPanel.Controls.Add($script:GUI.Label)
    $MainPanel.Controls.Add($script:GUI.ProgressBar)
    $script:GUI.Form.Controls.Add($MainPanel)
    
    $script:GUI.Form.Show()
    [System.Windows.Forms.Application]::DoEvents()
}

function Update-Progress {
    param([string]$Message)
    if ($script:GUI.Form -and $script:GUI.Form.Visible) {
        $script:GUI.Label.Text = $Message
        [System.Windows.Forms.Application]::DoEvents()
    }
}

function Close-GUI {
    if ($script:GUI.Form) {
        $script:GUI.Form.Close()
        $script:GUI.Form.Dispose()
    }
}

function Show-Message {
    param(
        [string]$Message,
        [string]$Title="Aviso",
        [string]$Type="Info",
        [string]$Buttons="OK"
    )
    $IconMap = @{ "Info"="Information"; "Warning"="Warning"; "Error"="Error"; "Question"="Question" }
    $BtnMap  = @{ "OK"="OK"; "YesNo"="YesNo" }
    
    $Owner = if ($script:GUI.Form -and $script:GUI.Form.Visible) { $script:GUI.Form } else { $null }
    
    if (-not $Owner) {
        # FIX DEVOPS: MessageBox em EXE -noConsole
        # Em vez de Visible=$false (que oculta a janela e pode matar o modal filho),
        # usamos Opacity=0 e ShowInTaskbar=$false. 
        # A janela existe, está "visível" para o SO, mas invisível para o olho.
        $Dummy = New-Object System.Windows.Forms.Form
        $Dummy.TopMost = $true
        $Dummy.ShowInTaskbar = $false
        $Dummy.Opacity = 0
        $Dummy.FormBorderStyle = "None"
        $Dummy.StartPosition = "CenterScreen"
        $Dummy.Size = New-Object System.Drawing.Size(1, 1)
        $Dummy.Show()
        $Dummy.Activate() # Garante foco
        $Owner = $Dummy
    }
    
    return [System.Windows.Forms.MessageBox]::Show($Owner, $Message, $Title, $BtnMap[$Buttons], $IconMap[$Type])
}

function Focus-WindowByProcId {
    param([int]$TargetPid)
    try {
        $p = Get-Process -Id $TargetPid -ErrorAction Stop
        for ($i=0; $i -lt 50; $i++) {
            if ($p.MainWindowHandle -ne 0) { [Win32]::SetForegroundWindow($p.MainWindowHandle) | Out-Null; break }
            Start-Sleep -Milliseconds 100
            $p.Refresh()
        }
    } catch {}
}

# ==============================================================================
# 5. GERENCIAMENTO DE PROCESSOS (SEGURANÇA)
# ==============================================================================

function Stop-All-Modules {
    Log-To-File "Iniciando parada de módulos..."
    
    foreach ($Mod in $Global:Config.Modules) {
        $ExeName = $Mod.Exe
        $ProcName = [System.IO.Path]::GetFileNameWithoutExtension($ExeName)
        
        # BUSCA AMPLIADA (Legacy Support): shopcash120.exe, faturamento110.exe...
        # Procura processos que COMECEM com o nome base
        $Processes = Get-Process -Name "$ProcName*" -ErrorAction SilentlyContinue
        
        foreach ($Proc in $Processes) {
            try {
                # Validação RIGOROSA: Só mata se estiver rodando nesta pasta (Portable)
                $ProcPath = $Proc.MainModule.FileName
                
                if ($ProcPath -and $ProcPath.StartsWith($Global:BaseDir, [StringComparison]::OrdinalIgnoreCase)) {
                    Log-To-File "Finalizando módulo local: $($Proc.ProcessName) (PID: $($Proc.Id))"
                    Stop-Process -InputObject $Proc -Force -ErrorAction SilentlyContinue
                } else {
                    Log-To-File "Ignorando processo externo: $($Proc.ProcessName) ($ProcPath)"
                }
            } catch {
                Log-Error "Erro ao inspecionar/fechar processo $($Proc.ProcessName)`: $_"
            }
        }
    }
    
    Start-Sleep -Seconds 2
    $Running = @()
    foreach ($Mod in $Global:Config.Modules) {
        $ExeName = $Mod.Exe
        $ProcName = [System.IO.Path]::GetFileNameWithoutExtension($ExeName)
        # Check ampliado novamente
        $Procs = Get-Process -Name "$ProcName*" -ErrorAction SilentlyContinue
        foreach ($p in $Procs) {
             try {
                if ($p.MainModule.FileName.StartsWith($Global:BaseDir, [StringComparison]::OrdinalIgnoreCase)) {
                    $Running += $p.ProcessName
                }
             } catch {}
        }
    }
    
    if ($Running.Count -gt 0) {
        throw "Não foi possível fechar os seguintes módulos: $($Running -join ', '). Verifique se estão travados."
    }
    
    Log-To-File "Todos os módulos finalizados com sucesso."
}

function Start-Monitor {
    $exe = Join-Path $Global:BaseDir "monitor.exe"
    $ps1 = Join-Path $Global:BaseDir "monitor.ps1"
    if (Test-Path $exe) {
        Start-Process -FilePath $exe -WorkingDirectory $Global:BaseDir
    } elseif (Test-Path $ps1) {
        Start-Process -FilePath "powershell" -ArgumentList "-ExecutionPolicy Bypass -File `"$ps1`"" -WorkingDirectory $Global:BaseDir
    }
}

# ==============================================================================
# 6. LÓGICA DE VERSIONAMENTO
# ==============================================================================

function Get-Local-Version {
    # REGRA: Não assume parâmetros implícitos. Busca ShopCash.exe no BaseDir.
    $Path = Join-Path $Global:BaseDir $Global:Config.Modules[0].Exe # ShopCash.exe
    if (-not (Test-Path $Path)) { return [Version]"0.0.0.0" }
    
    try {
        $Info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
        if ($Info.FileVersion) { return [Version]$Info.FileVersion }
        return [Version]$Info.ProductVersion
    } catch {
        return [Version]"0.0.0.0"
    }
}

function Get-DB-Version {
    try {
        # Configurar PATH para priorizar DLLs locais (FirebirdSql.Data.FirebirdClient.dll)
        if ($env:PATH -notlike "*$Global:BaseDir*") {
            $env:PATH = "$Global:BaseDir;$env:PATH"
        }

        # Carregar DLL do FirebirdClient Managed (Pure .NET)
        $DllPath = Join-Path $Global:BaseDir "FirebirdSql.Data.FirebirdClient.dll"
        
        if (-not (Test-Path $DllPath)) { 
            Log-To-File "DLL Firebird (.NET Managed) não encontrada em $Global:BaseDir" "WARN"
            return $null 
        }
        
        try { Add-Type -Path $DllPath -ErrorAction Stop } catch { Log-To-File "Erro ao carregar DLL Managed: $_" "WARN"; return $null }
        
        # Ler INI da pasta atual
        $IniPath = Join-Path $Global:BaseDir "sc_config.ini"
        if (-not (Test-Path $IniPath)) { return $null }
        
        $Content = Get-Content $IniPath
        
        # Parsing Robusto
        $DBAlias = $null
        $ServerRaw = "localhost"
        $Pass    = "masterkey"
        
        foreach ($lineRaw in $Content) {
            # Remove comentários e espaços
            $line = $lineRaw.Split(';')[0].Split('#')[0].Trim()
            if ($line -match "^(.+?)=(.+)$") {
                $Key = $matches[1].Trim()
                $Value = $matches[2].Trim()
                
                if ($Key -eq "shopcash") { $DBAlias = $Value }
                if ($Key -eq "servername") { $ServerRaw = $Value }
                if ($Key -eq "Password") { $Pass = $Value }
            }
        }
        
        if (-not $DBAlias) { return $null }
        
        # Tratamento de Servername (IP/Porta) para TCP/IP
        $DbPort = 3050
        $DbHost = $ServerRaw

        # Suporta formatos: 192.168.0.1/3060 ou 192.168.0.1:3060
        if ($ServerRaw -match "^(.+?)[/:](\d+)$") {
            $DbHost = $matches[1]
            $DbPort = [int]$matches[2]
        }

        Log-To-File "DB Config (Managed) -> Host: $DbHost | Port: $DbPort | Alias: $DBAlias" "DEBUG"

        # Construir Connection String - MODO PURE MANAGED (ServerType=0)
        # Garante uso de TCP/IP e evita erros de DLL nativa (I/O Error, IndexOutOfBounds)
        $ConnStrBuilder = New-Object FirebirdSql.Data.FirebirdClient.FbConnectionStringBuilder
        $ConnStrBuilder.UserID = "SYSDBA"
        $ConnStrBuilder.Password = $Pass
        $ConnStrBuilder.Database = $DBAlias
        $ConnStrBuilder.DataSource = $DbHost
        $ConnStrBuilder.Port = $DbPort
        
        # Configuração Crítica para Managed Mode
        $ConnStrBuilder.ServerType = 0      # 0 = Standalone Managed Server (Pure .NET)
        $ConnStrBuilder.Charset = "NONE"
        $ConnStrBuilder.Pooling = $false    # Evita travar recursos em modo portable
        # $ConnStrBuilder.ClientLibrary = "" # Não definir ClientLibrary em modo Managed

        $Conn = New-Object FirebirdSql.Data.FirebirdClient.FbConnection($ConnStrBuilder.ToString())
        
        try {
            $Conn.Open()
        } catch {
            Log-To-File "FALHA CONEXÃO DB (Managed): $_" "WARN"
            return $null
        }
        
        $Ver = $null
        try {
            $Cmd = $Conn.CreateCommand()
            $Cmd.CommandText = "SELECT ver_major, ver_minor, ver_build FROM tabparam"
            $Reader = $Cmd.ExecuteReader()
            
            if ($Reader.Read()) {
                if ($Reader.FieldCount -lt 3) {
                    Log-To-File "Aviso: Tabela TabParam retornou menos colunas que o esperado." "WARN"
                } else {
                    $Major = if (-not $Reader.IsDBNull(0)) { [int]$Reader.GetValue(0) } else { 0 }
                    $Minor = if (-not $Reader.IsDBNull(1)) { [int]$Reader.GetValue(1) } else { 0 }
                    $Build = if (-not $Reader.IsDBNull(2)) { [int]$Reader.GetValue(2) } else { 0 }
                    
                    $Ver = [Version]"$Major.$Minor.0.$Build"
                    
                    if ($Ver -eq [Version]"0.0.0.0") {
                        Log-To-File "Aviso: Versão do banco retornou 0.0.0.0 ou vazia." "WARN"
                        $Ver = $null
                    }
                }
            } else {
                Log-To-File "Aviso: Tabela TabParam não retornou linhas." "WARN"
            }
        } catch {
            Log-To-File "Aviso: Erro ao ler dados da versão (SQL/Reader): $_" "WARN"
            $Ver = $null
        } finally {
            if ($Conn.State -eq "Open") { $Conn.Close() }
            $Conn.Dispose()
        }
        
        return $Ver
        
    } catch {
        Log-Error "Erro genérico ao processar versão do banco: $_"
        return $null
    }
}

function Get-Remote-Version {
    param($CacheFile)
    
    if (Test-Path $CacheFile) {
        try {
            $Json = Get-Content $CacheFile -Raw | ConvertFrom-Json
            $LastCheck = [DateTime]$Json.last_check
            if ((Get-Date) -lt $LastCheck.AddHours($Global:Config.CacheTTLHours)) {
                return @{ 
                    Version = [Version]$Json.json_data.version
                    Data = $Json.json_data 
                }
            }
        } catch {}
    }
    
    try {
        $Url = "https://raw.githubusercontent.com/$($Global:Config.GitHubOwner)/$($Global:Config.GitHubRepo)/main/latest.json"
        $Req = [System.Net.WebRequest]::Create($Url)
        $Req.Timeout = $Global:Config.HttpTimeoutSec * 1000
        $Resp = $Req.GetResponse()
        $Reader = New-Object System.IO.StreamReader($Resp.GetResponseStream())
        $Content = $Reader.ReadToEnd()
        $Reader.Close()
        
        $Data = $Content | ConvertFrom-Json
        $Ver = [Version]$Data.version
        
        @{ last_check=(Get-Date).ToString("o"); json_data=$Data } | ConvertTo-Json | Set-Content $CacheFile -Force
        
        return @{ Version=$Ver; Data=$Data }
        
    } catch {
        Log-Error "Erro ao buscar versão remota: $_"
        return $null
    }
}

# ==============================================================================
# 7. MOTOR DE ATUALIZAÇÃO
# ==============================================================================

function Perform-Update {
    param($RemoteInfo)
    
    # Define diretório temporário dentro da pasta do sistema (Portable)
    # Evita uso de %TEMP% (AppData) para cumprir restrição de portabilidade estrita
    $TempDir = Join-Path $Global:BaseDir ".update_temp_$(Get-Random)"
    New-Item -ItemType Directory -Path $TempDir -Force | Out-Null
    
    try {
        Init-GUI

        # 1. Verificação de módulos abertos (antes de qualquer download)
        Update-Progress "Verificando módulos abertos..."
        
        $OpenModules = @()

        foreach ($Mod in $Global:Config.Modules) {
            $ExeName = $Mod.Exe
            $ProcName = [System.IO.Path]::GetFileNameWithoutExtension($ExeName)
            $Procs = Get-Process -Name "$ProcName*" -ErrorAction SilentlyContinue
            foreach ($Proc in $Procs) {
                try {
                    $ProcPath = $Proc.MainModule.FileName
                    if ($ProcPath -and $ProcPath.StartsWith($Global:BaseDir, [StringComparison]::OrdinalIgnoreCase)) {
                        $OpenModules += "$($Proc.ProcessName) (PID: $($Proc.Id))"
                    }
                } catch {}
            }
        }

        if ($OpenModules.Count -gt 0) {
            $Msg = "O sistema está aberto.`r`n`r`nÉ necessário que feche o(s) seguinte(s) módulo(s) para prosseguir:`r`n`r`n" + ($OpenModules -join "`r`n") + "`r`n`r`nA atualização será abortada."
            Show-Message $Msg "Módulos abertos" "Warning" "OK" | Out-Null
            Log-To-File "Atualização abortada pelo usuário (Módulos abertos)."
            return
        }

        $DBVer = Get-DB-Version
        if ($DBVer) {
            $RVer = $RemoteInfo.Version
            if (($RVer.Major -ne $DBVer.Major) -or 
                ($RVer.Minor -ne $DBVer.Minor) -or 
                ($RVer.Revision -ne $DBVer.Revision)) {
                $DB_Status_Msg = "Incompatibilidade de Versão!`n`n" +
                                 "Banco de Dados: $DBVer`n" +
                                 "Nova Versão:    $RVer`n`n" +
                                 "O banco de dados não é compatível com esta atualização.`n" +
                                 "Entre em contato com o suporte para atualizar o banco."
                Show-Message $DB_Status_Msg "Atualização Bloqueada" "Error"
                Log-To-File "BLOQUEIO: Remoto ($RVer) incompatível com Banco ($DBVer)." "WARN"
                return
            }
        } else {
            Show-Message "Não foi possível obter a versão do banco de dados.`nA atualização foi bloqueada.`nEntre em contato com o suporte." "Atualização Bloqueada" "Error"
            Log-To-File "BLOQUEIO: Versão do banco de dados não pôde ser determinada durante Perform-Update." "WARN"
            return
        }

        Update-Progress "Baixando atualização..."
        
        $ZipUrl = $RemoteInfo.Data.assets.zip
        if (-not $ZipUrl) { throw "URL do ZIP não encontrada no JSON remoto." }
        
        $ZipPath = Join-Path $TempDir "update.zip"
        $WebClient = New-Object System.Net.WebClient
        
        # REGRA DEVOPS: Usar apenas operações síncronas para rede
        # Evita falhas de thread/evento em ambientes compilados
        try {
            $WebClient.DownloadFile($ZipUrl, $ZipPath)
        } finally {
            $WebClient.Dispose()
        }
        
        if (-not (Test-Path $ZipPath)) { throw "Falha no download: Arquivo não criado." }
        
        Update-Progress "Extraindo arquivos..."
        $ExtractDir = Join-Path $TempDir "Extracted"
        [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $ExtractDir)
        
        # Encontra a raiz do executável novo
        $NewMainExe = Get-ChildItem -Path $ExtractDir -Filter $Global:Config.Modules[0].Exe -Recurse | Select-Object -First 1
        
        if (-not $NewMainExe) {
            throw "Pacote inválido: $($Global:Config.Modules[0].Exe) não encontrado."
        }
        
        # A pasta pai do executável encontrado é a raiz do conteúdo a ser copiado
        $SourceRoot = $NewMainExe.Directory.FullName

        Update-Progress "Instalando nova versão..."
        
        # Cópia e Substituição (Flat)
        # Atenção: Se o script atual for o launcher.exe, não podemos sobrescrevê-lo enquanto roda.
        # Solução: Renomear o antigo para .old antes de copiar o novo.
        
        $SourceFiles = Get-ChildItem -Path $SourceRoot -Recurse
        
        foreach ($File in $SourceFiles) {
            if ($File.PSIsContainer) { continue }
            
            # Bloqueio de arquivos .ini (Preservar configuração local)
            if ($File.Extension -eq ".ini") {
                Log-To-File "Ignorando arquivo protegido (INI): $($File.Name)"
                continue
            }
            
            # Caminho relativo a partir da raiz de origem
            $RelPath = $File.FullName.Substring($SourceRoot.Length + 1)
            $DestPath = Join-Path $Global:BaseDir $RelPath
            
            # Cria subpastas se necessário (embora a regra seja flat, zip pode ter subpastas)
            $DestContainer = Split-Path $DestPath
            if (-not (Test-Path $DestContainer)) { New-Item -ItemType Directory -Path $DestContainer -Force | Out-Null }
            
            # Tratamento de Arquivo em Uso (Self-Update)
            if (Test-Path $DestPath) {
                try {
                    # Tenta deletar primeiro
                    Remove-Item $DestPath -Force -ErrorAction Stop
                } catch {
                    # Se falhar (arquivo em uso), tenta renomear para .old
                    $OldName = "$DestPath.old"
                    if (Test-Path $OldName) { Remove-Item $OldName -Force }
                    Rename-Item -Path $DestPath -NewName "$($File.Name).old" -Force
                }
            }
            
            Copy-Item -Path $File.FullName -Destination $DestPath -Force
        }
        
        Update-Progress "Limpando legados..."
        foreach ($Mod in $Global:Config.Modules) {
            if ($Mod.Exe -match "(.+)\.exe") {
                $Base = $matches[1]
                $Pattern = "^" + [regex]::Escape($Base) + "\d+\.exe$"
                $Legacy = Get-ChildItem -Path $Global:BaseDir | Where-Object { $_.Name -match $Pattern }
                foreach ($L in $Legacy) {
                    Log-To-File "Removendo: $($L.Name)"
                    Remove-Item $L.FullName -Force -ErrorAction SilentlyContinue
                }
            }
        }
        
        Show-Message "Sistema atualizado com sucesso!" "Sucesso" "Info" | Out-Null
        
    } catch {
        Log-Error "FALHA NA ATUALIZAÇÃO: $_"
        Show-Message "Erro na atualização: $_`nO sistema abrirá a versão antiga." "Erro" "Error" | Out-Null
    } finally {
        Close-GUI
        if (Test-Path $TempDir) { Remove-Item $TempDir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# ==============================================================================
# 8. MAIN
# ==============================================================================

function Main {
    Log-To-File "========================================"
    Log-To-File "INICIALIZANDO LAUNCHER (Portable) - v2.1 (Check DB Rigoroso)"
    Log-To-File "BaseDir: $Global:BaseDir"
    
    try {
        # REGRA: Chamada limpa sem parâmetros desnecessários
        $LocalVer  = Get-Local-Version
        $RemoteRes = Get-Remote-Version -CacheFile (Join-Path $Global:BaseDir $Global:Config.CacheFileName)
        $DBVer     = Get-DB-Version
        
        Log-To-File "Versões -> Local: $LocalVer | DB: $(if($DBVer){$DBVer}else{'N/A'}) | Remote: $(if($RemoteRes){$RemoteRes.Version}else{'Erro'})"
        
        $ShouldUpdate = $false
        
        if ($RemoteRes) {
            $RVer = $RemoteRes.Version
            
            # Lógica Hierárquica de Decisão (Corrigida: Mapeamento Negócio vs PowerShell)
            # Negócio: Major.Minor.Patch.Build -> PowerShell: Major.Minor.Build.Revision
            # Crítico (Negócio): Major, Minor, Build (4º dígito/Revision no PS)
            # Opcional (Negócio): Patch (3º dígito/Build no PS)
            
            # --- Definição de Flags ---

            # 1. Banco vs Local (Crítico: Major, Minor, Revision)
            # Nota: Revision é o 4º componente, tratado como Crítico nesta regra de negócio.
            $DB_Is_Critical_Newer = $false
            $DB_Is_Critical_Older = $false
            $DB_Is_Compatible      = $false
            
            if ($DBVer) {
                $DB_Is_Critical_Newer = ($DBVer.Major -gt $LocalVer.Major) -or 
                                        ($DBVer.Major -eq $LocalVer.Major -and $DBVer.Minor -gt $LocalVer.Minor) -or
                                        ($DBVer.Major -eq $LocalVer.Major -and $DBVer.Minor -eq $LocalVer.Minor -and $DBVer.Revision -gt $LocalVer.Revision)

                $DB_Is_Critical_Older = ($DBVer.Major -lt $LocalVer.Major) -or 
                                        ($DBVer.Major -eq $LocalVer.Major -and $DBVer.Minor -lt $LocalVer.Minor) -or
                                        ($DBVer.Major -eq $LocalVer.Major -and $DBVer.Minor -eq $LocalVer.Minor -and $DBVer.Revision -lt $LocalVer.Revision)

                $DB_Is_Compatible = (-not $DB_Is_Critical_Newer) -and (-not $DB_Is_Critical_Older)
            } else {
                 Log-To-File "BLOQUEIO: Versão do banco de dados não pôde ser determinada. Atualização não será executada." "WARN"
                 Show-Message "Não foi possível obter a versão do banco de dados.`nA atualização foi bloqueada.`nEntre em contato com o suporte." "Atualização Bloqueada" "Error" | Out-Null
            }

            # 2. Remoto vs Local (Crítico e Patch)
            $Remote_Is_Critical_Newer = $false
            $Remote_Is_Patch_Newer    = $false

            if ($RemoteRes) {
                # Verifica se Remoto é Crítico Maior (Major, Minor ou Revision/4º dígito)
                $Remote_Is_Critical_Newer = ($RVer.Major -gt $LocalVer.Major) -or 
                                            ($RVer.Major -eq $LocalVer.Major -and $RVer.Minor -gt $LocalVer.Minor) -or
                                            ($RVer.Major -eq $LocalVer.Major -and $RVer.Minor -eq $LocalVer.Minor -and $RVer.Revision -gt $LocalVer.Revision)
                
                # Verifica se Remoto é Apenas Patch Maior (Críticos iguais, Build/3º dígito maior)
                if ((-not $Remote_Is_Critical_Newer) -and 
                    ($RVer.Major -eq $LocalVer.Major) -and 
                    ($RVer.Minor -eq $LocalVer.Minor) -and 
                    ($RVer.Revision -eq $LocalVer.Revision) -and 
                    ($RVer.Build -gt $LocalVer.Build)) {
                    $Remote_Is_Patch_Newer = $true
                }
            }

            # --- Fluxo de Decisão ---

            # 1. Atualização OBRIGATÓRIA (Banco Crítico Maior)
            if ($DB_Is_Critical_Newer) {
                Log-To-File "MANDATORY: Banco ($DBVer) > Local ($LocalVer) [Critical: Maj/Min/Rev]."
                Show-Message "Atualização obrigatória necessária.`nO executável não é compatível com o banco de dados." "Atualização obrigatória" "Warning"
                $ShouldUpdate = $true
            }
            # 2. BLOQUEIO TOTAL (Banco Crítico Menor)
            elseif ($DB_Is_Critical_Older) {
                Log-To-File "BLOQUEIO: Banco ($DBVer) < Local ($LocalVer) [Critical: Maj/Min/Rev]." "WARN"
                Show-Message "Atenção! Inconsistência de versão detectada.`n`nO executável é mais recente que o banco de dados.`n`nEntre em contato com o suporte." "Atenção" "Warning" | Out-Null
                $ShouldUpdate = $false
            }
            # 3. Decisões Remotas (Apenas se Banco for Compatível)
            elseif ($DB_Is_Compatible) {
                
                # Validação Cruzada: Remoto vs Banco (Bloqueio de Inconsistência)
                $Remote_Compatible_With_DB = $true
                $DB_Status_Msg = ""

                if ($DBVer) {
                    # Negócio: Major.Minor.Patch.Build -> PS: Major.Minor.Build.Revision
                    # O Build de Negócio (Revision no PS) deve ser IDÊNTICO ao do Banco
                    
                    if (($RVer.Major -ne $DBVer.Major) -or 
                        ($RVer.Minor -ne $DBVer.Minor) -or 
                        ($RVer.Revision -ne $DBVer.Revision)) {
                        
                        $Remote_Compatible_With_DB = $false
                        
                        # Diagnóstico detalhado para o usuário
                        if ($DBVer.Major -lt $RVer.Major -or 
                           ($DBVer.Major -eq $RVer.Major -and $DBVer.Minor -lt $RVer.Minor) -or
                           ($DBVer.Major -eq $RVer.Major -and $DBVer.Minor -eq $RVer.Minor -and $DBVer.Revision -lt $RVer.Revision)) {
                            $DB_Status_Msg = "O Banco de Dados ($DBVer) é MENOR que a nova versão ($RVer).`nNecessário atualizar o banco primeiro."
                        } else {
                            $DB_Status_Msg = "O Banco de Dados ($DBVer) é MAIOR que a nova versão ($RVer).`nVersão remota obsoleta ou incorreta."
                        }
                    }
                }

                # A. Atualização OBRIGATÓRIA (Remoto Crítico Maior)
                if ($Remote_Is_Critical_Newer) {
                    if (-not $Remote_Compatible_With_DB) {
                        Log-To-File "BLOQUEIO: Remoto ($RVer) incompatível com Banco ($DBVer)." "WARN"
                        Show-Message "Atualização Bloqueada!`n`n$DB_Status_Msg`n`nEntre em contato com o suporte." "Bloqueio" "Warning"
                        $ShouldUpdate = $false
                    } else {
                        Log-To-File "MANDATORY: Remoto ($RVer) > Local ($LocalVer) [Critical: Maj/Min/Rev]."
                        Show-Message "Atualização obrigatória necessária.`nNova versão crítica disponível: $RVer" "Aviso" "Warning"
                        $ShouldUpdate = $true
                    }
                }
                # B. Atualização OPCIONAL (Remoto Apenas Patch Maior)
                elseif ($Remote_Is_Patch_Newer) {
                    
                    if (-not $Remote_Compatible_With_DB) {
                         Log-To-File "BLOQUEIO: Remoto ($RVer) incompatível com Banco ($DBVer) [Patch Check]." "WARN"
                         # Se for incompatível, nem pergunta.
                         $ShouldUpdate = $false
                    } else {
                        Log-To-File "OPTIONAL: Remoto ($RVer) Patch > Local ($LocalVer) [Optional: Build]."
                        if ((Show-Message "Há uma nova versão disponível.`n`nVersão atual: $LocalVer`nNova versão: $RVer.`n`nAtualizar?" "Questão" "Question" "YesNo") -eq "Yes") {
                            $ShouldUpdate = $true
                        }
                    }
                }
            }
        }
        
        if ($ShouldUpdate) {
            Perform-Update -RemoteInfo $RemoteRes
            Start-Monitor
        }
        
    } catch {
        Log-Error "Erro no fluxo principal: $_"
        Show-Message "Erro inesperado: $_" "Erro" "Error"
    }
    
    if (-not $NoLaunch) {
        $MainExe = Join-Path $Global:BaseDir $Global:Config.Modules[0].Exe
        if (Test-Path $MainExe) {
            Log-To-File "Iniciando aplicação: $MainExe"
            $proc = Start-Process -FilePath $MainExe -WorkingDirectory $Global:BaseDir -PassThru
            Focus-WindowByProcId $proc.Id
        } else {
            Show-Message "Executável não encontrado: $MainExe" "Erro Fatal" "Error"
        }
    }
}

Main
