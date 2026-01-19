# ==============================================================================
# MONITOR DE ATUALIZAÇÕES SHOPCASH
# ==============================================================================
# Versão: 2.0 (Refatorado para EXE-Safe / Portable)
# ==============================================================================

Add-Type -AssemblyName PresentationFramework, System.Windows.Forms, System.Drawing, System.IO.Compression.FileSystem, System.Management
Add-Type @" 
using System; 
using System.Runtime.InteropServices; 
public static class Win32 { 
  [DllImport("user32.dll")] 
  public static extern bool SetForegroundWindow(IntPtr hWnd); 
}
"@

# Garante que erro no script pare a execução se não tratado (exceto onde controlado)
$ErrorActionPreference = "Stop"

# ==============================================================================
# SINGLE INSTANCE CHECK (Evita duplicidade)
# ==============================================================================
$MutexName = "Global\ShopCashMonitorMutex"
$Global:AppMutex = $null

function Release-Mutex {
    if ($Global:AppMutex) {
        try { $Global:AppMutex.ReleaseMutex() } catch {}
        try { $Global:AppMutex.Dispose() } catch {}
    }
}

try {
    $Global:AppMutex = New-Object System.Threading.Mutex($false, $MutexName)
    try {
        if (-not $Global:AppMutex.WaitOne(0, $false)) {
            exit # Mutex em uso
        }
    } catch [System.Threading.AbandonedMutexException] {
        # Mutex abandonado, assumindo controle
    }
} catch {
    exit
}

Register-EngineEvent -SourceIdentifier PowerShell.Exiting -Action { Release-Mutex }

# ==============================================================================
# 1. CONFIGURAÇÃO E AMBIENTE (EXE-SAFE)
# ==============================================================================

$Global:StartupTime = Get-Date

function Get-Base-Directory {
    # 1. Modo Script (.ps1): PSScriptRoot é mandatório para não cair no System32
    if ($PSScriptRoot) { return $PSScriptRoot }

    # 2. Modo Compilado (.exe): BaseDirectory é a pasta do executável
    return [System.AppDomain]::CurrentDomain.BaseDirectory.TrimEnd('\')
}

try {
    $Global:BaseDir = Get-Base-Directory
    
    # Validação de Segurança
    if ($Global:BaseDir -like "*\System32*") {
        throw "Execução insegura detectada em System32."
    }

    # Portable: Tudo na mesma pasta
    $Global:UpdaterDir = $Global:BaseDir
    $Global:TargetDir  = $Global:BaseDir
} catch {
    exit 1
}

$Global:Config = @{
    AppName           = "ShopCash"
    ProcessList       = @("shopcash", "pedidos", "service", "faturamento", "caixa_nfce", "caixa_nfe", "mdfe")
    GitHubOwner       = "connectsoft-apps"
    GitHubRepo        = "shopcash-updates"
    CacheTTLHours     = 2
    CacheFileName     = "update.cache.json"
    HttpTimeoutSec    = 5
    NotificationDelaySec = 30   # Atraso inicial (definir o tempo em segundos)
    NotificationIntervalMin = 180 # Recorrência (definir o tempo em minutos)
}

$Global:CacheFile  = Join-Path $Global:BaseDir $Global:Config.CacheFileName
$Global:SafePids = New-Object System.Collections.Generic.HashSet[int]
$Global:SeenPids = New-Object System.Collections.Generic.HashSet[int]

# ==============================================================================
# 2. LOGGING
# ==============================================================================

function Log-To-File {
    param($Message, $Type="INFO")
    try {
        $LogPath = Join-Path $Global:BaseDir "monitor.log"
        $Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $Line = "[$Timestamp] [$Type] $Message"
        Add-Content -Path $LogPath -Value $Line -Force
    } catch {}
}

Log-To-File "Monitor iniciado. BaseDir: $Global:BaseDir"

# ==============================================================================
# 3. NOTIFICAÇÃO NATIVA (TRAY)
# ==============================================================================

# Configuração Inicial do Tray Icon
$NotifyIcon = New-Object System.Windows.Forms.NotifyIcon
try {
    $TargetExe = Join-Path $Global:BaseDir "shopcash.exe"
    if (Test-Path $TargetExe) {
        $NotifyIcon.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon($TargetExe)
    } else {
        $NotifyIcon.Icon = [System.Drawing.SystemIcons]::Application
    }
} catch {
    $NotifyIcon.Icon = [System.Drawing.SystemIcons]::Application
}
$NotifyIcon.Text = "Monitor ShopCash"
$NotifyIcon.Visible = $true

# Evento de clique no balão de notificação
$NotifyIcon.Add_BalloonTipClicked({
    Log-To-File "Usuário clicou na notificação. Iniciando atualizador..."
    $LauncherExe = Join-Path $Global:BaseDir "launcher.exe"
    $LauncherPs1 = Join-Path $Global:BaseDir "launcher.ps1"
    
    if (Test-Path $LauncherExe) {
        Start-Process -FilePath $LauncherExe -WorkingDirectory $Global:BaseDir
    }
    elseif (Test-Path $LauncherPs1) {
        Start-Process -FilePath "powershell" -ArgumentList "-ExecutionPolicy Bypass -File `".\launcher.ps1`"" -WorkingDirectory $Global:BaseDir
    }
})

function Show-Notification {
    param(
        [string]$Title,
        [string]$Message,
        [int]$Timeout=10000,
        [System.Windows.Forms.ToolTipIcon]$Icon="Info"
    )
    if ($NotifyIcon) {
        $NotifyIcon.BalloonTipTitle = $Title
        $NotifyIcon.BalloonTipText  = $Message
        $NotifyIcon.BalloonTipIcon  = $Icon
        $NotifyIcon.ShowBalloonTip($Timeout)
    }
}

# ==============================================================================
# 4. VERIFICAÇÃO DE VERSÃO E UPDATE
# ==============================================================================

function Get-Local-Version {
    param($FilePath)
    if (-not $FilePath) { $FilePath = Join-Path $Global:BaseDir "shopcash.exe" }
    
    if (-not (Test-Path $FilePath)) { return [Version]"0.0.0.0" }
    try {
        $Info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($FilePath)
        if ($Info.FileVersion) { return [Version]$Info.FileVersion }
        return [Version]$Info.ProductVersion
    } catch { return [Version]"0.0.0.0" }
}

function Get-Remote-Version {
    param($CacheFile)
    
    # 1. Tenta Cache
    if (Test-Path $CacheFile) {
        try {
            $Json = Get-Content $CacheFile -Raw | ConvertFrom-Json
            $LastCheck = [DateTime]$Json.last_check
            if ((Get-Date) -lt $LastCheck.AddHours($Global:Config.CacheTTLHours)) {
                Log-To-File "Cache válido encontrado." "DEBUG"
                return @{ 
                    Version = [Version]$Json.json_data.version
                    Data = $Json.json_data 
                }
            }
        } catch {}
    }
    
    # 2. Tenta Remoto (Síncrono)
    try {
        Log-To-File "Buscando versão remota..."
        $Url = "https://raw.githubusercontent.com/$($Global:Config.GitHubOwner)/$($Global:Config.GitHubRepo)/main/latest.json"
        
        $WebClient = New-Object System.Net.WebClient
        $WebClient.Encoding = [System.Text.Encoding]::UTF8
        $JsonRaw = $WebClient.DownloadString($Url)
        $WebClient.Dispose()
        
        $Data = $JsonRaw | ConvertFrom-Json
        $Ver = [Version]$Data.version
        
        # Atualiza Cache
        @{ last_check=(Get-Date).ToString("o"); json_data=$Data } | ConvertTo-Json -Depth 10 | Set-Content $CacheFile -Force
        
        return @{ Version=$Ver; Data=$Data }
        
    } catch {
        Log-To-File "Erro ao buscar versão remota: $_" "ERROR"
        return $null
    }
}

function Ensure-Update-Check {
    try {
        Log-To-File "Validando cache de atualizações..."
        # Apenas chama Get-Remote-Version para garantir que o cache existe e está atualizado
        # A notificação será tratada pelo Loop de Notificação
        $null = Get-Remote-Version -CacheFile $Global:CacheFile
    } catch {
        Log-To-File "Erro na validação inicial: $_" "ERROR"
    }
}

function Update-Cache-Notification {
    param($CacheFile)
    try {
        if (Test-Path $CacheFile) {
            $Json = Get-Content $CacheFile -Raw | ConvertFrom-Json
            # Adiciona/Atualiza last_notification
            $Json | Add-Member -MemberType NoteProperty -Name "last_notification" -Value (Get-Date).ToString("o") -Force
            $Json | ConvertTo-Json -Depth 10 | Set-Content $CacheFile -Force
        }
    } catch {
        Log-To-File "Erro ao atualizar timestamp de notificação: $_" "ERROR"
    }
}

function Check-Notification-Rules {
    param(
        [switch]$Initial
    )
    try {
        # 1. Lê Cache
        if (-not (Test-Path $Global:CacheFile)) { return }
        $Json = Get-Content $Global:CacheFile -Raw | ConvertFrom-Json

        # 2. Verifica se há update (Lógica duplicada mas necessária para decisão)
        $LocalVer = Get-Local-Version
        $RemoteVer = [Version]$Json.json_data.version
        
        if ($RemoteVer -gt $LocalVer) {
             # Identificação do Tipo
            $IsCritical = ($RemoteVer.Major -gt $LocalVer.Major) -or 
                          ($RemoteVer.Major -eq $LocalVer.Major -and $RemoteVer.Minor -gt $LocalVer.Minor) -or
                          ($RemoteVer.Major -eq $LocalVer.Major -and $RemoteVer.Minor -eq $LocalVer.Minor -and $RemoteVer.Revision -gt $LocalVer.Revision)
            
            $TypeStr = if ($IsCritical) { "Obrigatória" } else { "Patch" }
            
            Log-To-File "Exibindo notificação recorrente. Versão: $RemoteVer ($TypeStr)"
            
            Show-Notification -Title "Nova Versão do Shopcash Disponível" `
                              -Message "Tipo: $TypeStr`nVersão $RemoteVer está disponível.`nSua versão: $LocalVer" `
                              -Icon "Info"
            
            # Atualiza Timestamp (mantido para compatibilidade de diagnóstico)
            Update-Cache-Notification -CacheFile $Global:CacheFile
        }

    } catch {
        Log-To-File "Erro no loop de notificação: $_" "ERROR"
    }
}

# ==============================================================================
# 5. MENUS DE CONTEXTO
# ==============================================================================

$ContextMenu = New-Object System.Windows.Forms.ContextMenu

# Item: Verificar Agora
$MenuItemCheck = New-Object System.Windows.Forms.MenuItem
$MenuItemCheck.Text = "Verificar Atualizações Agora"
$MenuItemCheck.Add_Click({
    Log-To-File "Verificação manual solicitada (Forçando verificação online)."
    
    # 1. Apaga cache para forçar consulta online
    if (Test-Path $Global:CacheFile) {
        Remove-Item $Global:CacheFile -Force -ErrorAction SilentlyContinue
    }

    # 2. Verifica versão imediatamente
    try {
        $LocalVer = Get-Local-Version
        $RemoteInfo = Get-Remote-Version -CacheFile $Global:CacheFile # Isso vai recriar o cache com dados frescos
        
        if ($RemoteInfo -and $RemoteInfo.Version -le $LocalVer) {
            [System.Windows.Forms.MessageBox]::Show("O sistema já está na última versão ($LocalVer).", "ShopCash", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
            return
        }
    } catch {
        # Se der erro (ex: sem internet), prossegue para o Launcher tentar ou exibir erro
    }

    $LauncherExe = Join-Path $Global:BaseDir "launcher.exe"
    $LauncherPs1 = Join-Path $Global:BaseDir "launcher.ps1"
    
    if (Test-Path $LauncherExe) {
        Start-Process -FilePath $LauncherExe -WorkingDirectory $Global:BaseDir
    }
    elseif (Test-Path $LauncherPs1) {
        Start-Process -FilePath "powershell" -ArgumentList "-ExecutionPolicy Bypass -File `".\launcher.ps1`"" -WorkingDirectory $Global:BaseDir
    }
})
$ContextMenu.MenuItems.Add($MenuItemCheck) | Out-Null

# Item: Criar Atalhos
$MenuItemShortcuts = New-Object System.Windows.Forms.MenuItem
$MenuItemShortcuts.Text = "Criar Atalhos"
$MenuItemShortcuts.Add_Click({
    $ShortcutExe = Join-Path $Global:BaseDir "Criar atalhos.exe"
    if (Test-Path $ShortcutExe) {
        Log-To-File "Executando Criar atalhos.exe..."
        Start-Process -FilePath $ShortcutExe -WorkingDirectory $Global:BaseDir
    } else {
        Log-To-File "Criar atalhos.exe não encontrado." "WARN"
        [System.Windows.Forms.MessageBox]::Show("Executável 'Criar atalhos.exe' não encontrado.", "Aviso", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
    }
})
$ContextMenu.MenuItems.Add($MenuItemShortcuts) | Out-Null



# Separator
$ContextMenu.MenuItems.Add("-") | Out-Null

# Item: Reiniciar Monitor
$MenuItemRestart = New-Object System.Windows.Forms.MenuItem
$MenuItemRestart.Text = "Reiniciar Monitor"
$MenuItemRestart.Add_Click({
    Log-To-File "Reiniciando monitor..."
    $NotifyIcon.Visible = $false
    $NotifyIcon.Dispose()
    Release-Mutex
    
    # Inicia nova instância
    $MonitorExe = Join-Path $Global:BaseDir "monitor.exe"
    $MonitorPs1 = Join-Path $Global:BaseDir "monitor.ps1"
    
    if (Test-Path $MonitorExe) {
        Start-Process -FilePath $MonitorExe -WorkingDirectory $Global:BaseDir
    }
    elseif (Test-Path $MonitorPs1) {
        # Usa -WindowStyle Hidden para manter o comportamento discreto se for ps1
        Start-Process -FilePath "powershell" -ArgumentList "-ExecutionPolicy Bypass -WindowStyle Hidden -File `".\monitor.ps1`"" -WorkingDirectory $Global:BaseDir
    }
    
    [System.Windows.Forms.Application]::Exit()
})
$ContextMenu.MenuItems.Add($MenuItemRestart) | Out-Null

$NotifyIcon.ContextMenu = $ContextMenu

# ==============================================================================
# 6. FUNÇÕES DE MONITORAMENTO
# ==============================================================================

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

function Check-Processes {
    try {
        $Pattern = "^(" + ($Global:Config.ProcessList -join "|") + ")\d*$"
        $RunningProcesses = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match $Pattern }

        foreach ($Proc in $RunningProcesses) {
            $PID_Val = $Proc.Id
            $ProcName = $Proc.ProcessName
            
            try {
                $ProcPath = $Proc.MainModule.FileName
                if (-not $ProcPath -or -not $ProcPath.StartsWith($Global:BaseDir, [StringComparison]::OrdinalIgnoreCase)) {
                     continue
                }
            } catch { continue }

            if ($Global:SeenPids.Contains($PID_Val)) { continue }
            if ($Global:SafePids.Contains($PID_Val)) {
                $Global:SeenPids.Add($PID_Val) | Out-Null
                continue
            }

            # Identifica BaseName (shopcash120 -> shopcash)
            $BaseName = $null
            foreach ($Item in $Global:Config.ProcessList) {
                if ($ProcName.ToLower().StartsWith($Item)) { $BaseName = $Item; break }
            }
            if (-not $BaseName) { continue }

            Log-To-File "Interceptado: $ProcName ($PID_Val)"
            
            # Fecha Processo
            try { Stop-Process -Id $PID_Val -Force -ErrorAction Stop; Start-Sleep -Milliseconds 200 } catch {}

            # Verifica Versão
            $TargetApp = [System.IO.Path]::GetFileNameWithoutExtension($ProcName).ToLower()
            $ExePath = Join-Path $Global:BaseDir "$TargetApp.exe"
            $LocalVer = Get-Local-Version $ExePath
            
            # Usa Cache Existente (Não força update aqui, usa o que já temos ou busca se vencido)
            $RemoteInfo = Get-Remote-Version -CacheFile $Global:CacheFile
            
            $NeedsUpdate = $false
            if ($RemoteInfo -and $RemoteInfo.Version -gt $LocalVer) {
                $NeedsUpdate = $true
                Log-To-File "Update detectado para $TargetApp ($LocalVer -> $($RemoteInfo.Version))"
            }
            
            if ($NeedsUpdate) {
                $LauncherExe = Join-Path $Global:BaseDir "launcher.exe"
                $LauncherPs1 = Join-Path $Global:BaseDir "launcher.ps1"

                if (Test-Path $LauncherExe) {
                    $ArgsExe = "-TargetApp `"$BaseName`" -TargetDir `"$($Global:BaseDir)`" -NoLaunch"
                    Start-Process -FilePath $LauncherExe -ArgumentList $ArgsExe -WorkingDirectory $Global:BaseDir -Wait
                }
                elseif (Test-Path $LauncherPs1) {
                    $LauncherArgs = "-ExecutionPolicy Bypass -File `".\launcher.ps1`" -TargetApp `"$BaseName`" -TargetDir `"$($Global:BaseDir)`" -NoLaunch"
                    Start-Process -FilePath "powershell" -ArgumentList $LauncherArgs -WorkingDirectory $Global:BaseDir -Wait
                }
            }
            
            # Reabre
            Log-To-File "Reabrindo $ProcName..."
            if (Test-Path $ExePath) {
                $NewProc = Start-Process -FilePath $ExePath -WorkingDirectory $Global:BaseDir -PassThru
                if ($NewProc) {
                    Focus-WindowByProcId $NewProc.Id
                    $Global:SafePids.Add($NewProc.Id) | Out-Null
                    $Global:SeenPids.Add($NewProc.Id) | Out-Null
                }
            } else {
                # Fallback para padrão
                $StandardExe = Join-Path $Global:BaseDir "$BaseName.exe"
                if (Test-Path $StandardExe) {
                     $NewProc = Start-Process -FilePath $StandardExe -WorkingDirectory $Global:BaseDir -PassThru
                     if ($NewProc) {
                        Focus-WindowByProcId $NewProc.Id
                        $Global:SafePids.Add($NewProc.Id) | Out-Null
                        $Global:SeenPids.Add($NewProc.Id) | Out-Null
                     }
                }
            }
        }
    } catch {
        Log-To-File "Erro loop monitor: $_" "ERROR"
    }
}

# ==============================================================================
# 7. EXECUÇÃO
# ==============================================================================

# Executa Verificação Inicial (Sem notificação, apenas valida Cache)
Ensure-Update-Check

# Timer 1: Monitoramento de Processos (1s)
$ProcessTimer = New-Object System.Windows.Forms.Timer
$ProcessTimer.Interval = 1000
$ProcessTimer.Add_Tick({ Check-Processes })
$ProcessTimer.Start()

# Timer 2b: Notificação de Update Recorrente
$Global:RecurringNotifyTimer = New-Object System.Windows.Forms.Timer
$Global:RecurringNotifyTimer.Interval = $Global:Config.NotificationIntervalMin * 60 * 1000
$Global:RecurringNotifyTimer.Add_Tick({ Check-Notification-Rules })

# Timer 2a: Primeira Notificação (disparo único após NotificationDelaySec)
$script:FirstNotifyTimer = New-Object System.Windows.Forms.Timer
$script:FirstNotifyTimer.Interval = $Global:Config.NotificationDelaySec * 1000
$script:FirstNotifyTimer.Add_Tick({
    $script:FirstNotifyTimer.Stop()
    $script:FirstNotifyTimer.Dispose()

    Check-Notification-Rules -Initial

    if ($Global:RecurringNotifyTimer) {
        $Global:RecurringNotifyTimer.Start()
    }
})
$script:FirstNotifyTimer.Start()

# Loop Principal (ApplicationContext)
$Context = New-Object System.Windows.Forms.ApplicationContext
if (-not [System.Windows.Forms.Application]::MessageLoop) {
    [System.Windows.Forms.Application]::Run($Context)
}
