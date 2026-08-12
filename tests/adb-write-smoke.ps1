#requires -Version 5.1
# 可选测试: adb 写入冒烟测试(需要手机已通过 USB 调试授权并连接)
# 运行: powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\adb-write-smoke.ps1
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'StardewSaveSync.ps1')

$remote = '/sdcard/Android/data/com.chucklefish.stardewvalley/files/Saves/.syncwritetest'
$local = Join-Path $env:TEMP 'syncwritetest.txt'
try {
    Set-Content -LiteralPath $local -Value 'sync-write-test'
    Invoke-AdbPushFile $local $remote
    $items = @(Get-AdbLsItems '/sdcard/Android/data/com.chucklefish.stardewvalley/files/Saves')
    $found = @($items | Where-Object { $_.Name -eq '.syncwritetest' })
    if ($found.Count -ne 1) {
        Write-Host '[FAIL] pushed file not found on device' -ForegroundColor Red
        exit 1
    }
    # 拉回来并比对内容
    $pulled = Join-Path $env:TEMP 'syncwritetest.pulled.txt'
    Invoke-AdbPullFile $remote $pulled
    $orig = [System.IO.File]::ReadAllText($local)
    $back = [System.IO.File]::ReadAllText($pulled)
    if ($orig -ne $back) {
        Write-Host '[FAIL] pulled content mismatch' -ForegroundColor Red
        exit 1
    }
    Remove-Item -LiteralPath $pulled -Force
    Invoke-AdbRm $remote
    $items2 = @(Get-AdbLsItems '/sdcard/Android/data/com.chucklefish.stardewvalley/files/Saves')
    $left = @($items2 | Where-Object { $_.Name -eq '.syncwritetest' })
    if ($left.Count -ne 0) {
        Write-Host '[FAIL] cleanup failed' -ForegroundColor Red
        exit 1
    }
    Write-Host '[PASS] adb 写入+拉取(推送、拉回、比对、删除) 全部正常' -ForegroundColor Green
} finally {
    Remove-Item -LiteralPath $local -Force -ErrorAction SilentlyContinue
}
