# 星露谷物语存档同步器 - 功能测试 (folder 模式)
# 运行: powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
$ErrorActionPreference = 'Stop'
$script:MainScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'StardewSaveSync.ps1'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'StardewSaveSync.ps1')
$script:Root = Join-Path $env:TEMP ("StardewSyncTest_" + [guid]::NewGuid().ToString('N'))
# 用「游戏目录/Saves」这种真实层级, 两端才能各有一份全局设置文件 default_options
# (它就躺在存档目录的上一级, 和 Windows 上 %appdata%\StardewValley\ 的结构一致)
$script:Win = Join-Path $script:Root 'pc\StardewValley\Saves'
$script:And = Join-Path $script:Root 'phone\files\Saves'
$script:WinDefault = Join-Path $script:Root 'pc\StardewValley\default_options'
$script:AndDefault = Join-Path $script:Root 'phone\files\default_options'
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

# 造一个"像真存档"的 XML: 根级 <musicVolume>/<soundVolume> + 末尾 <options> 区块,
# 这正是一同步就会把设置带走的地方。
function New-SaveXml([string]$payload, [string]$music, [string]$sound, [string]$zoom) {
    return '<SaveGame version="1.6">' +
           '<musicVolume>' + $music + '</musicVolume>' +
           '<soundVolume>' + $sound + '</soundVolume>' +
           '<payload>' + $payload + '</payload>' +
           '<options><musicVolumeLevel>' + $music + '</musicVolumeLevel>' +
           '<soundVolumeLevel>' + $sound + '</soundVolumeLevel>' +
           '<zoomLevel>' + $zoom + '</zoomLevel><uiScale>' + $zoom + '</uiScale>' +
           '<fullscreen>false</fullscreen><actionButton>None</actionButton></options>' +
           '<splitscreenOptions /></SaveGame>'
}

function Get-Setting([string]$text, [string]$tag) {
    $m = [regex]::Match($text, '<' + $tag + '>([^<]*)</' + $tag + '>')
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

# 游戏的全局设置文件 default_options: 根元素是 <Options>, 字段与存档 <options> 一致
function New-DefaultOptions([string]$music, [string]$sound, [string]$zoom) {
    return '<?xml version="1.0" encoding="utf-8"?><Options xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">' +
           '<autoRun>true</autoRun><musicVolumeLevel>' + $music + '</musicVolumeLevel>' +
           '<soundVolumeLevel>' + $sound + '</soundVolumeLevel>' +
           '<zoomLevel>' + $zoom + '</zoomLevel><uiScale>' + $zoom + '</uiScale>' +
           '<fullscreen>false</fullscreen><actionButton>None</actionButton></Options>'
}

try {
    # 初始目录
    New-Item -ItemType Directory -Force -Path $script:Win | Out-Null
    New-Item -ItemType Directory -Force -Path $script:And | Out-Null
    # 两端各自的全局设置(音量/缩放), 用来验证"新存档不沿用另一端的设置"
    Set-ContentSafe $script:WinDefault (New-DefaultOptions '0.55' '0.66' '1.55')
    Set-ContentSafe $script:AndDefault (New-DefaultOptions '0.11' '0.22' '1.11')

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

    # --- 12. 默认策略 both: 安卓较新时内容更新, 电脑端设置(音量/缩放)不被带走 ---
    $winMain = Join-Path $script:Win 'FarmZ_999\FarmZ_999'
    $andMain = Join-Path $script:And 'FarmZ_999\FarmZ_999'
    Set-ContentSafe $winMain (New-SaveXml 'pc' '0.30' '0.80' '1.5')
    Set-ContentSafe (Join-Path $script:Win 'FarmZ_999\SaveGameInfo') '<name>ZZZ</name>'
    Set-ContentSafe $andMain (New-SaveXml 'and' '0.90' '0.20' '0.75')
    Set-ContentSafe (Join-Path $script:And 'FarmZ_999\SaveGameInfo') '<name>ZZZ</name>'
    Set-Mtime $andMain (Get-Date).AddHours(6)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    $winZ = Get-ContentSafe $winMain
    $andZ = Get-ContentSafe $andMain
    Assert ($winZ -match '<payload>and</payload>') '12a. 安卓较新: 电脑端内容已更新'
    Assert ((Get-Setting $winZ 'musicVolume') -eq '0.30') '12b. 电脑端音乐音量保留'
    Assert ((Get-Setting $winZ 'soundVolume') -eq '0.80') '12c. 电脑端音效音量保留'
    Assert ((Get-Setting $winZ 'zoomLevel') -eq '1.5') '12d. 电脑端画面缩放保留'
    Assert ((Get-Setting $andZ 'musicVolume') -eq '0.90') '12e. 安卓端设置未被改动'
    Assert ($winZ -match '<splitscreenOptions />') '12f. 存档其余结构保持完整'
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ($out -match '已一致|无需同步|没有需要执行') '12g. 只有设置不同不会被反复同步'

    # --- 13. 电脑修改后推送: 安卓端设置仍然保留 ---
    Set-ContentSafe $winMain (New-SaveXml 'pc2' '0.30' '0.80' '1.5')
    Set-Mtime $winMain (Get-Date).AddHours(7)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    $andZ = Get-ContentSafe $andMain
    Assert ($andZ -match '<payload>pc2</payload>') '13a. 电脑修改已推送到安卓'
    Assert ((Get-Setting $andZ 'musicVolume') -eq '0.90') '13b. 安卓端音乐音量保留'
    Assert ((Get-Setting $andZ 'zoomLevel') -eq '0.75') '13c. 安卓端画面缩放保留'
    Assert ((Get-Setting $andZ 'soundVolume') -eq '0.20') '13d. 安卓端音效音量保留'
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ($out -match '已一致|无需同步|没有需要执行') '13e. 推送后状态稳定'

    # --- 14. 策略 none: 迁移设置, 设置随存档一起走 ---
    Set-ContentSafe $winMain (New-SaveXml 'pc3' '0.30' '0.80' '1.5')
    Set-ContentSafe $andMain (New-SaveXml 'and3' '0.90' '0.20' '0.75')
    Set-Mtime $andMain (Get-Date).AddHours(8)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none', '-SettingsPolicy', 'none')
    $winZ = Get-ContentSafe $winMain
    Assert ($winZ -match '<payload>and3</payload>') '14a. none 策略: 内容已同步'
    Assert ((Get-Setting $winZ 'musicVolume') -eq '0.90') '14b. none 策略: 音乐音量已随存档迁移过来'
    Assert ((Get-Setting $winZ 'zoomLevel') -eq '0.75') '14c. none 策略: 画面缩放已随存档迁移过来'
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none', '-SettingsPolicy', 'none')
    Assert ($out -match '已一致|无需同步|没有需要执行') '14d. none 策略下两端完全一致'

    # --- 15. 策略 pc: 两端统一用电脑端的设置 ---
    Set-ContentSafe $winMain (New-SaveXml 'pc4' '0.30' '0.80' '1.5')
    Set-ContentSafe $andMain (New-SaveXml 'and4' '0.90' '0.20' '0.75')
    Set-Mtime $winMain (Get-Date).AddHours(9)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none', '-SettingsPolicy', 'pc')
    $andZ = Get-ContentSafe $andMain
    Assert ($andZ -match '<payload>pc4</payload>') '15a. pc 策略: 内容已推送到安卓'
    Assert ((Get-Setting $andZ 'musicVolume') -eq '0.30') '15b. pc 策略: 安卓端改用电脑端音量'
    Assert ((Get-Setting $andZ 'zoomLevel') -eq '1.5') '15c. pc 策略: 安卓端改用电脑端缩放'
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none', '-SettingsPolicy', 'pc')
    Assert ($out -match '已一致|无需同步|没有需要执行') '15d. pc 策略下状态稳定'

    # --- 16. 策略 android: 两端统一用手机端的设置 ---
    Set-ContentSafe $winMain (New-SaveXml 'pc5' '0.30' '0.80' '1.5')
    Set-ContentSafe $andMain (New-SaveXml 'and6' '0.90' '0.20' '0.75')
    Set-Mtime $winMain (Get-Date).AddHours(10)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none', '-SettingsPolicy', 'android')
    $andZ = Get-ContentSafe $andMain
    Assert ($andZ -match '<payload>pc5</payload>') '16a. android 策略: 内容已推送到安卓'
    Assert ((Get-Setting $andZ 'musicVolume') -eq '0.90') '16b. android 策略: 手机端音量未被动'
    Assert ((Get-Setting $andZ 'zoomLevel') -eq '0.75') '16c. android 策略: 手机端缩放未被动'

    # --- 17. 不含设置区段的存档仍能正常同步(回归) ---
    $winPlain = Join-Path $script:Win 'FarmY_888\FarmY_888'
    $andPlain = Join-Path $script:And 'FarmY_888\FarmY_888'
    Set-ContentSafe $winPlain '<SaveGame version="1.6">plain-win</SaveGame>'
    Set-ContentSafe $andPlain '<SaveGame version="1.6">plain-and</SaveGame>'
    Set-Mtime $winPlain (Get-Date).AddHours(11)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ((Get-ContentSafe $andPlain) -eq '<SaveGame version="1.6">plain-win</SaveGame>') '17. 无设置区段的存档照常同步'

    # --- 18. 设置区段有歧义(出现两处 <options>)时不做改写, 只做普通覆盖 ---
    $winOdd = Join-Path $script:Win 'FarmX_777\FarmX_777'
    $andOdd = Join-Path $script:And 'FarmX_777\FarmX_777'
    Set-ContentSafe $winOdd '<SaveGame><options><a>1</a></options><options><a>2</a></options>win</SaveGame>'
    Set-ContentSafe $andOdd '<SaveGame><options><a>3</a></options><options><a>4</a></options>and</SaveGame>'
    Set-Mtime $winOdd (Get-Date).AddHours(12)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ((Get-ContentSafe $andOdd) -eq '<SaveGame><options><a>1</a></options><options><a>2</a></options>win</SaveGame>') '18. 结构异常的存档按普通文件整体覆盖, 不改写设置'

    # --- 19. SaveGameInfo 不参与设置处理 ---
    Set-ContentSafe (Join-Path $script:And 'FarmZ_999\SaveGameInfo') '<name>ZZZ-and-edited</name>'
    Set-Mtime (Join-Path $script:And 'FarmZ_999\SaveGameInfo') (Get-Date).AddHours(13)
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ((Get-ContentSafe (Join-Path $script:Win 'FarmZ_999\SaveGameInfo')) -eq '<name>ZZZ-and-edited</name>') '19. SaveGameInfo 正常同步且不受设置逻辑影响'

    # --- 20. 新存档首次推到安卓: 不沿用电脑端设置, 用安卓端自己的全局设置 ---
    $winNew = Join-Path $script:Win 'FarmN_555\FarmN_555'
    $andNew = Join-Path $script:And 'FarmN_555\FarmN_555'
    Set-ContentSafe $winNew (New-SaveXml 'newpc' '0.99' '0.98' '1.99')
    Set-ContentSafe (Join-Path $script:Win 'FarmN_555\SaveGameInfo') '<name>NNN</name>'
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert (Test-Path -LiteralPath $andNew) '20a. 新存档已推送到安卓'
    $andN = Get-ContentSafe $andNew
    Assert ($andN -match '<payload>newpc</payload>') '20b. 存档内容已同步过去'
    Assert ((Get-Setting $andN 'musicVolume') -eq '0.11') '20c. 首次同步不沿用电脑端音量, 用安卓端全局设置'
    Assert ((Get-Setting $andN 'soundVolume') -eq '0.22') '20d. 首次同步音效音量用安卓端全局设置'
    Assert ((Get-Setting $andN 'zoomLevel') -eq '1.11') '20e. 首次同步缩放用安卓端全局设置'

    # --- 21. 新存档首次拉到电脑: 不沿用安卓端设置, 用电脑端自己的全局设置 ---
    $winNew2 = Join-Path $script:Win 'FarmP_777\FarmP_777'
    $andNew2 = Join-Path $script:And 'FarmP_777\FarmP_777'
    Set-ContentSafe $andNew2 (New-SaveXml 'newand' '0.33' '0.44' '0.44')
    Set-ContentSafe (Join-Path $script:And 'FarmP_777\SaveGameInfo') '<name>PPP</name>'
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert (Test-Path -LiteralPath $winNew2) '21a. 新存档已拉取到电脑'
    $winN2 = Get-ContentSafe $winNew2
    Assert ($winN2 -match '<payload>newand</payload>') '21b. 存档内容已同步过来'
    Assert ((Get-Setting $winN2 'musicVolume') -eq '0.55') '21c. 首次同步不沿用安卓端音量, 用电脑端全局设置'
    Assert ((Get-Setting $winN2 'zoomLevel') -eq '1.55') '21d. 首次同步缩放用电脑端全局设置'
    Assert ((Get-Setting (Get-ContentSafe $andNew2) 'musicVolume') -eq '0.33') '21e. 安卓端原设置未被改动'
    $out = Invoke-Main @('-Sync', '-Force', '-ConflictPolicy', 'newest', '-DeletePolicy', 'none')
    Assert ($out -match '已一致|无需同步|没有需要执行') '21f. 新存档同步后状态稳定'

    # --- 22. 全局设置文件的解析 ---
    $dSlots = Get-DefaultOptionsSlots $script:WinDefault
    Assert (@($dSlots | Where-Object { $_.Tag -eq 'options' }).Count -eq 1) '22a. 解析出 options 区块'
    Assert (($dSlots | Where-Object { $_.Tag -eq 'options' }).Text -match '<zoomLevel>1.55</zoomLevel>') '22b. options 区块内容正确'
    $mv = @($dSlots | Where-Object { $_.Tag -eq 'musicVolume' })[0]
    Assert ($mv.Text -eq '<musicVolume>0.55</musicVolume>') '22c. musicVolumeLevel 正确映射为根级 musicVolume'
    $sv = @($dSlots | Where-Object { $_.Tag -eq 'soundVolume' })[0]
    Assert ($sv.Text -eq '<soundVolume>0.66</soundVolume>') '22d. soundVolumeLevel 正确映射为根级 soundVolume'
    Assert ($null -eq (Get-DefaultOptionsSlots (Join-Path $script:Root '不存在的文件'))) '22e. 文件不存在时返回空'

    # --- 23. 拿不到全局设置时, 回退用该端已有存档的设置 ---
    $probe = Join-Path $script:Root 'probe.txt'
    Set-ContentSafe $probe (New-SaveXml 'probe' '0.77' '0.88' '0.99')
    $fakeState = @{ saves = @{ 'Probe_1' = @{ 'Probe_1' = [pscustomobject]@{ Length = 0; MtimeUtc = (Get-Date).ToUniversalTime(); Md5 = $null; LocalPath = $probe } } } }
    $fallback = Get-SettingsFromExistingSave $fakeState
    Assert ($null -ne $fallback) '23a. 能从已有存档取到设置'
    Assert ((@($fallback | Where-Object { $_.Tag -eq 'options' })[0].Text) -match '<zoomLevel>0.99</zoomLevel>') '23b. 取到的是该端已有存档的设置'
    Assert ($null -eq (Get-SettingsFromExistingSave @{ saves = @{} })) '23c. 该端没有存档时返回空'

    Write-Host ''
    Write-Host ("测试完成: {0} 通过, {1} 失败" -f $script:Passes, $script:Fails)
    if ($script:Fails -gt 0) { exit 1 }
} finally {
    Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue
}
