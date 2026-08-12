# 星露谷物语存档同步器 - GUI 冒烟测试
# 运行: powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\gui-smoke.ps1
$ErrorActionPreference = 'Stop'
$script:GuiScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'StardewSaveSync-GUI.ps1'
$script:Root = Join-Path $env:TEMP ("StardewSyncGuiTest_" + [guid]::NewGuid().ToString('N'))
$script:Win = Join-Path $script:Root 'WinSaves'
$script:And = Join-Path $script:Root 'AndSaves'
$script:Bak = Join-Path $script:Root 'backups'
$script:Cfg = Join-Path $script:Root 'config.json'
$script:Result = Join-Path $script:Root 'result.txt'

try {
    New-Item -ItemType Directory -Force -Path $script:Win | Out-Null
    New-Item -ItemType Directory -Force -Path $script:And | Out-Null

    # 安卓侧放一个存档, 让扫描产生非空计划
    $saveDir = Join-Path $script:And 'FarmGui_111'
    New-Item -ItemType Directory -Force -Path $saveDir | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $saveDir 'FarmGui_111'), '<SaveGame>GUI</SaveGame>')
    [System.IO.File]::WriteAllText((Join-Path $saveDir 'SaveGameInfo'), '<name>GUI</name>')

    # 临时配置
    $config = @{
        windowsSavesPath = $script:Win
        androidMode      = 'folder'
        androidFolderPath = $script:And
        androidDevicePath = '/storage/emulated/0/Android/data/com.chucklefish.stardewvalley/files/Saves'
        adbPath          = ''
        backupDir        = $script:Bak
        conflictPolicy   = 'newest'
        deletePolicy     = 'none'
    }
    $config | ConvertTo-Json | Set-Content -LiteralPath $script:Cfg -Encoding UTF8

    $env:STARDEW_SYNC_GUI_SMOKE = '1'
    $env:STARDEW_SYNC_GUI_RESULT = $script:Result
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:GuiScript -ConfigPath $script:Cfg 2>&1
    $code = $LASTEXITCODE
    Remove-Item Env:\STARDEW_SYNC_GUI_SMOKE -ErrorAction SilentlyContinue
    Remove-Item Env:\STARDEW_SYNC_GUI_RESULT -ErrorAction SilentlyContinue

    if ($code -ne 0) {
        Write-Host "[FAIL] GUI 进程退出码 $code" -ForegroundColor Red
        Write-Host ($out | Out-String)
        exit 1
    }
    if (-not (Test-Path -LiteralPath $script:Result)) {
        Write-Host '[FAIL] 未生成测试结果文件' -ForegroundColor Red
        exit 1
    }
    $result = [System.IO.File]::ReadAllText($script:Result)
    if ($result -ne 'OK') {
        Write-Host "[FAIL] GUI 内部流程失败: $result" -ForegroundColor Red
        exit 1
    }
    Write-Host '[PASS] GUI 启动、保存设置、扫描对比 全部正常' -ForegroundColor Green
} finally {
    Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue
}
