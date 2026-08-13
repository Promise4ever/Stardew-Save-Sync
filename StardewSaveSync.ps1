#requires -Version 5.1
<#
.SYNOPSIS
星露谷物语 存档双向同步工具 (Windows ⇄ Android)

.DESCRIPTION
依据中文星露谷 Wiki《存档》页面制作:
  - Windows 存档目录: %appdata%\StardewValley\Saves
  - Android 存档目录: /storage/emulated/0/Android/data/com.chucklefish.stardewvalley/files/Saves
    (ADB 模式会自动尝试 /sdcard、/storage/emulated/0、/data/media/0 等常见路径)

支持两种安卓接入方式:
  adb    : USB 调试 / 无线调试直连手机(需要 adb 或 platform-tools)
  folder : 把手机存档放到电脑上的某个文件夹(例如网盘同步目录、U盘)后,
           与 Windows 本机存档做双向同步

安全特性:
  - 每次覆盖/删除前自动备份到 backups 目录
  - 依据上次同步记录 + 文件哈希 + 修改时间判断"哪边改过", 避免误覆盖
  - 两端都改过的文件进入冲突处理(默认保留较新的一方)
  - 默认不传播删除操作(可改为镜像删除)
  - 忽略异常文件 *_STARDEWVALLEYSAVETMP* 和 SMAPI 备份 *.back.*
  - 推送至安卓前提示 mod 风险

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\StardewSaveSync.ps1
  powershell -ExecutionPolicy Bypass -File .\StardewSaveSync.ps1 -Scan
  powershell -ExecutionPolicy Bypass -File .\StardewSaveSync.ps1 -Sync
  powershell -ExecutionPolicy Bypass -File .\StardewSaveSync.ps1 -Pull
  powershell -ExecutionPolicy Bypass -File .\StardewSaveSync.ps1 -Push
#>
[CmdletBinding()]
param(
    [switch]$Menu,
    [switch]$Status,
    [switch]$Scan,
    [switch]$Sync,
    [switch]$Pull,
    [switch]$Push,
    [switch]$Backups,
    [string]$ConfigPath,
    [string]$BackupDir,
    [string]$WindowsPath,
    [string]$AndroidPath,
    [ValidateSet('adb','folder')][string]$Mode,
    [ValidateSet('ask','newest','skip')][string]$ConflictPolicy,
    [ValidateSet('none','mirror')][string]$DeletePolicy,
    [switch]$Force,
    [switch]$NoBackup,
    [switch]$ResetState
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$script:ScriptDir = $PSScriptRoot
if (-not $script:ScriptDir) {
    $script:ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}
$script:ConfigPath = if ($ConfigPath) { $ConfigPath } else { Join-Path $script:ScriptDir 'StardewSaveSync-config.json' }
$script:StatePath  = Join-Path (Split-Path -Parent $script:ConfigPath) 'StardewSaveSync-state.json'
$script:Config = $null
$script:GuiMode = $false          # GUI 模式: 禁止一切 Read-Host
$script:GuiLog = $null            # GUI 日志回调: scriptblock(level, msg)
$script:Interactive = $true       # 是否允许交互式提问
$script:ResolvedRemoteSavesDir = $null

# ---------------------------------------------------------------
# 输出辅助
# ---------------------------------------------------------------
function Write-SyncMsg([string]$level, [string]$msg) {
    if ($script:GuiLog) {
        try { & $script:GuiLog $level $msg } catch { }
    }
    $color = switch ($level) {
        'info' { 'Cyan' }
        'ok'   { 'Green' }
        'warn' { 'Yellow' }
        'err'  { 'Red' }
        default { $null }
    }
    if ($color) { Write-Host $msg -ForegroundColor $color } else { Write-Host $msg }
}
function Write-Info([string]$m) { Write-SyncMsg 'info' $m }
function Write-Ok([string]$m)   { Write-SyncMsg 'ok' $m }
function Write-Warn([string]$m) { Write-SyncMsg 'warn' $m }
function Write-Err([string]$m)  { Write-SyncMsg 'err' $m }

function Confirm-Yes([string]$prompt, [bool]$defaultYes = $false) {
    if ($script:GuiMode -or $Force) { return $true }
    if (-not $script:Interactive) { return $defaultYes }
    $suffix = if ($defaultYes) { '[Y/n]' } else { '[y/N]' }
    $ans = Read-Host "$prompt $suffix"
    if ($defaultYes) { return ($ans.Trim().ToLowerInvariant() -ne 'n') }
    return ($ans.Trim().ToLowerInvariant() -in @('y','yes'))
}

# ---------------------------------------------------------------
# 配置
# ---------------------------------------------------------------
function New-DefaultConfig {
    $appdata = if ($env:APPDATA) { $env:APPDATA } else { Join-Path $env:USERPROFILE 'AppData\Roaming' }
    [pscustomobject]@{
        windowsSavesPath = (Find-WindowsSavesPath)
        androidMode      = 'folder'
        androidFolderPath = (Join-Path $script:ScriptDir 'AndroidSaves')
        androidDevicePath = '/storage/emulated/0/Android/data/com.chucklefish.stardewvalley/files/Saves'
        adbPath          = ''
        backupDir        = (Join-Path $script:ScriptDir 'backups')
        conflictPolicy   = 'newest'
        deletePolicy     = 'none'
        preserveZoom     = 'both'
    }
}

function Find-WindowsSavesPath {
    # 主路径: %appdata%\StardewValley\Saves (wiki 标准位置, Steam/GOG 通用)
    $appdata = if ($env:APPDATA) { $env:APPDATA } else { Join-Path $env:USERPROFILE 'AppData\Roaming' }
    $primary = Join-Path $appdata 'StardewValley\Saves'
    if (Test-Path -LiteralPath $primary -PathType Container) { return $primary }
    # 主路径不存在时, 在常见位置浅层查找 StardewValley\Saves
    $roots = @()
    if ($env:APPDATA) { $roots += $env:APPDATA }
    if ($env:LOCALAPPDATA) { $roots += $env:LOCALAPPDATA }
    if ($env:USERPROFILE) { $roots += $env:USERPROFILE }
    foreach ($root in $roots) {
        if (-not $root -or -not (Test-Path -LiteralPath $root)) { continue }
        try {
            $found = Get-ChildItem -LiteralPath $root -Directory -Recurse -Depth 3 -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -eq 'StardewValley' } |
                ForEach-Object { Join-Path $_.FullName 'Saves' } |
                Where-Object { Test-Path -LiteralPath $_ -PathType Container } |
                Select-Object -First 1
            if ($found) { return $found }
        } catch { }
    }
    return $primary
}

function Find-AdbExe {
    $candidates = New-Object System.Collections.ArrayList
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd) { [void]$candidates.Add($cmd.Source) }
    if ($env:LOCALAPPDATA) {
        [void]$candidates.Add((Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'))
        [void]$candidates.Add((Join-Path $env:LOCALAPPDATA 'Android\platform-tools\adb.exe'))
        [void]$candidates.Add((Join-Path $env:LOCALAPPDATA 'platform-tools\adb.exe'))
    }
    if ($env:USERPROFILE) {
        [void]$candidates.Add((Join-Path $env:USERPROFILE 'platform-tools\adb.exe'))
        [void]$candidates.Add((Join-Path $env:USERPROFILE 'AppData\Local\Android\Sdk\platform-tools\adb.exe'))
    }
    [void]$candidates.Add('C:\platform-tools\adb.exe')
    [void]$candidates.Add('C:\adb\adb.exe')
    [void]$candidates.Add('C:\Program Files\platform-tools\adb.exe')
    [void]$candidates.Add('C:\Program Files (x86)\platform-tools\adb.exe')
    [void]$candidates.Add('C:\Program Files\Android\platform-tools\adb.exe')
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) { return $c }
    }
    # 浅层搜索覆盖 winget 等带版本号的安装目录
    if ($env:LOCALAPPDATA) {
        foreach ($sub in @('Microsoft\WinGet\Packages', 'Android')) {
            $base = Join-Path $env:LOCALAPPDATA $sub
            if (-not (Test-Path -LiteralPath $base)) { continue }
            try {
                $found = Get-ChildItem -LiteralPath $base -Directory -Recurse -Depth 4 -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -eq 'platform-tools' } |
                    ForEach-Object { Join-Path $_.FullName 'adb.exe' } |
                    Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
                    Select-Object -First 1
                if ($found) { return $found }
            } catch { }
        }
    }
    return $null
}

function Get-StdConfig {
    if ($null -eq $script:Config) {
        if (Test-Path -LiteralPath $script:ConfigPath) {
            try {
                $script:Config = Get-Content -Raw -LiteralPath $script:ConfigPath | ConvertFrom-Json
            } catch {
                Write-Warn "配置文件解析失败, 将使用默认配置: $($_.Exception.Message)"
                $script:Config = New-DefaultConfig
            }
        } else {
            $script:Config = New-DefaultConfig
        }
        # 配置补全: 任何路径为空时自动填入检测值
        if (-not $script:Config.windowsSavesPath) { $script:Config.windowsSavesPath = Find-WindowsSavesPath }
        if (-not $script:Config.androidFolderPath) { $script:Config.androidFolderPath = (Join-Path $script:ScriptDir 'AndroidSaves') }
        if (-not $script:Config.androidDevicePath) { $script:Config.androidDevicePath = '/storage/emulated/0/Android/data/com.chucklefish.stardewvalley/files/Saves' }
        if (-not $script:Config.backupDir) { $script:Config.backupDir = (Join-Path $script:ScriptDir 'backups') }
        if (-not $script:Config.adbPath) { $script:Config.adbPath = Find-AdbExe }
        if (-not $script:Config.PSObject.Properties['preserveZoom']) {
            $script:Config | Add-Member -NotePropertyName preserveZoom -NotePropertyValue 'both' -Force
        } elseif ($script:Config.preserveZoom -notin @('none','pc','android','both')) {
            $script:Config.preserveZoom = 'both'
        }
    }
    # 命令行参数覆盖
    if ($BackupDir) { $script:Config.backupDir = $BackupDir }
    if ($WindowsPath) { $script:Config.windowsSavesPath = $WindowsPath }
    if ($Mode) { $script:Config.androidMode = $Mode }
    if ($AndroidPath) {
        if ($script:Config.androidMode -eq 'adb') { $script:Config.androidDevicePath = $AndroidPath }
        else { $script:Config.androidFolderPath = $AndroidPath }
    }
    if ($ConflictPolicy) { $script:Config.conflictPolicy = $ConflictPolicy }
    if ($DeletePolicy) { $script:Config.deletePolicy = $DeletePolicy }
    return $script:Config
}

function Save-StdConfig {
    $cfg = Get-StdConfig
    $cfg | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $script:ConfigPath -Encoding UTF8
    Write-Ok "配置已保存: $script:ConfigPath"
}

function Get-Baseline {
    if (Test-Path -LiteralPath $script:StatePath) {
        try {
            $raw = Get-Content -Raw -LiteralPath $script:StatePath | ConvertFrom-Json
            return ConvertFrom-JsonDeep $raw
        } catch {
            Write-Warn "同步记录解析失败, 本次将按修改时间比较: $($_.Exception.Message)"
            return @{}
        }
    }
    return @{}
}

function Save-Baseline($baseline) {
    $baseline | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $script:StatePath -Encoding UTF8
}

function ConvertFrom-JsonDeep($obj) {
    if ($obj -is [System.Management.Automation.PSCustomObject]) {
        $h = @{}
        foreach ($p in $obj.PSObject.Properties) { $h[$p.Name] = ConvertFrom-JsonDeep $p.Value }
        return $h
    }
    if ($obj -is [System.Collections.IList]) {
        $arr = @()
        foreach ($e in $obj) { $arr += ConvertFrom-JsonDeep $e }
        return $arr
    }
    return $obj
}

# ---------------------------------------------------------------
# ADB 辅助
# ---------------------------------------------------------------
function Get-AdbExe {
    $cfg = Get-StdConfig
    if (-not $cfg.adbPath -or -not (Test-Path -LiteralPath $cfg.adbPath)) {
        throw '未找到 adb。请安装 platform-tools 并在配置中指定 adb 路径, 或改用 folder 模式。'
    }
    return $cfg.adbPath
}

function Invoke-AdbArgs([string[]]$adbArgs) {
    $adb = Get-AdbExe
    # adb 会把 "daemon not running; starting now..." 等正常提示写到错误流,
    # 在 $ErrorActionPreference='Stop' 下会被误判为致命错误, 因此这里临时改为 Continue。
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $adb @adbArgs 2>&1
    } finally {
        $ErrorActionPreference = $prevEap
    }
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        throw "adb 命令失败(代码 $code): adb $($adbArgs -join ' ')`n$($out | Out-String)"
    }
    return $out
}

function Get-AdbDevices {
    $out = @(Invoke-AdbArgs @('devices'))
    $devices = @()
    foreach ($line in $out) {
        $s = ([string]$line).Trim()
        # 忽略表头以及 adb 首次启动服务时打印的提示行(可能带 * 前缀, 也可能不带)
        if (-not $s -or $s -match '^List of devices' -or $s -match '^\*?\s*daemon') { continue }
        $parts = $s -split '\s+'
        # 只接受"序列号 + 已知状态"的格式, 避免把提示文本误认为设备
        if ($parts.Count -ge 2 -and $parts[1] -match '^(device|offline|unauthorized|recovery|sideload|bootloader)$') {
            $devices += [pscustomobject]@{ Serial = $parts[0]; Status = $parts[1] }
        }
    }
    return $devices
}

function Get-ReadyAdbDevice {
    $devs = @(Get-AdbDevices)
    $ready = @($devs | Where-Object { $_.Status -eq 'device' })
    if ($ready.Count -eq 0) {
        $statusText = if ($devs.Count -gt 0) {
            ($devs | ForEach-Object { "$($_.Serial)($($_.Status))" }) -join ', '
        } else { '无设备' }
        throw "没有可用的安卓设备 (状态: $statusText)。请检查:`r`n  1) 手机已开启「开发者选项 → USB 调试」并用数据线连接;`r`n  2) 手机屏幕上弹窗选择了「允许 USB 调试」;`r`n  3) 数据线支持数据传输(不是纯充电线);`r`n  4) 或改用无线调试后重新连接。`r`n(首次运行 adb 时出现的 「daemon not running; starting now…」 是正常启动提示, 可忽略。)"
    }
    if ($ready.Count -gt 1) {
        throw "检测到多台设备: $(($ready | ForEach-Object { $_.Serial }) -join ', ')。请只保留一台, 或手动指定。"
    }
    return $ready[0].Serial
}

function Show-AdbDiagnostics {
    $cfg = Get-StdConfig
    Write-Info "adb 路径: $($cfg.adbPath)"
    $devs = @()
    try {
        $devs = @(Get-AdbDevices)
    } catch {
        Write-Err "无法运行 adb: $($_.Exception.Message)"
        Write-Info '请安装 platform-tools 后在设置中指定 adb.exe 路径, 或改用 folder 模式。'
        return
    }
    if ($devs.Count -eq 0) {
        Write-Warn '未检测到任何 adb 设备。'
        Write-Info '排查步骤:'
        Write-Info '  1) 手机「设置 → 关于手机」, 连续点击「版本号」7 次解锁开发者选项;'
        Write-Info '  2) 打开「开发者选项 → USB 调试」开关;'
        Write-Info '  3) 手机下拉通知栏, 把 USB 用途改为「传输文件/MTP」(不能是仅充电);'
        Write-Info '  4) 换一根支持数据传输的数据线或换一个 USB 口;'
        Write-Info '  5) 重新插拔后, 手机解锁屏幕并留意「允许 USB 调试」弹窗, 选择允许;'
        Write-Info '  6) 小米 MIUI: 还需开启「USB 调试(安全设置)」并登录小米账号;'
        Write-Info '     华为/荣耀: 还需开启「仅充电模式下允许 ADB 调试」。'
        Write-Info '也可以改用「无线调试」(Android 11+, 开发者选项 → 无线调试 → 使用配对码配对)。'
        return
    }
    foreach ($d in $devs) {
        switch ($d.Status) {
            'device' {
                Write-Ok "设备 $($d.Serial): 已连接并可调试, 可以继续。"
            }
            'unauthorized' {
                Write-Warn "设备 $($d.Serial): 未授权 (unauthorized)"
                Write-Info '  请在手机弹出的「允许 USB 调试」对话框中选择允许; 若没有弹窗,'
                Write-Info '  拔插数据线重试, 或在开发者选项里「撤销 USB 调试授权」后再试。'
            }
            'offline' {
                Write-Warn "设备 $($d.Serial): 离线 (offline)"
                Write-Info '  请重新插拔数据线, 或更换 USB 口/数据线。'
            }
            default {
                Write-Warn "设备 $($d.Serial): 状态 $($d.Status)"
            }
        }
    }
}

function ConvertTo-AdbQuoted([string]$path) {
    return "'" + ($path -replace "'", "'\''") + "'"
}

function Get-AdbLsItems([string]$remoteDir) {
    $q = ConvertTo-AdbQuoted $remoteDir
    $out = @(Invoke-AdbArgs @('shell', 'ls -la ' + $q))
    $result = @()
    foreach ($raw in $out) {
        $line = ([string]$raw).TrimEnd("`r", "`n")
        $m = [regex]::Match($line, '^([d-])([rwxsStT-]{9})\s+\d+\s+\S+\s+\S+\s+(?<size>\d+)\s+(?<date>\d{4}-\d{2}-\d{2})\s+(?<time>\d{2}:\d{2}|\d{4})\s+(?<name>.+)$')
        if (-not $m.Success) { continue }
        $name = $m.Groups['name'].Value
        if ($name -in @('.','..')) { continue }
        $dt = $null
        try {
            $timeField = $m.Groups['time'].Value
            if ($timeField -match '^\d{4}$') {
                $dt = [datetime]::ParseExact(
                    "$($m.Groups['date'].Value) 00:00",
                    'yyyy-MM-dd HH:mm',
                    [Globalization.CultureInfo]::InvariantCulture)
            } else {
                $dt = [datetime]::ParseExact(
                    "$($m.Groups['date'].Value) $timeField",
                    'yyyy-MM-dd HH:mm',
                    [Globalization.CultureInfo]::InvariantCulture)
            }
        } catch { }
        $result += [pscustomobject]@{
            Name            = $name
            IsDir           = ($m.Groups[1].Value -eq 'd')
            Length          = [int64]$m.Groups['size'].Value
            MtimeUtc        = if ($dt) { $dt.ToUniversalTime() } else { [datetime]::MinValue }
        }
    }
    return $result
}

function Get-AdbFileHash([string]$remoteFile) {
    $q = ConvertTo-AdbQuoted $remoteFile
    $out = @(Invoke-AdbArgs @('shell', 'md5sum ' + $q))
    $line = ([string]($out | Select-Object -First 1)).Trim()
    $m = [regex]::Match($line, '^([0-9a-fA-F]{32})\s')
    if (-not $m.Success) { throw "无法从设备读取文件哈希: $remoteFile -> $line" }
    return $m.Groups[1].Value.ToUpperInvariant()
}

function Invoke-AdbMkdir([string]$remoteDir) {
    $q = ConvertTo-AdbQuoted $remoteDir
    Invoke-AdbArgs @('shell', 'mkdir -p ' + $q) | Out-Null
}

function Invoke-AdbRm([string]$remotePath) {
    $q = ConvertTo-AdbQuoted $remotePath
    Invoke-AdbArgs @('shell', 'rm -rf ' + $q) | Out-Null
}

function Invoke-AdbPullFile([string]$remoteFile, [string]$localDest) {
    $dir = Split-Path -Parent $localDest
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $tmp = $localDest + '.syncpart'
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    Invoke-AdbArgs @('pull', $remoteFile, $tmp) | Out-Null
    if (-not (Test-Path -LiteralPath $tmp)) { throw "拉取失败: $remoteFile" }
    Move-Item -LiteralPath $tmp -Destination $localDest -Force
}

function Invoke-AdbPushFile([string]$localFile, [string]$remoteFile) {
    # 远端是 POSIX 路径, 不能用 Split-Path(Windows 上会把 / 转成 \)
    $idx = $remoteFile.LastIndexOf('/')
    $remoteDir = if ($idx -ge 0) { $remoteFile.Substring(0, $idx) } else { '' }
    if ($remoteDir) { Invoke-AdbMkdir $remoteDir }
    $tmp = $remoteFile + '.syncpart'
    Invoke-AdbArgs @('push', $localFile, $tmp) | Out-Null
    $q1 = ConvertTo-AdbQuoted $tmp
    $q2 = ConvertTo-AdbQuoted $remoteFile
    Invoke-AdbArgs @('shell', "mv -f $q1 $q2") | Out-Null
}

function Resolve-AdbSavesDir($cfg) {
    if ($script:ResolvedRemoteSavesDir) { return $script:ResolvedRemoteSavesDir }
    $candidates = @($cfg.androidDevicePath)
    foreach ($alt in @(
            '/sdcard/Android/data/com.chucklefish.stardewvalley/files/Saves',
            '/data/media/0/Android/data/com.chucklefish.stardewvalley/files/Saves')) {
        if ($alt -notin $candidates) { $candidates += $alt }
    }
    foreach ($c in $candidates) {
        try {
            $null = Get-AdbLsItems $c
            $script:ResolvedRemoteSavesDir = $c
            return $c
        } catch { }
    }
    throw '无法访问安卓存档目录。请检查: 设备是否连接、USB 调试是否授权、该目录是否存在。可改用 folder 模式。'
}

function Join-RemotePath([string]$base, [string]$child) {
    if (-not $child) { return $base.TrimEnd('/') }
    if (-not $base) { return $child.TrimStart('/') }
    return $base.TrimEnd('/') + '/' + $child
}

function Join-SavePath([string]$base, [string]$folder, [string]$file) {
    if ($folder) { return Join-Path (Join-Path $base $folder) $file }
    return Join-Path $base $file
}

# ---------------------------------------------------------------
# 存档状态扫描 (两侧统一结构: saves{folder{file{Length,MtimeUtc,Md5,LocalPath|RemotePath}}}, top{file{...}})
# ---------------------------------------------------------------
function Get-LocalSavesState([string]$savesDir) {
    $state = @{ saves = @{}; top = @{} }
    if (-not (Test-Path -LiteralPath $savesDir)) { return $state }
    foreach ($dir in @(Get-ChildItem -LiteralPath $savesDir -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($dir.Name -notmatch '_\d+$') { continue }
        $files = @{}
        foreach ($f in @(Get-ChildItem -LiteralPath $dir.FullName -File -Force -ErrorAction SilentlyContinue)) {
            if ($f.Name -match 'SAVETMP' -or $f.Name -match '\.back\.') { continue }
            $files[$f.Name] = [pscustomobject]@{
                Length   = $f.Length
                MtimeUtc = $f.LastWriteTime.ToUniversalTime()
                Md5      = $null
                LocalPath = $f.FullName
            }
        }
        $state.saves[$dir.Name] = $files
    }
    foreach ($f in @(Get-ChildItem -LiteralPath $savesDir -File -Force -ErrorAction SilentlyContinue)) {
        if ($f.Name -in @('EMERGENCY_SAVE','EMERGENCY_SAVE_old')) {
            $state.top[$f.Name] = [pscustomobject]@{
                Length    = $f.Length
                MtimeUtc  = $f.LastWriteTime.ToUniversalTime()
                Md5       = $null
                LocalPath = $f.FullName
            }
        }
    }
    return $state
}

function Get-RemoteSavesState([string]$remoteDir) {
    $state = @{ saves = @{}; top = @{} }
    $items = @(Get-AdbLsItems $remoteDir)
    foreach ($it in $items) {
        if ($it.IsDir) {
            if ($it.Name -notmatch '_\d+$') { continue }
            $dir = Join-RemotePath $remoteDir $it.Name
            $files = @{}
            foreach ($fi in @(Get-AdbLsItems $dir)) {
                if ($fi.IsDir) { continue }
                if ($fi.Name -match 'SAVETMP' -or $fi.Name -match '\.back\.') { continue }
                $files[$fi.Name] = [pscustomobject]@{
                    Length     = $fi.Length
                    MtimeUtc   = $fi.MtimeUtc
                    Md5        = $null
                    RemotePath = Join-RemotePath $dir $fi.Name
                }
            }
            $state.saves[$it.Name] = $files
        } else {
            if ($it.Name -in @('EMERGENCY_SAVE','EMERGENCY_SAVE_old')) {
                $state.top[$it.Name] = [pscustomobject]@{
                    Length     = $it.Length
                    MtimeUtc   = $it.MtimeUtc
                    Md5        = $null
                    RemotePath = Join-RemotePath $remoteDir $it.Name
                }
            }
        }
    }
    return $state
}

function Get-AndroidSideState($cfg) {
    if ($cfg.androidMode -eq 'folder') {
        $dir = $cfg.androidFolderPath
        if (-not (Test-Path -LiteralPath $dir)) {
            Write-Warn "安卓侧文件夹不存在, 将按空目录处理: $dir"
        }
        return Get-LocalSavesState $dir
    }
    $null = Get-ReadyAdbDevice
    $remote = Resolve-AdbSavesDir $cfg
    Write-Info "安卓存档目录: $remote"
    return Get-RemoteSavesState $remote
}

function Get-EntryHash($entry) {
    if ($entry.Md5) { return $entry.Md5 }
    if ($entry.PSObject.Properties['LocalPath']) {
        $entry.Md5 = (Get-FileHash -Algorithm MD5 -LiteralPath $entry.LocalPath).Hash
    } elseif ($entry.PSObject.Properties['RemotePath']) {
        $entry.Md5 = Get-AdbFileHash $entry.RemotePath
    } else {
        throw '条目缺少路径信息, 无法计算哈希'
    }
    return $entry.Md5
}

# ---------------------------------------------------------------
# 画面缩放保留: 星露谷会把 zoomLevel/uiScale/localCoopBaseZoomLevel 写进主存档 XML,
# 手机与电脑的缩放不同时, 直接同步会互相"带走"对方的画面缩放。
# 方案: 比较时忽略缩放标签的差异(规范化哈希); 写入某侧时恢复该侧原有的缩放值。
# ---------------------------------------------------------------
$script:ZoomTags = @('zoomLevel','uiScale','localCoopBaseZoomLevel')

function Is-ZoomManagedFile([string]$folder, [string]$file, $cfg) {
    return ($cfg.preserveZoom -and $cfg.preserveZoom -ne 'none' -and $folder -and $file -and $file -eq $folder)
}

function Should-PreserveZoomSide($cfg, [string]$side) {
    # side: 'pc' 或 'android'
    $mode = $cfg.preserveZoom
    if ($mode -eq 'both') { return $true }
    if ($mode -eq 'pc') { return ($side -eq 'pc') }
    if ($mode -eq 'android') { return ($side -eq 'android') }
    return $false
}

function Read-TextBytes([string]$path) {
    # 按 UTF-8 读取并去掉 BOM, 返回 @{ Text; HasBom }
    $bytes = [System.IO.File]::ReadAllBytes($path)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $text = if ($hasBom) { [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3) } else { [System.Text.Encoding]::UTF8.GetString($bytes) }
    return @{ Text = $text; HasBom = $hasBom }
}

function Get-SaveZoomValues([string]$path) {
    # 读取主存档中的缩放值; 某标签出现多次(如多人存档)时不返回该标签, 不做修改
    $map = @{}
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return $map }
    try {
        $text = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
    } catch { return $map }
    foreach ($tag in $script:ZoomTags) {
        $count = [regex]::Matches($text, '<' + $tag + '>').Count
        if ($count -eq 0) { continue }
        if ($count -ne 1) { return @{} }
        $m = [regex]::Match($text, '<' + $tag + '>([^<]*)</' + $tag + '>')
        if ($m.Success) { $map[$tag] = $m.Groups[1].Value }
    }
    return $map
}

function Restore-SaveZoom([string]$path, [hashtable]$oldValues) {
    # 把 path 中主存档的缩放标签恢复为 oldValues 的值, 保留 BOM; 返回是否改动
    if ($oldValues.Count -eq 0) { return $false }
    $r = Read-TextBytes $path
    if ($r.Text -notmatch '<(?:zoomLevel|uiScale|localCoopBaseZoomLevel)>') { return $false }
    $changed = $false
    foreach ($tag in $script:ZoomTags) {
        if (-not $oldValues.ContainsKey($tag)) { continue }
        $pattern = '<' + $tag + '>[^<]*</' + $tag + '>'
        if ([regex]::IsMatch($r.Text, $pattern)) {
            $r.Text = [regex]::Replace($r.Text, $pattern, '<' + $tag + '>' + $oldValues[$tag] + '</' + $tag + '>', 1)
            $changed = $true
        }
    }
    if ($changed) {
        $out = [System.Text.Encoding]::UTF8.GetBytes($r.Text)
        if ($r.HasBom) { $out = ([byte[]](0xEF,0xBB,0xBF)) + $out }
        [System.IO.File]::WriteAllBytes($path, $out)
    }
    return $changed
}

function Get-EntrySyncHash($entry, [bool]$normalize) {
    # 缩放保留模式的哈希: 有缩放标签时, 忽略缩放标签后计算; 否则与原始哈希一致
    if (-not $normalize) { return Get-EntryHash $entry }
    if ($entry.SyncMd5) { return $entry.SyncMd5 }
    if ($entry.PSObject.Properties['LocalPath'] -and $entry.LocalPath -and (Test-Path -LiteralPath $entry.LocalPath)) {
        $r = Read-TextBytes $entry.LocalPath
    } elseif ($entry.PSObject.Properties['RemotePath']) {
        $tmp = Join-Path $env:TEMP ('sdv_zoomhash_' + [guid]::NewGuid().ToString('N'))
        try {
            Invoke-AdbPullFile $entry.RemotePath $tmp
            $r = Read-TextBytes $tmp
        } finally {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    } else {
        throw '条目缺少路径信息, 无法计算哈希'
    }
    if ($r.Text -notmatch '<(?:zoomLevel|uiScale|localCoopBaseZoomLevel)>') {
        $h = Get-EntryHash $entry
    } else {
        $norm = [regex]::Replace($r.Text, '<(zoomLevel|uiScale|localCoopBaseZoomLevel)>[^<]*</\1>', '')
        $md5 = [System.Security.Cryptography.MD5]::Create()
        try {
            $h = ([BitConverter]::ToString($md5.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($norm))) -replace '-','')
        } finally {
            $md5.Dispose()
        }
    }
    $entry | Add-Member -NotePropertyName SyncMd5 -NotePropertyValue $h -Force
    return $h
}

function Test-EntrySame($e1, $e2, [bool]$normalize) {
    if ($null -eq $e1 -or $null -eq $e2) { return $false }
    if ($normalize) {
        # 快速路径: 完全一致直接视为相同; 否则忽略缩放标签再比较
        if ($e1.Length -eq $e2.Length -and (Get-EntryHash $e1) -eq (Get-EntryHash $e2)) { return $true }
        return ((Get-EntrySyncHash $e1 $true) -eq (Get-EntrySyncHash $e2 $true))
    }
    if ($e1.Length -ne $e2.Length) { return $false }
    # 大小相同并不代表内容相同(如两端各自保存了同大小但不同的内容),
    # 因此一律再比对 MD5, 确保不遗漏冲突。
    return ((Get-EntryHash $e1) -eq (Get-EntryHash $e2))
}

# ---------------------------------------------------------------
# 同步计划
# ---------------------------------------------------------------
function Resolve-EntryConflict($fW, $fA, $bFile, [bool]$normalize) {
    $hW = if ($normalize) { Get-EntrySyncHash $fW $true } else { Get-EntryHash $fW }
    $hA = if ($normalize) { Get-EntrySyncHash $fA $true } else { Get-EntryHash $fA }
    if ($hW -eq $hA) { return 'same' }
    if ($null -ne $bFile -and $bFile.md5) {
        if ($bFile.md5 -eq $hW) { return 'A' }   # Windows 未变 → 安卓胜
        if ($bFile.md5 -eq $hA) { return 'W' }   # 安卓未变 → Windows 胜
    }
    $diff = ($fW.MtimeUtc - $fA.MtimeUtc).TotalSeconds
    if ($diff -gt 3) { return 'W' }
    if ($diff -lt -3) { return 'A' }
    return 'tie'
}

function Add-SavePlanAction($plan, $type, $dir, $folder, $file, $detail) {
    [void]$plan.actions.Add(@{
        type   = $type
        dir    = $dir
        folder = $folder
        file   = $file
        detail = $detail
    })
}

function Compare-FileSets($plan, $wFiles, $aFiles, $bFiles, $folder, $warnPrefix, $cfg) {
    $files = @(($wFiles.Keys + $aFiles.Keys) | Sort-Object -Unique)
    foreach ($file in $files) {
        $fW = if ($wFiles.ContainsKey($file)) { $wFiles[$file] } else { $null }
        $fA = if ($aFiles.ContainsKey($file)) { $aFiles[$file] } else { $null }
        $bFile = if ($null -ne $bFiles -and $bFiles.ContainsKey($file)) { $bFiles[$file] } else { $null }
        $normalize = Is-ZoomManagedFile $folder $file $cfg

        if ($null -eq $fW) {
            if ($null -ne $bFile) {
                $plan.warnings += "$warnPrefix\$file 在 Windows 端已不存在(上次同步时两边都有)。按删除策略处理。"
                if ($plan.deletePolicy -eq 'mirror') {
                    Add-SavePlanAction $plan 'delete' 'W2A' $folder $file 'Windows 端文件被删除, 镜像删除安卓端'
                }
            } else {
                Add-SavePlanAction $plan 'new' 'A2W' $folder $file '安卓端新增文件'
            }
            continue
        }
        if ($null -eq $fA) {
            if ($null -ne $bFile) {
                $plan.warnings += "$warnPrefix\$file 在安卓端已不存在(上次同步时两边都有)。按删除策略处理。"
                if ($plan.deletePolicy -eq 'mirror') {
                    Add-SavePlanAction $plan 'delete' 'A2W' $folder $file '安卓端文件被删除, 镜像删除 Windows 端'
                }
            } else {
                Add-SavePlanAction $plan 'new' 'W2A' $folder $file 'Windows 端新增文件'
            }
            continue
        }
        if (Test-EntrySame $fW $fA $normalize) { continue }
        $winner = Resolve-EntryConflict $fW $fA $bFile $normalize
        if ($winner -eq 'W') {
            Add-SavePlanAction $plan 'update' 'W2A' $folder $file 'Windows 端内容较新, 覆盖安卓端'
        } elseif ($winner -eq 'A') {
            Add-SavePlanAction $plan 'update' 'A2W' $folder $file '安卓端内容较新, 覆盖 Windows 端'
        } else {
            Add-SavePlanAction $plan 'conflict' 'none' $folder $file '两端都已修改, 无法自动判定'
        }
    }
}

function New-SyncPlan($wState, $aState, $baseline, $cfg) {
    $plan = @{
        actions      = New-Object System.Collections.ArrayList
        warnings     = New-Object System.Collections.ArrayList
        deletePolicy = $cfg.deletePolicy
    }
    $bSaves = if ($baseline.ContainsKey('saves')) { $baseline.saves } else { @{} }
    $folders = @(($wState.saves.Keys + $aState.saves.Keys) | Sort-Object -Unique)
    foreach ($folder in $folders) {
        $inW = $wState.saves.ContainsKey($folder)
        $inA = $aState.saves.ContainsKey($folder)
        $bFolder = if ($bSaves.ContainsKey($folder)) { $bSaves[$folder] } else { $null }

        if ($inW -and -not $inA) {
            if ($null -ne $bFolder) {
                $plan.warnings.Add("存档 [$folder] 在安卓端已不存在(上次同步时两边都有)。按删除策略处理。") | Out-Null
                if ($cfg.deletePolicy -eq 'mirror') {
                    Add-SavePlanAction $plan 'delete' 'A2W' $folder '' '安卓端文件夹被删除, 镜像删除 Windows 端'
                }
            } else {
                Add-SavePlanAction $plan 'new' 'W2A' $folder '' 'Windows 端新增存档'
            }
            continue
        }
        if ($inA -and -not $inW) {
            if ($null -ne $bFolder) {
                $plan.warnings.Add("存档 [$folder] 在 Windows 端已不存在(上次同步时两边都有)。按删除策略处理。") | Out-Null
                if ($cfg.deletePolicy -eq 'mirror') {
                    Add-SavePlanAction $plan 'delete' 'W2A' $folder '' 'Windows 端文件夹被删除, 镜像删除安卓端'
                }
            } else {
                Add-SavePlanAction $plan 'new' 'A2W' $folder '' '安卓端新增存档'
            }
            continue
        }
        if (-not $inW -and -not $inA) { continue }

        $wFiles = $wState.saves[$folder]
        $aFiles = $aState.saves[$folder]
        $bFiles = if ($null -ne $bFolder) { $bFolder } else { @{} }
        Compare-FileSets $plan $wFiles $aFiles $bFiles $folder "$folder" $cfg
    }

    # 顶层特殊文件(紧急存档等)
    $bTop = if ($baseline.ContainsKey('top')) { $baseline.top } else { @{} }
    $topW = @{}
    $topA = @{}
    foreach ($k in $wState.top.Keys) { $topW[$k] = $wState.top[$k] }
    foreach ($k in $aState.top.Keys) { $topA[$k] = $aState.top[$k] }
    Compare-FileSets $plan $topW $topA $bTop '' '<存档根目录>' $cfg
    return $plan
}

function Show-Plan($plan) {
    foreach ($w in $plan.warnings) {
        Write-Warn "! $w"
    }
    $actions = @($plan.actions)
    if ($actions.Count -eq 0) {
        Write-Ok '两侧已一致, 无需同步。'
        return
    }
    Write-Info "计划执行 $($actions.Count) 项操作:"
    $i = 0
    foreach ($a in $actions) {
        $i++
        $loc = if ($a.folder) { "$($a.folder)\$($a.file)" } else { $a.file }
        $dirText = switch ($a.dir) {
            'W2A' { 'Windows → 安卓' }
            'A2W' { '安卓 → Windows' }
            default { '需人工处理' }
        }
        $typeText = switch ($a.type) {
            'new'      { '新建' }
            'update'   { '覆盖' }
            'delete'   { '删除' }
            'conflict' { '冲突' }
            default    { $a.type }
        }
        Write-SyncMsg 'info' ("  [{0:D2}] {1,-4} {2,-15} {3,-30} {4}" -f $i, $typeText, $dirText, $loc, $a.detail)
    }
}

# ---------------------------------------------------------------
# 执行
# ---------------------------------------------------------------
function Backup-LocalEntry($entry, $backupRoot, $relPath) {
    if ($NoBackup) { return }
    $dest = Join-Path $backupRoot $relPath
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
    Copy-Item -LiteralPath $entry.LocalPath -Destination $dest -Force
    Write-Info "已备份: $relPath"
}

function Backup-RemoteEntry($entry, $backupRoot, $relPath) {
    if ($NoBackup) { return }
    $dest = Join-Path $backupRoot $relPath
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
    Invoke-AdbPullFile $entry.RemotePath $dest
    Write-Info "已备份: $relPath"
}

function Copy-LocalFile([string]$src, [string]$dst) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dst) | Out-Null
    $tmp = $dst + '.syncpart'
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    Copy-Item -LiteralPath $src -Destination $tmp -Force
    Move-Item -LiteralPath $tmp -Destination $dst -Force
}

function Get-StateEntry($state, $folder, $file) {
    if ($folder) { return $state.saves[$folder][$file] }
    return $state.top[$file]
}

function Invoke-UpdateCopyWithZoom($a, $cfg, $winnerEntry, $loserEntry, $backupRoot, $relPath, $isAdb, $remoteSaves) {
    $side = if ($a.dir -eq 'W2A') { 'android' } else { 'pc' }
    $isMain = ($a.folder -and $a.file -and $a.file -eq $a.folder)
    $preserve = ($isMain -and (Should-PreserveZoomSide $cfg $side))
    $oldZoom = @{}
    if ($preserve) {
        # 旧缩放值必须在覆盖前读取(adb W2A 例外: 旧文件在备份动作后才可读取)
        if (-not ($a.dir -eq 'W2A' -and $isAdb)) {
            $oldZoom = Get-SaveZoomValues $loserEntry.LocalPath
        }
    }

    if ($a.dir -eq 'W2A') {
        if (-not $isAdb) {
            # folder 模式: 目标在电脑本地
            Backup-LocalEntry $loserEntry $backupRoot $relPath
            $dest = Join-SavePath $cfg.androidFolderPath $a.folder $a.file
            Copy-LocalFile $winnerEntry.LocalPath $dest
            if ($preserve) {
                if ($oldZoom.Count -gt 0) {
                    $mtime = (Get-Item -LiteralPath $dest).LastWriteTime
                    if (Restore-SaveZoom $dest $oldZoom) {
                        (Get-Item -LiteralPath $dest).LastWriteTime = $mtime
                        $winnerEntry.LocalPath = $dest
                        $winnerEntry.Length = (Get-Item -LiteralPath $dest).Length
                        $winnerEntry.MtimeUtc = (Get-Item -LiteralPath $dest).LastWriteTime.ToUniversalTime()
                        $winnerEntry.Md5 = $null
                        $winnerEntry | Add-Member -NotePropertyName SyncMd5 -NotePropertyValue $null -Force
                        Write-Info "已保留安卓端缩放设置: $($a.file)"
                    }
                }
            }
        } else {
            # adb 模式: 备份后推送, 再从备份文件读取旧的缩放并修复远端
            Backup-RemoteEntry $loserEntry $backupRoot $relPath
            $remoteDest = Join-RemotePath (Join-RemotePath $remoteSaves $a.folder) $a.file
            Invoke-AdbPushFile $winnerEntry.LocalPath $remoteDest
            if ($preserve) {
                $oldZoom = Get-SaveZoomValues (Join-Path $backupRoot $relPath)
                if ($oldZoom.Count -gt 0) {
                    $tmp = Join-Path $env:TEMP ('sdv_zoomfix_' + [guid]::NewGuid().ToString('N'))
                    try {
                        Invoke-AdbPullFile $remoteDest $tmp
                        $mtime = (Get-Item -LiteralPath $tmp).LastWriteTime
                        if (Restore-SaveZoom $tmp $oldZoom) {
                            (Get-Item -LiteralPath $tmp).LastWriteTime = $mtime
                            Invoke-AdbPushFile $tmp $remoteDest
                            $winnerEntry.Length = (Get-Item -LiteralPath $tmp).Length
                            $winnerEntry.MtimeUtc = $mtime.ToUniversalTime()
                            $winnerEntry.Md5 = $null
                            $winnerEntry | Add-Member -NotePropertyName SyncMd5 -NotePropertyValue $null -Force
                            Write-Info "已保留安卓端缩放设置: $($a.file)"
                        }
                    } finally {
                        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                    }
                }
            }
        }
    } else {
        # A2W: 写入 Windows 端
        if (-not $isAdb) {
            Backup-LocalEntry $loserEntry $backupRoot $relPath
            $dest = Join-SavePath $cfg.windowsSavesPath $a.folder $a.file
            Copy-LocalFile $winnerEntry.LocalPath $dest
        } else {
            Backup-LocalEntry $loserEntry $backupRoot $relPath
            $dest = Join-SavePath $cfg.windowsSavesPath $a.folder $a.file
            Invoke-AdbPullFile $winnerEntry.RemotePath $dest
        }
        if ($preserve) {
            if ($oldZoom.Count -gt 0) {
                $mtime = (Get-Item -LiteralPath $dest).LastWriteTime
                if (Restore-SaveZoom $dest $oldZoom) {
                    (Get-Item -LiteralPath $dest).LastWriteTime = $mtime
                    $winnerEntry.LocalPath = $dest
                    $winnerEntry.Length = (Get-Item -LiteralPath $dest).Length
                    $winnerEntry.MtimeUtc = (Get-Item -LiteralPath $dest).LastWriteTime.ToUniversalTime()
                    $winnerEntry.Md5 = $null
                    $winnerEntry | Add-Member -NotePropertyName SyncMd5 -NotePropertyValue $null -Force
                    Write-Info "已保留电脑端缩放设置: $($a.file)"
                }
            }
        }
    }
}

function Invoke-SyncPlan($plan, $cfg, $wState, $aState, $scope, $allowAsk) {
    $actions = @($plan.actions)
    $scoped = @($actions | Where-Object {
        ($scope -eq 'both') -or
        ($scope -eq 'pull' -and $_.dir -eq 'A2W') -or
        ($scope -eq 'push' -and $_.dir -eq 'W2A')
    })
    if ($scoped.Count -eq 0) {
        Write-Ok '本次没有需要执行的操作。'
        return $false
    }
    $hasPush = @($scoped | Where-Object { $_.dir -eq 'W2A' -and $_.type -in @('new','update','delete') }).Count -gt 0
    if ($hasPush) {
        Write-Warn '提示: 若你使用了 mod, 按 wiki 要求传 PC→安卓前必须先移除自定义内容, 否则存档可能在安卓端损坏。'
        if (-not (Confirm-Yes '仍要继续向安卓端写入吗?')) {
            Write-Info '已取消。'
            return $false
        }
    }

    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backupRoot = Join-Path $cfg.backupDir $timestamp
    $isAdb = ($cfg.androidMode -eq 'adb')
    $remoteSaves = $null
    if ($isAdb) { $remoteSaves = Resolve-AdbSavesDir $cfg }

    $synced = New-Object System.Collections.ArrayList
    $deleted = New-Object System.Collections.ArrayList
    $sorted = @($scoped | Sort-Object @{ Expression = { if ($_.type -eq 'delete') { 1 } else { 0 } } })

    foreach ($a in $sorted) {
        $loc = if ($a.folder) { "$($a.folder)\$($a.file)" } else { $a.file }
        if ($a.type -eq 'conflict') {
            if (-not ($allowAsk -and $script:Interactive -and -not $script:GuiMode -and -not $Force)) {
                # 非交互: 均为无法自动判定的平局, 跳过并提示
                Write-Warn "冲突 [$loc]: 两端都已修改且时间接近, 已跳过(不会覆盖任何一端)。可手动选择或改用 ask 策略。"
                continue
            }
            $ans = Read-Host "冲突 [$loc]: 两端都已修改, 保留哪一端? [W]indows / [A]ndroid / [S]跳过 (默认 S)"
            $ans = $ans.Trim().ToUpperInvariant()
            if ($ans -eq 'W') {
                $a.type = 'update'; $a.dir = 'W2A'
            } elseif ($ans -eq 'A') {
                $a.type = 'update'; $a.dir = 'A2W'
            } else {
                Write-Warn "已跳过冲突文件: $loc"
                continue
            }
        }

        switch ($a.type) {
            'new' {
                $srcSide = if ($a.dir -eq 'W2A') { $wState } else { $aState }
                if ($a.file) {
                    $entry = Get-StateEntry $srcSide $a.folder $a.file
                    if ($a.dir -eq 'W2A') {
                        if (-not $isAdb) {
                            Copy-LocalFile $entry.LocalPath (Join-SavePath $cfg.androidFolderPath $a.folder $a.file)
                        } else {
                            Invoke-AdbPushFile $entry.LocalPath (Join-RemotePath (Join-RemotePath $remoteSaves $a.folder) $a.file)
                        }
                    } else {
                        $localDest = Join-SavePath $cfg.windowsSavesPath $a.folder $a.file
                        if (-not $isAdb) {
                            Copy-LocalFile $entry.LocalPath $localDest
                        } else {
                            Invoke-AdbPullFile $entry.RemotePath $localDest
                        }
                    }
                    $synced.Add(@{ folder = $a.folder; file = $a.file; entry = $entry }) | Out-Null
                    Write-Ok "新建: $loc  ($($a.dir))"
                } else {
                    # 整个文件夹
                    $srcFiles = $srcSide.saves[$a.folder]
                    foreach ($name in @($srcFiles.Keys)) {
                        $entry = $srcFiles[$name]
                        if ($a.dir -eq 'W2A') {
                            if (-not $isAdb) {
                                Copy-LocalFile $entry.LocalPath (Join-SavePath $cfg.androidFolderPath $a.folder $name)
                            } else {
                                Invoke-AdbPushFile $entry.LocalPath (Join-RemotePath (Join-RemotePath $remoteSaves $a.folder) $name)
                            }
                        } else {
                            $localDest = Join-SavePath $cfg.windowsSavesPath $a.folder $name
                            if (-not $isAdb) {
                                Copy-LocalFile $entry.LocalPath $localDest
                            } else {
                                Invoke-AdbPullFile $entry.RemotePath $localDest
                            }
                        }
                        $synced.Add(@{ folder = $a.folder; file = $name; entry = $entry }) | Out-Null
                    }
                    if ($srcFiles.Count -eq 0) {
                        # 空文件夹也建立目录
                        $localDir = Join-Path $cfg.windowsSavesPath $a.folder
                        $remoteDir = Join-RemotePath $remoteSaves $a.folder
                        if ($a.dir -eq 'A2W') {
                            if ($isAdb) { New-Item -ItemType Directory -Force -Path $localDir | Out-Null }
                            else { New-Item -ItemType Directory -Force -Path $localDir | Out-Null }
                        } else {
                            if ($isAdb) { Invoke-AdbMkdir $remoteDir }
                            else { New-Item -ItemType Directory -Force -Path (Join-Path $cfg.androidFolderPath $a.folder) | Out-Null }
                        }
                    }
                    Write-Ok "新建存档: $($a.folder)  ($($a.dir))"
                }
            }
            'update' {
                $loserSide = if ($a.dir -eq 'W2A') { $aState } else { $wState }
                $winnerSide = if ($a.dir -eq 'W2A') { $wState } else { $aState }
                $loserEntry = Get-StateEntry $loserSide $a.folder $a.file
                $winnerEntry = Get-StateEntry $winnerSide $a.folder $a.file
                $relPath = if ($a.folder) { Join-Path $a.folder $a.file } else { $a.file }
                Invoke-UpdateCopyWithZoom $a $cfg $winnerEntry $loserEntry $backupRoot $relPath $isAdb $remoteSaves
                $synced.Add(@{ folder = $a.folder; file = $a.file; entry = $winnerEntry }) | Out-Null
                Write-Ok "覆盖: $loc  ($($a.dir))"
            }
            'delete' {
                $loserSide = if ($a.dir -eq 'W2A') { $aState } else { $wState }
                $relPath = if ($a.folder) { Join-Path $a.folder $a.file } else { $a.file }
                if (-not (Confirm-Yes "确认删除 [$relPath]? 删除前会先备份。")) {
                    Write-Warn "已跳过删除: $relPath"
                    continue
                }
                if ($a.file) {
                    $entry = Get-StateEntry $loserSide $a.folder $a.file
                    if ($isAdb) {
                        if ($a.dir -eq 'W2A') {
                            Backup-RemoteEntry $entry $backupRoot $relPath
                            Invoke-AdbRm $entry.RemotePath
                        } else {
                            Backup-LocalEntry $entry $backupRoot $relPath
                            Remove-Item -LiteralPath $entry.LocalPath -Force
                        }
                    } else {
                        if ($a.dir -eq 'W2A') {
                            Backup-LocalEntry $entry $backupRoot $relPath
                            Remove-Item -LiteralPath $entry.LocalPath -Force
                        } else {
                            Backup-LocalEntry $entry $backupRoot $relPath
                            Remove-Item -LiteralPath $entry.LocalPath -Force
                        }
                    }
                    $deleted.Add(@{ folder = $a.folder; file = $a.file }) | Out-Null
                } else {
                    # 整个文件夹
                    $srcFiles = $loserSide.saves[$a.folder]
                    foreach ($name in @($srcFiles.Keys)) {
                        $entry = $srcFiles[$name]
                        $p = Join-Path $a.folder $name
                        if ($isAdb) {
                            if ($a.dir -eq 'W2A') { Backup-RemoteEntry $entry $backupRoot $p }
                            else { Backup-LocalEntry $entry $backupRoot $p }
                        } else {
                            Backup-LocalEntry $entry $backupRoot $p
                        }
                        $deleted.Add(@{ folder = $a.folder; file = $name }) | Out-Null
                    }
                    if ($isAdb) {
                        if ($a.dir -eq 'W2A') {
                            Invoke-AdbRm (Join-RemotePath $remoteSaves $a.folder)
                        } else {
                            Remove-Item -LiteralPath (Join-Path $cfg.windowsSavesPath $a.folder) -Recurse -Force
                        }
                    } else {
                        $target = if ($a.dir -eq 'W2A') { Join-Path $cfg.androidFolderPath $a.folder } else { Join-Path $cfg.windowsSavesPath $a.folder }
                        Remove-Item -LiteralPath $target -Recurse -Force
                    }
                }
                Write-Ok "删除: $relPath"
            }
        }
    }

    # 更新同步记录
    $baseline = Get-Baseline
    Update-Baseline $baseline $synced $deleted $cfg
    Save-Baseline $baseline
    Write-Ok '同步完成。'
    return $true
}

function Update-Baseline($baseline, $synced, $deleted, $cfg) {
    foreach ($d in $deleted) {
        if ($d.folder) {
            if ($baseline.ContainsKey('saves') -and $baseline.saves.ContainsKey($d.folder)) {
                if ($d.file) { $baseline.saves[$d.folder].Remove($d.file) | Out-Null }
                else { $baseline.saves.Remove($d.folder) | Out-Null }
            }
        } else {
            if ($baseline.ContainsKey('top') -and $baseline.top.ContainsKey($d.file)) {
                $baseline.top.Remove($d.file) | Out-Null
            }
        }
    }
    foreach ($s in $synced) {
        $e = $s.entry
        $normalize = Is-ZoomManagedFile $s.folder $s.file $cfg
        $hash = if ($normalize) { (Get-EntrySyncHash $e $true) } else { (Get-EntryHash $e) }
        $rec = @{
            length  = $e.Length
            mtimeUtc = $e.MtimeUtc.ToString('o')
            md5     = $hash
        }
        if ($s.folder) {
            if (-not $baseline.ContainsKey('saves')) { $baseline['saves'] = @{} }
            if (-not $baseline.saves.ContainsKey($s.folder)) { $baseline.saves[$s.folder] = @{} }
            $baseline.saves[$s.folder][$s.file] = $rec
        } else {
            if (-not $baseline.ContainsKey('top')) { $baseline['top'] = @{} }
            $baseline.top[$s.file] = $rec
        }
    }
}

# ---------------------------------------------------------------
# 高层命令
# ---------------------------------------------------------------
function Test-GameRunning {
    return @(Get-Process -Name 'Stardew Valley','StardewValley' -ErrorAction SilentlyContinue)
}

function Assert-SyncReady($cfg) {
    $running = @(Test-GameRunning)
    if ($running.Count -gt 0) {
        if (-not $Force) {
            throw '检测到星露谷物语正在运行。请先关闭游戏再同步, 否则可能覆盖正在写入的存档。'
        }
        Write-Warn '星露谷物语正在运行, 已通过 -Force 强制继续(不推荐)。'
    }
    if (-not (Test-Path -LiteralPath $cfg.windowsSavesPath)) {
        Write-Warn "Windows 存档目录不存在: $($cfg.windowsSavesPath)"
        if (-not (Confirm-Yes '仍要继续吗? (可能只是从未在该目录保存过)' $true)) {
            throw '已取消。'
        }
    }
}

function New-SyncContext($cfg) {
    Assert-SyncReady $cfg
    if ($ResetState -and (Test-Path -LiteralPath $script:StatePath)) {
        Remove-Item -LiteralPath $script:StatePath -Force
        Write-Warn '已重置上次同步记录, 本次将按修改时间比较。'
    }
    Write-Info "扫描 Windows 存档: $($cfg.windowsSavesPath)"
    $wState = Get-LocalSavesState $cfg.windowsSavesPath
    Write-Info '扫描安卓侧存档...'
    $aState = Get-AndroidSideState $cfg
    $baseline = Get-Baseline
    $plan = New-SyncPlan $wState $aState $baseline $cfg
    return @{ w = $wState; a = $aState; baseline = $baseline; plan = $plan }
}

function Show-Status {
    $cfg = Get-StdConfig
    Write-Info '================= 当前配置 ================='
    Write-SyncMsg 'info' ("  Windows 存档路径 : {0}" -f $cfg.windowsSavesPath)
    Write-SyncMsg 'info' ("  存在?             : {0}" -f (Test-Path -LiteralPath $cfg.windowsSavesPath))
    Write-SyncMsg 'info' ("  安卓接入方式       : {0}" -f $cfg.androidMode)
    if ($cfg.androidMode -eq 'adb') {
        Write-SyncMsg 'info' ("  安卓存档路径      : {0}" -f $cfg.androidDevicePath)
        Write-SyncMsg 'info' ("  adb 路径          : {0}" -f $cfg.adbPath)
        try {
            $devs = @(Get-AdbDevices)
            if ($devs.Count -eq 0) { Write-SyncMsg 'warn' '  adb 设备          : 无' }
            else {
                foreach ($d in $devs) {
                    $state = if ($d.Status -eq 'device') { '已连接' } else { $d.Status }
                    Write-SyncMsg 'info' ("  adb 设备          : {0} ({1})" -f $d.Serial, $state)
                }
            }
        } catch {
            Write-SyncMsg 'err' "  adb 检测失败      : $($_.Exception.Message)"
        }
    } else {
        Write-SyncMsg 'info' ("  安卓侧文件夹       : {0}" -f $cfg.androidFolderPath)
        Write-SyncMsg 'info' ("  存在?             : {0}" -f (Test-Path -LiteralPath $cfg.androidFolderPath))
    }
    Write-SyncMsg 'info' ("  备份目录           : {0}" -f $cfg.backupDir)
    Write-SyncMsg 'info' ("  冲突策略           : {0}" -f $cfg.conflictPolicy)
    Write-SyncMsg 'info' ("  删除策略           : {0}" -f $cfg.deletePolicy)
    Write-SyncMsg 'info' ("  同步记录文件       : {0}" -f $script:StatePath)
    Write-Info '============================================='
}

function Show-Backups {
    $cfg = Get-StdConfig
    $dir = $cfg.backupDir
    if (-not (Test-Path -LiteralPath $dir)) {
        Write-Info '暂无备份。'
        return
    }
    $items = @(Get-ChildItem -LiteralPath $dir -Directory | Sort-Object LastWriteTime -Descending)
    if ($items.Count -eq 0) { Write-Info '暂无备份。'; return }
    Write-Info "备份目录: $dir"
    foreach ($it in $items) {
        $files = @(Get-ChildItem -LiteralPath $it.FullName -Recurse -File)
        $size = ($files | Measure-Object Length -Sum).Sum
        Write-SyncMsg 'info' ("  {0}   {1} 个文件, {2:N1} MB" -f $it.Name, $files.Count, ($size / 1MB))
    }
}

function Invoke-StdSync($scope, $interactive) {
    $cfg = Get-StdConfig
    $ctx = New-SyncContext $cfg
    Show-Plan $ctx.plan
    $scopedCount = @($ctx.plan.actions | Where-Object {
        ($scope -eq 'both') -or
        ($scope -eq 'pull' -and $_.dir -eq 'A2W') -or
        ($scope -eq 'push' -and $_.dir -eq 'W2A')
    }).Count
    if ($scopedCount -eq 0) { return }
    if ($interactive -and -not (Confirm-Yes '确认执行以上操作?')) {
        Write-Info '已取消。'
        return
    }
    Invoke-SyncPlan $ctx.plan $cfg $ctx.w $ctx.a $scope $interactive
}

# ---------------------------------------------------------------
# 交互菜单
# ---------------------------------------------------------------
function Edit-Settings {
    $cfg = Get-StdConfig
    Write-Info '=== 修改设置(直接回车保持不变) ==='
    $v = Read-Host "Windows 存档路径 [$($cfg.windowsSavesPath)]"
    if ($v.Trim()) { $cfg.windowsSavesPath = $v.Trim() }

    $v = Read-Host "安卓接入方式 [folder=文件夹同步 / adb=USB直连] ($($cfg.androidMode))"
    if ($v.Trim() -in @('adb','folder')) { $cfg.androidMode = $v.Trim() }

    if ($cfg.androidMode -eq 'adb') {
        $v = Read-Host "adb 程序路径 [回车自动查找] ($($cfg.adbPath))"
        if ($v.Trim()) { $cfg.adbPath = $v.Trim() }
        Write-Info 'adb 模式: 手机内路径保持默认即可(程序会自动尝试 /sdcard、/data/media/0 等常见位置)。'
        $v = Read-Host "安卓存档路径(手机内) [$($cfg.androidDevicePath)]"
        if ($v.Trim()) { $cfg.androidDevicePath = $v.Trim() }
    } else {
        Write-Info 'folder 模式: 该目录应存放手机存档的镜像(网盘同步/USB 拷贝出来的 Saves 内容), 不存在时会自动创建。'
        $v = Read-Host "安卓侧文件夹(手机存档的本地镜像) [$($cfg.androidFolderPath)]"
        if ($v.Trim()) { $cfg.androidFolderPath = $v.Trim() }
    }

    $v = Read-Host "备份目录 [$($cfg.backupDir)]"
    if ($v.Trim()) { $cfg.backupDir = $v.Trim() }
    $v = Read-Host "冲突策略 [newest=保留较新 / ask=每次询问 / skip=跳过] ($($cfg.conflictPolicy))"
    if ($v.Trim() -in @('newest','ask','skip')) { $cfg.conflictPolicy = $v.Trim() }
    $v = Read-Host "删除策略 [none=不传播删除 / mirror=镜像删除] ($($cfg.deletePolicy))"
    if ($v.Trim() -in @('none','mirror')) { $cfg.deletePolicy = $v.Trim() }
    $v = Read-Host "保留画面缩放 [both=两端各自保留(推荐) / pc=只保留电脑 / android=只保留手机 / none=不保留] ($($cfg.preserveZoom))"
    if ($v.Trim() -in @('none','pc','android','both')) { $cfg.preserveZoom = $v.Trim() }

    Save-StdConfig
}

function Show-Help {
    Write-Info @'
使用说明:
  1) 首次使用: 先进入 [1] 修改设置, 配置好 Windows 存档路径和安卓接入方式。
  2) 两种安卓接入方式:
     - folder: 把手机 Saves 文件夹(Android/data/com.chucklefish.stardewvalley/files/Saves)
               通过网盘/USB/FTP 等同步到电脑上的一个目录, 然后程序在该目录与本机存档间同步。
     - adb:    手机开启 USB 调试并连接电脑(或无线调试), 程序通过 adb 直接读写手机存档。
  3) 同步前请关闭游戏; 每次覆盖/删除前都会自动备份到 backups 目录。
  4) 传 PC→安卓前若使用过 mod, 必须先移除 mod 内容, 否则存档可能损坏。
  5) 安卓端紧急存档 EMERGENCY_SAVE 也会同步; 若不需要, 删除即可。
  6) 画面缩放保留: 星露谷会把缩放写进存档, 同步到某侧时会自动恢复该侧原有的缩放
     (设置 preserveZoom: both/pc/android/none), 避免手机和电脑互相改掉对方的画面缩放。
命令行方式(定时任务/脚本):
  -Scan  预览  |  -Sync 双向  |  -Pull 安卓→Windows  |  -Push Windows→安卓
  附加: -Force 跳过确认, -ConflictPolicy newest/skip, -DeletePolicy none/mirror
'@
}

function Show-Menu {
    while ($true) {
        $script:Interactive = $true
        $cfg = Get-StdConfig
        Clear-Host
        Write-SyncMsg 'info' '=============================================='
        Write-SyncMsg 'info' '   星露谷物语 存档双向同步器 (Windows ⇄ Android)'
        Write-SyncMsg 'info' '=============================================='
        Write-SyncMsg 'info' ("  Windows 存档: {0}" -f $cfg.windowsSavesPath)
        Write-SyncMsg 'info' ("  存在?        : {0}" -f (Test-Path -LiteralPath $cfg.windowsSavesPath))
        if ($cfg.androidMode -eq 'adb') {
            Write-SyncMsg 'info' ("  安卓          : adb 直连 ({0})" -f $cfg.androidDevicePath)
        } else {
            Write-SyncMsg 'info' ("  安卓          : 文件夹 ({0})" -f $cfg.androidFolderPath)
        }
        Write-SyncMsg 'info' ("  备份目录      : {0}" -f $cfg.backupDir)
        Write-SyncMsg 'info' '----------------------------------------------'
        Write-SyncMsg 'info' ' [1] 修改设置'
        Write-SyncMsg 'info' ' [2] 检查安卓连接'
        Write-SyncMsg 'info' ' [3] 扫描并预览同步计划'
        Write-SyncMsg 'info' ' [4] 执行双向同步'
        Write-SyncMsg 'info' ' [5] 仅 安卓 → Windows'
        Write-SyncMsg 'info' ' [6] 仅 Windows → 安卓'
        Write-SyncMsg 'info' ' [7] 查看备份'
        Write-SyncMsg 'info' ' [8] 帮助'
        Write-SyncMsg 'info' ' [9] 退出'
        $choice = Read-Host '请选择'
        switch ($choice.Trim()) {
            '1' { Edit-Settings }
            '2' {
                if ($cfg.androidMode -eq 'adb') {
                    Show-AdbDiagnostics
                    try {
                        $dir = Resolve-AdbSavesDir $cfg
                        Write-Ok "已定位安卓存档目录: $dir"
                    } catch { Write-Err $_.Exception.Message }
                } else {
                    Write-SyncMsg 'info' ("安卓侧文件夹: {0}  存在: {1}" -f $cfg.androidFolderPath, (Test-Path -LiteralPath $cfg.androidFolderPath))
                }
            }
            '3' {
                try { $ctx = New-SyncContext $cfg; Show-Plan $ctx.plan } catch { Write-Err $_.Exception.Message }
            }
            '4' {
                try { Invoke-StdSync 'both' $true } catch { Write-Err $_.Exception.Message }
            }
            '5' {
                try { Invoke-StdSync 'pull' $true } catch { Write-Err $_.Exception.Message }
            }
            '6' {
                try { Invoke-StdSync 'push' $true } catch { Write-Err $_.Exception.Message }
            }
            '7' { Show-Backups }
            '8' { Show-Help }
            '9' { return }
            default { Write-Warn '无效选择。' }
        }
        if ($choice.Trim() -ne '9') {
            Write-SyncMsg 'info' ''
            $null = Read-Host '按回车返回菜单'
        }
    }
}

# ---------------------------------------------------------------
# 入口
# ---------------------------------------------------------------
if ($MyInvocation.InvocationName -eq '.') {
    # 被 GUI 等脚本点引用: 只提供函数定义
    return
}

if ($Status) { Show-Status }
if ($Scan) {
    try {
        $script:Interactive = $false
        $cfg = Get-StdConfig
        $ctx = New-SyncContext $cfg
        Show-Plan $ctx.plan
    } catch {
        Write-Err "扫描失败: $($_.Exception.Message)"
        exit 1
    }
}
if ($Sync) {
    $script:Interactive = -not $Force
    try { Invoke-StdSync 'both' (-not $Force) } catch { Write-Err "同步失败: $($_.Exception.Message)"; exit 1 }
}
if ($Pull) {
    $script:Interactive = -not $Force
    try { Invoke-StdSync 'pull' (-not $Force) } catch { Write-Err "同步失败: $($_.Exception.Message)"; exit 1 }
}
if ($Push) {
    $script:Interactive = -not $Force
    try { Invoke-StdSync 'push' (-not $Force) } catch { Write-Err "同步失败: $($_.Exception.Message)"; exit 1 }
}
if ($Backups) { Show-Backups }

if (-not ($Status -or $Scan -or $Sync -or $Pull -or $Push -or $Backups) -or $Menu) {
    Show-Menu
}
