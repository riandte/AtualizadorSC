# Requer PowerShell 32-bits (x86) para compatibilidade com DLLs do ShopCash

# ==============================================================================
# GARANTIA DE EXECUÇÃO EM 32 BITS (x86)
# ==============================================================================
if ([IntPtr]::Size -eq 8) {
    Write-Warning "Detectado processo 64-bits. Reiniciando em modo 32-bits (x86)..."
    $PS32 = "$env:SystemRoot\SysWOW64\WindowsPowerShell\v1.0\powershell.exe"
    if (Test-Path $PS32) {
        & $PS32 -ExecutionPolicy Bypass -File $MyInvocation.MyCommand.Path $args
        exit
    } else {
        Write-Error "PowerShell 32-bits não encontrado em $PS32"
        exit 1
    }
}

$ErrorActionPreference = "Stop"

# ==============================================================================
# CONFIGURAÇÃO
# ==============================================================================

$Global:Config = @{
    AppName           = "ShopCash"
    MainExe           = "ShopCash.exe"
    GitHubOwner       = "connectsoft-apps"
    GitHubRepo        = "shopcash-updates"
    HttpTimeoutSec    = 5
    CacheFileName     = "update.cache.json"
    CacheTTLHours     = 2
}

# ==============================================================================
# FUNÇÕES BASE (PORTABLE)
# ==============================================================================

function Get-Base-Directory {
    if ($host.Name -match "ConsoleHost" -and $PSScriptRoot) { 
        return $PSScriptRoot 
    }
    if ([System.AppDomain]::CurrentDomain.FriendlyName -match "\.exe$") {
        return [System.AppDomain]::CurrentDomain.BaseDirectory.TrimEnd('\')
    }
    return Split-Path $MyInvocation.MyCommand.Path
}

try {
    $Global:BaseDir = Get-Base-Directory
    $LogFile = Join-Path $Global:BaseDir "validate_versions.log"
} catch {
    Write-Error "Falha ao determinar diretório base: $_"
    exit 1
}

# ==============================================================================
# FUNÇÃO DE LOG
# ==============================================================================
function Write-Log {
    param(
        [string]$Message,
        [string]$Level = "INFO",
        [ConsoleColor]$Color = "Gray",
        [switch]$NoConsole,
        [switch]$NoNewLine
    )
    
    $TimeStamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $LogLine = "[$TimeStamp] [$Level] $Message"
    
    try {
        Add-Content -Path $LogFile -Value $LogLine -ErrorAction SilentlyContinue
    } catch {}
    
    if (-not $NoConsole) {
        if ($NoNewLine) {
            Write-Host $Message -NoNewline -ForegroundColor $Color
        } else {
            Write-Host $Message -ForegroundColor $Color
        }
    }
}

function Pause-Exit {
    param([int]$Code = 0)
    Write-Log "Pressione Enter para fechar..." "INFO" "Yellow"
    Read-Host
    exit $Code
}

# Limpar log antigo
if (Test-Path $LogFile) { Remove-Item $LogFile -ErrorAction SilentlyContinue }
Write-Log "=== INICIANDO VALIDAÇÃO DE VERSÕES ===" "INIT" "Cyan"
Write-Log "Diretório Base: $Global:BaseDir" "INFO" "DarkGray"

# ==============================================================================
# FUNÇÕES DE LEITURA DE VERSÃO
# ==============================================================================

function Get-Local-Version {
    $Path = Join-Path $Global:BaseDir $Global:Config.MainExe
    if (-not (Test-Path $Path)) { 
        Write-Log "Executável não encontrado em: $Path" "WARN" "Yellow"
        return "ERRO: Executável não encontrado ($Path)" 
    }
    
    try {
        $Info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
        if ($Info.FileVersion) { return [Version]$Info.FileVersion }
        return [Version]$Info.ProductVersion
    } catch {
        Write-Log "Exceção ao ler versão local: $_" "ERROR" "Red"
        return "ERRO: Falha ao ler versão ($_) "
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
            return "ERRO: FirebirdSql.Data.FirebirdClient.dll não encontrado"
        }
        try { Add-Type -Path $DllPath -ErrorAction Stop } catch { return "ERRO: Falha ao carregar DLL ($_) " }

        # Ler INI da pasta atual
        $IniPath = Join-Path $Global:BaseDir "sc_config.ini"
        if (-not (Test-Path $IniPath)) { return "ERRO: sc_config.ini não encontrado" }
        
        $Content = Get-Content $IniPath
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
        
        if (-not $DBAlias) { return "ERRO: Alias shopcash nao definido no INI" }
        
        # Tratamento de Servername (IP/Porta) para TCP/IP
        $DbPort = 3050
        $DbHost = $ServerRaw

        # Suporta formatos: 192.168.0.1/3060 ou 192.168.0.1:3060
        if ($ServerRaw -match "^(.+?)[/:](\d+)$") {
            $DbHost = $matches[1]
            $DbPort = [int]$matches[2]
        }
        
        Write-Log "DB Config (Managed) -> Host: $DbHost | Port: $DbPort | Alias: $DBAlias" "DEBUG" "DarkGray"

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
        
        Write-Log "Conectando via .NET Managed Provider (TCP)..." "DEBUG" "DarkGray"
        
        $Conn = New-Object FirebirdSql.Data.FirebirdClient.FbConnection($ConnStrBuilder.ToString())
        
        try {
            $Conn.Open()
        } catch {
            return "ERRO: Falha ao conectar ao banco (Managed): $_ "
        }
        
        $ResultVersion = $null
        
        try {
            $Cmd = $Conn.CreateCommand()
            $Cmd.CommandText = "SELECT ver_major, ver_minor, ver_build FROM tabparam"
            
            $Reader = $Cmd.ExecuteReader()
            
            if ($Reader.Read()) {
                if ($Reader.FieldCount -lt 3) {
                     $ResultVersion = "ERRO: TabParam retornou colunas insuficientes"
                } else {
                    $Major = if (-not $Reader.IsDBNull(0)) { [int]$Reader.GetValue(0) } else { 0 }
                    $Minor = if (-not $Reader.IsDBNull(1)) { [int]$Reader.GetValue(1) } else { 0 }
                    $Build = if (-not $Reader.IsDBNull(2)) { [int]$Reader.GetValue(2) } else { 0 }
                    
                    $ResultVersion = [Version]"$Major.$Minor.0.$Build"
                    
                    if ($ResultVersion -eq [Version]"0.0.0.0") {
                        $ResultVersion = "AVISO: Versão do banco retornou 0.0.0.0"
                    }
                }
            } else {
                $ResultVersion = "ERRO: Tabela tabparam vazia"
            }
        } catch {
            $ResultVersion = "ERRO: Falha na leitura SQL ($_) "
        } finally {
            if ($Conn.State -eq "Open") { $Conn.Close() }
            $Conn.Dispose()
        }
        
        return $ResultVersion
        
    } catch {
        return "ERRO FATAL DB: $_"
    }
}

function Get-Remote-Version {
    $CacheFile = Join-Path $Global:BaseDir $Global:Config.CacheFileName
    
    if (Test-Path $CacheFile) {
        try {
            $Json = Get-Content $CacheFile -Raw | ConvertFrom-Json
            $LastCheck = [DateTime]$Json.last_check
            if ((Get-Date) -lt $LastCheck.AddHours($Global:Config.CacheTTLHours)) {
                Write-Log "Usando cache de atualização ($LastCheck)" "INFO" "DarkGray"
                return @{ Source="Cache"; Version=[Version]$Json.json_data.version }
            }
        } catch {}
    }
    
    try {
        $Url = "https://raw.githubusercontent.com/$($Global:Config.GitHubOwner)/$($Global:Config.GitHubRepo)/main/latest.json"
        Write-Log "Baixando info do GitHub: $Url" "INFO" "DarkGray"
        
        $Req = [System.Net.WebRequest]::Create($Url)
        $Req.Timeout = $Global:Config.HttpTimeoutSec * 1000
        $Resp = $Req.GetResponse()
        $Reader = New-Object System.IO.StreamReader($Resp.GetResponseStream())
        $Content = $Reader.ReadToEnd()
        $Reader.Close()
        
        try {
            $Data = $Content | ConvertFrom-Json
        } catch {
            $Preview = if ($Content.Length -gt 100) { $Content.Substring(0, 100) + "..." } else { $Content }
            Write-Log "FALHA: O conteúdo baixado não é um JSON válido." "ERROR" "Red"
            Write-Log "Conteúdo recebido: $Preview" "ERROR" "Gray"
            throw "JSON inválido na origem ($Url)"
        }

        $Ver = [Version]$Data.version
        
        @{ last_check=(Get-Date).ToString("o"); json_data=$Data } | ConvertTo-Json | Set-Content $CacheFile -Force
        
        return @{ Source="GitHub"; Version=$Ver }
        
    } catch {
        Write-Log "Erro ao processar versão remota: $_" "ERROR" "Red"
        return @{ Source="Erro"; Version="Falha: $_" }
    }
}

# ==============================================================================
# EXECUÇÃO DO DIAGNÓSTICO
# ==============================================================================

Clear-Host
Write-Log "==============================================" "INFO" "Cyan"
Write-Log "   DIAGNÓSTICO DE VERSÕES SHOPCASH (PORTABLE)" "INFO" "Cyan"
Write-Log "==============================================" "INFO" "Cyan"
Write-Log "" "INFO" "White"

# 1. LOCAL
Write-Log "Verificando Local..." "INFO" "White" -NoNewLine
$LocalVer = Get-Local-Version
Write-Log " OK" "INFO" "Green"
Write-Log "  - Executável: $LocalVer" "INFO" "Yellow"

# 2. BANCO DE DADOS
Write-Log "`nVerificando Banco de Dados..." "INFO" "White" -NoNewLine
$DBVer = Get-DB-Version
Write-Log " OK" "INFO" "Green"
Write-Log "  - DB (TabParam): $DBVer" "INFO" "Yellow"

# 3. REMOTO
Write-Log "`nVerificando Remoto..." "INFO" "White" -NoNewLine
$RemoteInfo = Get-Remote-Version
Write-Log " OK" "INFO" "Green"
Write-Log "  - Fonte: $($RemoteInfo.Source)" "INFO" "Gray"
Write-Log "  - Versão: $($RemoteInfo.Version)" "INFO" "Yellow"

# ANÁLISE
Write-Log "`n----------------------------------------------" "INFO" "Cyan"
Write-Log "ANÁLISE DE COMPATIBILIDADE" "INFO" "Cyan"
Write-Log "----------------------------------------------" "INFO" "Cyan"

if (($LocalVer -is [Version]) -and ($DBVer -is [Version]) -and ($RemoteInfo.Version -is [Version])) {
    
    # DB vs Local
    if ($DBVer -gt $LocalVer) {
        Write-Log "[CRÍTICO] O Banco de Dados ($DBVer) está à frente do Executável ($LocalVer)." "WARN" "Red"
        Write-Log "          Atualização OBRIGATÓRIA necessária." "WARN" "Red"
    } elseif ($LocalVer -gt $DBVer) {
        Write-Log "[INFO] Executável ($LocalVer) mais novo que o Banco ($DBVer)." "INFO" "Green"
        Write-Log "       Isso é normal se o DB ainda não foi migrado." "INFO" "Gray"
    } else {
        Write-Log "[OK] Local e Banco sincronizados." "INFO" "Green"
    }
    
    if ($RemoteInfo.Version -gt $LocalVer) {
        
        # Regra 4: Comparação Rígida de Banco
        if ($DBVer -is [Version]) {
            $DB_Major = $DBVer.Major
            $DB_Minor = $DBVer.Minor
            $DB_Build = $DBVer.Revision # Note: .Revision maps to 4th component, which is our Build
            
            $GH_Major = $RemoteInfo.Version.Major
            $GH_Minor = $RemoteInfo.Version.Minor
            $GH_Build = $RemoteInfo.Version.Revision

            if (($GH_Major -ne $DB_Major) -or ($GH_Minor -ne $DB_Minor) -or ($GH_Build -ne $DB_Build)) {
                Write-Log "[BLOQUEIO] Versão do Banco incompatível com a atualização." "WARN" "Red"
                Write-Log "           Banco: $DBVer  |  GitHub: $($RemoteInfo.Version)" "WARN" "Yellow"
                Write-Log "           Mantenha seu banco de dados atualizado." "WARN" "Red"
                Write-Log "           Entre em contato com a ConnectSoft para atualizar o banco." "WARN" "Red"
            } else {
                Write-Log "[UPDATE] Nova versão disponível no GitHub: $($RemoteInfo.Version)" "INFO" "Magenta"
                Write-Log "         Banco compatível. Atualização permitida." "INFO" "Green"
            }
        } else {
            Write-Log "[AVISO] Não foi possível validar o banco. Atualização arriscada." "WARN" "Yellow"
            Write-Log "[UPDATE] Nova versão disponível no GitHub: $($RemoteInfo.Version)" "INFO" "Magenta"
        }
        
    } else {
        Write-Log "[OK] Sistema atualizado." "INFO" "Green"
    }

} else {
    Write-Log "Não foi possível realizar análise completa:" "ERROR" "Red"
    if ($LocalVer -isnot [Version]) { Write-Log "  [!] Local: $LocalVer" "ERROR" "Red" }
    if ($DBVer -isnot [Version]) { Write-Log "  [!] DB: $DBVer" "ERROR" "Red" }
    if ($RemoteInfo.Version -isnot [Version]) { Write-Log "  [!] Remoto: $($RemoteInfo.Version)" "ERROR" "Red" }
}

Write-Log "`n==============================================" "INFO" "Cyan"
Pause-Exit 0
