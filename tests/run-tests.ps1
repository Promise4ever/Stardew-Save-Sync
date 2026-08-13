# 星露谷物语存档同步器 - 功能测试 (folder 模式)
# 运行: powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
$ErrorActionPreference = 'Stop'
$script:MainScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'StardewSaveSync.ps1'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'StardewSaveSync.ps1')
$script:Root = Join-Path $env:TEMP ("StardewSyncTest_" + [guid]::NewGuid().ToString('N'))
$script:Win = Join-Path $script:Root 'WinSaves'
$script:And = Join-Path $script:Root 'AndSaves'
$script:Bak = Join-Path $script:Root 'backups'
$script:Cfg = Join-Path $script:Root 'config.json'
$script:Fails = 0
$script:Passes = 0

function Invoke-Main([string[]]$extraArgs) {
    $args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:MainScript,
        '-ConfigPath', $script:Cfg,
        '-WindowsPath', $script:Win,
        '-AndroidPath', $script:And,
        '-Mode', 'folder',
        '-BackupDir', $script:Bak) + $extraArgs
    $out = & powershell.exe @args 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        throw "主程序退出码 $code`n$($out | Out-String)"
    }
    return ($out | Out-String)
}

function Assert([bool]$cond, [string]$name) {
    if ($cond) { $script:Passes++; Write-Host "[PASS] $name" -ForegroundColor Green }
    else { $script:Fails++; Write-Host "[FAIL] $name" -ForegroundColor Red }
}

function Assert-NotExists([string]$path, [string]$name) {
    Assert (-not (Test-Path -LiteralPath $path)) $name
}

function Assert-Exists([string]$path, [string]$name) {
    Assert (Test-Path -LiteralPath $path) $name
}

function Set-ContentSafe([string]$path, [string]$content) {
    $dir = Split-Path -Parent $path
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    [System.IO.File]::WriteAllText($path, $content)
}

function Get-ContentSafe([string]$path) {
    return [System.IO.File]::ReadAllText($path)
}

function Set-Mtime([string]$path, [datetime]$t) {
    (Get-Item -LiteralPath $path).LastWriteTime = $t
}

try {
    # 初始目录
    New-Item -ItemType Directory -Force -Path $script:Win | Out-Null
    New-Item -ItemType Directory -Force -Path $script:And | Out-Null

    # 安卓侧: FarmA 存档 + 紧急存档 + 临时文件
    Set-ContentSafe (Join-Path $script:And 'FarmA_111\FarmA_111') '<SaveGame version="1.6">AAA</SaveGame>'
    Set-ContentSafe (Join-Path $script:And 'FarmA_111\SaveGameInfo') '<name>AAA</name>'
    Set-ContentSafe (Join-Path $script:And 'EMERGENCY_SAVE') 'emergency-1'
    Set-ContentSafe (Join-Path $script:And 'FarmA_111\FarmA_111_STARDEWVALLEYSAVETMP') 'junk'

    # --- 1. 首次双向同步 ---
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert-Exists (Join-Path $script:Win 'FarmA_111\FarmA_111') '1a. 首次同步: 安卓→Windows 主存档'
    Assert-Exists (Join-Path $script:Win 'FarmA_111\SaveGameInfo') '1b. 首次同步: SaveGameInfo'
    Assert-Exists (Join-Path $script:Win 'EMERGENCY_SAVE') '1c. 首次同步: EMERGENCY_SAVE'
    Assert-NotExists (Join-Path $script:Win 'FarmA_111\FarmA_111_STARDEWVALLEYSAVETMP') '1d. 忽略 SAVETMP 文件'
    Assert-Exists (Join-Path $script:Root 'StardewSaveSync-state.json') '1e. 同步记录已生成'

    # --- 2. Windows 修改 → 推送到安卓 ---
    Set-ContentSafe (Join-Path $script:Win 'FarmA_111\FarmA_111') '<SaveGame version="1.6">BBB-win</SaveGame>'
    Set-Mtime (Join-Path $script:Win 'FarmA_111\FarmA_111') (Get-Date).AddHours(1)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ((Get-ContentSafe (Join-Path $script:And 'FarmA_111\FarmA_111')) -eq '<SaveGame version="1.6">BBB-win</SaveGame>') '2. Windows 修改已推送到安卓'

    # --- 3. 安卓修改 → 拉取到 Windows ---
    Set-ContentSafe (Join-Path $script:And 'FarmA_111\SaveGameInfo') '<name>AAA-and</name>'
    Set-Mtime (Join-Path $script:And 'FarmA_111\SaveGameInfo') (Get-Date).AddHours(2)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ((Get-ContentSafe (Join-Path $script:Win 'FarmA_111\SaveGameInfo')) -eq '<name>AAA-and</name>') '3. 安卓修改已拉取到 Windows'

    # --- 4. 两端同时修改且时间明显不同: 较新一方胜出, 旧版本备份 ---
    Set-ContentSafe (Join-Path $script:Win 'FarmA_111\FarmA_111') '<SaveGame version="1.6">CCC-win-newer</SaveGame>'
    Set-Mtime (Join-Path $script:Win 'FarmA_111\FarmA_111') (Get-Date).AddHours(5)
    Set-ContentSafe (Join-Path $script:And 'FarmA_111\FarmA_111') '<SaveGame version="1.6">CCC-and-older</SaveGame>'
    Set-Mtime (Join-Path $script:And 'FarmA_111\FarmA_111') (Get-Date).AddHours(1)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ((Get-ContentSafe (Join-Path $script:And 'FarmA_111\FarmA_111')) -eq '<SaveGame version="1.6">CCC-win-newer</SaveGame>') '4a. 较新的 Windows 版本覆盖安卓端'
    Assert ((Get-ContentSafe (Join-Path $script:Win 'FarmA_111\FarmA_111')) -eq '<SaveGame version="1.6">CCC-win-newer</SaveGame>') '4b. Windows 端保持不变'
    # 注意: 不要用 $backups 作为变量名——点引用的核心脚本参数 [switch]$Backups
    # 会留下同名类型约束变量, 赋值会报"无法转换为 SwitchParameter"。
    $backupFiles = @()
    if (Test-Path -LiteralPath $script:Bak) {
        $backupFiles = @(Get-ChildItem -LiteralPath $script:Bak -Recurse -Filter 'FarmA_111' -File -ErrorAction SilentlyContinue)
    }
    Assert ($backupFiles.Count -ge 1) '4c. 覆盖前已自动备份'

    # --- 5. 删除策略 none: 安卓删除文件不传播 ---
    Remove-Item -LiteralPath (Join-Path $script:And 'FarmA_111\SaveGameInfo') -Force
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert-Exists (Join-Path $script:Win 'FarmA_111\SaveGameInfo') '5. none 策略: Windows 端文件保留'

    # --- 6. 删除策略 mirror: 传播删除 ---
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'mirror')
    Assert-NotExists (Join-Path $script:Win 'FarmA_111\SaveGameInfo') '6. mirror 策略: 删除已传播到 Windows'

    # --- 7. Windows 新增存档 → 推送到安卓 ---
    Set-ContentSafe (Join-Path $script:Win 'FarmB_222\FarmB_222') '<SaveGame version="1.6">BBB</SaveGame>'
    Set-ContentSafe (Join-Path $script:Win 'FarmB_222\SaveGameInfo') '<name>BBB</name>'
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert-Exists (Join-Path $script:And 'FarmB_222\FarmB_222') '7. Windows 新增存档已推送到安卓'

    # --- 8. 两端都改且时间接近 → 冲突, skip 策略不覆盖 ---
    Set-ContentSafe (Join-Path $script:Win 'FarmB_222\FarmB_222') '<SaveGame version="1.6">conflict-win</SaveGame>'
    Set-Mtime (Join-Path $script:Win 'FarmB_222\FarmB_222') (Get-Date).AddHours(4)
    Set-ContentSafe (Join-Path $script:And 'FarmB_222\FarmB_222') '<SaveGame version="1.6">conflict-and</SaveGame>'
    Set-Mtime (Join-Path $script:And 'FarmB_222\FarmB_222') (Get-Date).AddHours(4)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'skip', '-DeletePolicy', 'none')
    Assert ($out -match '冲突') '8a. 冲突已识别并提示'
    Assert ((Get-ContentSafe (Join-Path $script:Win 'FarmB_222\FarmB_222')) -eq '<SaveGame version="1.6">conflict-win</SaveGame>') '8b. 冲突时 Windows 端未被覆盖'
    Assert ((Get-ContentSafe (Join-Path $script:And 'FarmB_222\FarmB_222')) -eq '<SaveGame version="1.6">conflict-and</SaveGame>') '8c. 冲突时安卓端未被覆盖'

    # --- 9. -Scan 不产生任何修改 ---
    $before = Get-FileHash -Algorithm MD5 (Join-Path $script:Win 'FarmB_222\FarmB_222')
    $out = Invoke-Main @('-Scan')
    $after = Get-FileHash -Algorithm MD5 (Join-Path $script:Win 'FarmB_222\FarmB_222')
    Assert ($before.Hash -eq $after.Hash) '9. Scan 只读不修改'

    # --- 10. 解决冲突后, 再次同步报告已一致 ---
    Set-ContentSafe (Join-Path $script:And 'FarmB_222\FarmB_222') '<SaveGame version="1.6">conflict-win</SaveGame>'
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ((Get-ContentSafe (Join-Path $script:Win 'FarmB_222\FarmB_222')) -eq '<SaveGame version="1.6">conflict-win</SaveGame>') '10a. 手动统一内容后同步成功'
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ($out -match '已一致|无需同步|没有需要执行') '10b. 无变化时正常提示'

    # --- 11. 路径自动检测 ---
    $w = Find-WindowsSavesPath
    Assert ([System.IO.Path]::IsPathRooted($w)) '11a. 自动检测 Windows 存档路径'
    $adb = Find-AdbExe
    Assert (($null -eq $adb) -or ([System.IO.Path]::IsPathRooted($adb))) '11b. 自动检测 adb 程序(未安装则为空)'

    # --- 12. 画面缩放保留: 同步不互相带走对方的缩放设置 ---
    Set-ContentSafe (Join-Path $script:Win 'FarmZ_999\FarmZ_999') '<SaveGame version="1.6"><zoomLevel>1.5</zoomLevel><uiScale>1.5</uiScale><x>pc</x></SaveGame>'
    Set-ContentSafe (Join-Path $script:Win 'FarmZ_999\SaveGameInfo') '<name>ZZZ</name>'
    Set-ContentSafe (Join-Path $script:And 'FarmZ_999\FarmZ_999') '<SaveGame version="1.6"><zoomLevel>0.75</zoomLevel><uiScale>0.75</uiScale><x>and</x></SaveGame>'
    Set-ContentSafe (Join-Path $script:And 'FarmZ_999\SaveGameInfo') '<name>ZZZ</name>'
    Set-Mtime (Join-Path $script:And 'FarmZ_999\FarmZ_999') (Get-Date).AddHours(6)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    $winZ = Get-ContentSafe (Join-Path $script:Win 'FarmZ_999\FarmZ_999')
    $andZ = Get-ContentSafe (Join-Path $script:And 'FarmZ_999\FarmZ_999')
    Assert ($winZ -match '<zoomLevel>1.5</zoomLevel>' -and $winZ -match '<x>and</x>') '12a. 安卓较新: 内容已更新但电脑缩放保留'
    Assert ($andZ -match '<zoomLevel>0.75</zoomLevel>') '12b. 安卓端缩放保持原值'
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ($out -match '已一致|无需同步|没有需要执行') '12c. 缩放差异不会导致重复同步'

    # --- 13. 电脑修改后推送: 安卓端缩放仍然保留 ---
    Set-ContentSafe (Join-Path $script:Win 'FarmZ_999\FarmZ_999') '<SaveGame version="1.6"><zoomLevel>1.5</zoomLevel><uiScale>1.5</uiScale><x>pc2</x></SaveGame>'
    Set-Mtime (Join-Path $script:Win 'FarmZ_999\FarmZ_999') (Get-Date).AddHours(7)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    $andZ = Get-ContentSafe (Join-Path $script:And 'FarmZ_999\FarmZ_999')
    Assert ($andZ -match '<x>pc2</x>' -and $andZ -match '<zoomLevel>0.75</zoomLevel>') '13a. 电脑修改已推送, 安卓端缩放保持原值'
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ($out -match '已一致|无需同步|没有需要执行') '13b. 推送后状态稳定'

    Write-Host ''
    Write-Host ("测试完成: {0} 通过, {1} 失败" -f $script:Passes, $script:Fails)
    if ($script:Fails -gt 0) { exit 1 }
} finally {
    Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue
}
