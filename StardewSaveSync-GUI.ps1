#requires -Version 5.1
param([string]$ConfigPath)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$script:GUIDir = $PSScriptRoot
if (-not $script:GUIDir) { $script:GUIDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:CoreScript = Join-Path $script:GUIDir 'StardewSaveSync.ps1'

if (-not (Test-Path -LiteralPath $script:CoreScript)) {
    [System.Windows.Forms.MessageBox]::Show("找不到核心程序: $script:CoreScript", '错误',
        [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    exit 1
}

# 点引用核心(带 -Force: 所有确认由界面层负责)
if ($ConfigPath) {
    . $script:CoreScript -Force -ConfigPath $ConfigPath
} else {
    . $script:CoreScript -Force
}
$script:GuiMode = $true

# 全局异常保护: 界面内任何未处理错误只显示友好的中文提示, 不再弹出 .NET JIT 调试对话框
[System.Windows.Forms.Application]::SetUnhandledExceptionMode(
    [System.Windows.Forms.UnhandledExceptionMode]::CatchException) | Out-Null
[System.Windows.Forms.Application]::add_ThreadException({
    param($sender, $e)
    try {
        Write-SyncMsg 'err' "程序发生错误: $($e.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show(
            "程序发生错误:`r`n$($e.Exception.Message)`r`n`r`n存档与备份不受影响, 可以继续操作。",
            '星露谷物语存档同步器', [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    } catch { }
})
[AppDomain]::CurrentDomain.add_UnhandledException({
    param($sender, $e)
    try {
        [System.Windows.Forms.MessageBox]::Show(
            "程序发生未处理错误:`r`n$($e.Exception.Object.Message)",
            '星露谷物语存档同步器', [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    } catch { }
})

# ---------------------------------------------------------------
# 控件辅助
# ---------------------------------------------------------------
$script:Form = New-Object System.Windows.Forms.Form
$script:Form.Text = '星露谷物语 存档同步器'
$script:Form.Size = New-Object System.Drawing.Size(760, 620)
$script:Form.StartPosition = 'CenterScreen'
$script:Form.MinimumSize = $script:Form.Size

$font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)

function Add-Label([string]$text, [int]$x, [int]$y, [int]$w, [System.Windows.Forms.Control]$parent) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text
    $l.Location = New-Object System.Drawing.Point($x, $y)
    $l.Size = New-Object System.Drawing.Size($w, 22)
    $l.Font = $font
    $parent.Controls.Add($l)
    return $l
}

function Add-TextBox([int]$x, [int]$y, [int]$w, [string]$value, [System.Windows.Forms.Control]$parent) {
    $t = New-Object System.Windows.Forms.TextBox
    $t.Location = New-Object System.Drawing.Point($x, $y)
    $t.Size = New-Object System.Drawing.Size($w, 24)
    $t.Font = $font
    $t.Text = $value
    $parent.Controls.Add($t)
    return $t
}

function Add-ComboBox([int]$x, [int]$y, [int]$w, [string[]]$items, [System.Windows.Forms.Control]$parent) {
    $c = New-Object System.Windows.Forms.ComboBox
    $c.Location = New-Object System.Drawing.Point($x, $y)
    $c.Size = New-Object System.Drawing.Size($w, 24)
    $c.DropDownStyle = 'DropDownList'
    $c.Font = $font
    foreach ($it in $items) { [void]$c.Items.Add($it) }
    $parent.Controls.Add($c)
    return $c
}

function Add-Button([string]$text, [int]$x, [int]$y, [int]$w, [scriptblock]$action) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text
    $b.Location = New-Object System.Drawing.Point($x, $y)
    $b.Size = New-Object System.Drawing.Size($w, 34)
    $b.Font = $font
    $b.Add_Click($action)
    $script:Form.Controls.Add($b)
    return $b
}

function New-GroupBox([string]$text, [int]$x, [int]$y, [int]$w, [int]$h) {
    $g = New-Object System.Windows.Forms.GroupBox
    $g.Text = $text
    $g.Location = New-Object System.Drawing.Point($x, $y)
    $g.Size = New-Object System.Drawing.Size($w, $h)
    $g.Font = $font
    $script:Form.Controls.Add($g)
    return $g
}

$cfg = Get-StdConfig

# ---------- 1. 连接方式 ----------
$groupConn = New-GroupBox '1. 手机怎么连' 10 10 700 100
$script:radioAdb = New-Object System.Windows.Forms.RadioButton
$script:radioAdb.Text = '数据线直连手机 (需要开启 USB 调试)'
$script:radioAdb.Location = New-Object System.Drawing.Point(20, 30)
$script:radioAdb.Size = New-Object System.Drawing.Size(290, 24)
$script:radioAdb.Font = $font
$groupConn.Controls.Add($script:radioAdb)
$script:radioFolder = New-Object System.Windows.Forms.RadioButton
$script:radioFolder.Text = '文件夹中转 (网盘 / USB 拷贝, 不用 adb)'
$script:radioFolder.Location = New-Object System.Drawing.Point(320, 30)
$script:radioFolder.Size = New-Object System.Drawing.Size(360, 24)
$script:radioFolder.Font = $font
$groupConn.Controls.Add($script:radioFolder)
if ($cfg.androidMode -eq 'adb') { $script:radioAdb.Checked = $true } else { $script:radioFolder.Checked = $true }
$script:modeHint = Add-Label '' 20 62 660 32 $groupConn
$script:modeHint.ForeColor = [System.Drawing.Color]::Gray

# ---------- 2. 存档位置 ----------
$groupPath = New-GroupBox '2. 存档位置' 10 118 700 130
$null = Add-Label '电脑上的存档:' 12 30 92 $groupPath
$script:txtWin = Add-TextBox 110 28 480 $cfg.windowsSavesPath $groupPath
$script:btnWin = Add-Button '选目录' 600 27 86 { Browse-WindowsPath } 
$script:btnWin.Parent = $groupPath
$script:lblMobile = Add-Label '手机存档:' 12 66 92 $groupPath
$script:txtMobile = Add-TextBox 110 64 480 $(if ($cfg.androidMode -eq 'adb') { $cfg.androidDevicePath } else { $cfg.androidFolderPath }) $groupPath
$script:btnMobile = Add-Button '选目录' 600 63 86 { Browse-AndroidPath }
$script:btnMobile.Parent = $groupPath
$null = Add-Label 'adb 程序(可选):' 12 102 92 $groupPath
$script:txtAdb = Add-TextBox 110 100 480 $cfg.adbPath $groupPath
$script:btnAdb = Add-Button '选文件' 600 99 86 { Browse-AdbExe }
$script:btnAdb.Parent = $groupPath

# ---------- 3. 出问题时 ----------
$groupPolicy = New-GroupBox '3. 两边都改过时' 10 256 700 62
$null = Add-Label '存档冲突:' 12 26 70 $groupPolicy
$script:comboConflict = Add-ComboBox 90 24 240 @('自动保留较新的(推荐)','每次问我','两边都不动') $groupPolicy
$null = Add-Label '删除:' 360 26 50 $groupPolicy
$script:comboDelete = Add-ComboBox 410 24 230 @('不自动删除(推荐)','两边保持一致') $groupPolicy

# 下拉框当前值
switch ($cfg.conflictPolicy) {
    'ask' { $script:comboConflict.SelectedIndex = 1 }
    'skip' { $script:comboConflict.SelectedIndex = 2 }
    default { $script:comboConflict.SelectedIndex = 0 }
}
if ($cfg.deletePolicy -eq 'mirror') { $script:comboDelete.SelectedIndex = 1 } else { $script:comboDelete.SelectedIndex = 0 }

# ---------- 4. 游戏设置迁移 ----------
# 星露谷把音量/缩放/全屏/按键等设置写进了主存档 XML, 同步时会连同存档一起搬走。
$groupZoom = New-GroupBox '4. 游戏设置 (音量 / 缩放 / 按键)' 10 326 700 54
$null = Add-Label '设置迁移:' 12 26 62 $groupZoom
$script:comboZoom = Add-ComboBox 78 24 604 @('不迁移 · 两端各自保留自己的设置(推荐)','不迁移 · 两端都用电脑端的设置','不迁移 · 两端都用手机端的设置','迁移 · 设置随存档一起走') $groupZoom
switch (Get-SettingsPolicy $cfg) {
    'pc' { $script:comboZoom.SelectedIndex = 1 }
    'android' { $script:comboZoom.SelectedIndex = 2 }
    'none' { $script:comboZoom.SelectedIndex = 3 }
    default { $script:comboZoom.SelectedIndex = 0 }
}

# ---------- 主按钮 ----------
$script:btnSync = Add-Button '双向同步' 10 392 180 { Invoke-GuiSync 'both' }
$script:btnScan = Add-Button '先看看要同步什么' 200 392 190 { Invoke-GuiScan }
$script:btnMore = Add-Button '更多操作' 400 392 120 { Show-MoreMenu }

# 更多操作菜单
$script:moreMenu = New-Object System.Windows.Forms.ContextMenuStrip
$miPull = New-Object System.Windows.Forms.ToolStripMenuItem('只把手机存档拉回电脑')
$miPull.Add_Click({ Invoke-GuiSync 'pull' })
$miPush = New-Object System.Windows.Forms.ToolStripMenuItem('只把电脑存档推到手机')
$miPush.Add_Click({ Invoke-GuiSync 'push' })
$miCheck = New-Object System.Windows.Forms.ToolStripMenuItem('检查手机连接')
$miCheck.Add_Click({ Invoke-GuiAdbCheck })
$miOpen = New-Object System.Windows.Forms.ToolStripMenuItem('打开电脑存档目录')
$miOpen.Add_Click({ Open-WindowsSaves })
$miBak = New-Object System.Windows.Forms.ToolStripMenuItem('查看备份')
$miBak.Add_Click({ Show-Backups })
$miBakDir = New-Object System.Windows.Forms.ToolStripMenuItem('修改备份目录…')
$miBakDir.Add_Click({ Change-BackupDir })
$script:moreMenu.Items.Add($miPull) | Out-Null
$script:moreMenu.Items.Add($miPush) | Out-Null
$script:moreMenu.Items.Add($miCheck) | Out-Null
$script:moreMenu.Items.Add($miOpen) | Out-Null
$script:moreMenu.Items.Add($miBak) | Out-Null
$script:moreMenu.Items.Add($miBakDir) | Out-Null

# ---------- 日志 ----------
$script:logBox = New-Object System.Windows.Forms.RichTextBox
$script:logBox.Location = New-Object System.Drawing.Point(10, 448)
$script:logBox.Size = New-Object System.Drawing.Size(725, 125)
$script:logBox.ReadOnly = $true
$script:logBox.BackColor = [System.Drawing.Color]::FromArgb(20, 24, 31)
$script:logBox.ForeColor = [System.Drawing.Color]::WhiteSmoke
$script:logBox.Font = New-Object System.Drawing.Font('Consolas', 9)
$script:logBox.BorderStyle = 'FixedSingle'
$script:Form.Controls.Add($script:logBox)

# 状态栏
$script:statusBar = New-Object System.Windows.Forms.StatusStrip
$script:statusLabel = New-Object System.Windows.Forms.ToolStripStatusLabel
$script:statusLabel.Text = '就绪'
$script:statusBar.Items.Add($script:statusLabel) | Out-Null
$script:Form.Controls.Add($script:statusBar)

# ---------------------------------------------------------------
# 逻辑
# ---------------------------------------------------------------
$script:GuiLog = {
    param([string]$level, [string]$msg)
    $color = switch ($level) {
        'info' { [System.Drawing.Color]::Cyan }
        'ok'   { [System.Drawing.Color]::LightGreen }
        'warn' { [System.Drawing.Color]::Yellow }
        'err'  { [System.Drawing.Color]::Salmon }
        default { [System.Drawing.Color]::WhiteSmoke }
    }
    $script:logBox.SelectionStart = $script:logBox.TextLength
    $script:logBox.SelectionLength = 0
    $script:logBox.SelectionColor = $color
    $script:logBox.AppendText($msg + "`r`n")
    $script:logBox.SelectionStart = $script:logBox.TextLength
    $script:logBox.ScrollToCaret()
    [System.Windows.Forms.Application]::DoEvents()
}

function Update-ModeUi {
    $isAdb = $script:radioAdb.Checked
    if ($isAdb) {
        $script:lblMobile.Text = '手机内的存档路径:'
        $script:modeHint.Text = '手机开启 USB 调试并连接后即可同步; 手机内路径保持默认就行。'
    } else {
        $script:lblMobile.Text = '手机存档镜像文件夹:'
        $script:modeHint.Text = '把手机 Saves 文件夹通过网盘/USB 拷贝到这个目录, 程序再和电脑存档双向同步。'
    }
    $script:txtMobile.Enabled = $true
    $script:btnMobile.Enabled = -not $isAdb
    $script:txtAdb.Enabled = $isAdb
    $script:btnAdb.Enabled = $isAdb
}
$script:radioAdb.Add_CheckedChanged({ Update-ModeUi })
$script:radioFolder.Add_CheckedChanged({ Update-ModeUi })

function Save-GuiSettings {
    try {
        $cfg = Get-StdConfig
        $cfg.androidMode = if ($script:radioAdb.Checked) { 'adb' } else { 'folder' }
        if ($cfg.androidMode -eq 'adb') {
            $cfg.androidDevicePath = $script:txtMobile.Text.Trim()
        } else {
            $cfg.androidFolderPath = $script:txtMobile.Text.Trim()
        }
        $cfg.adbPath = $script:txtAdb.Text.Trim()
        $cfg.windowsSavesPath = $script:txtWin.Text.Trim()
        $cfg.conflictPolicy = switch ($script:comboConflict.SelectedIndex) {
            1 { 'ask' }
            2 { 'skip' }
            default { 'newest' }
        }
        $cfg.deletePolicy = if ($script:comboDelete.SelectedIndex -eq 1) { 'mirror' } else { 'none' }
        $cfg.settingsPolicy = switch ($script:comboZoom.SelectedIndex) {
            1 { 'pc' }
            2 { 'android' }
            3 { 'none' }
            default { 'both' }
        }
        Save-StdConfig
        $script:statusLabel.Text = '设置已保存'
    } catch {
        $script:statusLabel.Text = '保存失败'
        Write-SyncMsg 'err' "保存设置失败: $($_.Exception.Message)"
    }
}

function Invoke-GuiScan {
    $script:btnScan.Enabled = $false
    try {
        Save-GuiSettings
        $script:statusLabel.Text = '正在扫描...'
        $cfg = Get-StdConfig
        $ctx = New-SyncContext $cfg
        Show-Plan $ctx.plan
        Sync-AndroidPathDisplay
        $script:statusLabel.Text = '扫描完成'
    } catch {
        Write-SyncMsg 'err' "扫描失败: $($_.Exception.Message)"
        $script:statusLabel.Text = '扫描失败'
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '错误',
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    } finally {
        $script:btnScan.Enabled = $true
    }
}

function Invoke-GuiSync([string]$scope) {
    $script:btnSync.Enabled = $false
    try {
        Save-GuiSettings
        $running = @(Test-GameRunning)
        if ($running.Count -gt 0) {
            $r = [System.Windows.Forms.MessageBox]::Show(
                '检测到星露谷物语正在运行。继续同步可能损坏正在写入的存档。确定继续吗?', '警告',
                [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
            if ($r -ne [System.Windows.Forms.DialogResult]::Yes) {
                $script:statusLabel.Text = '已取消'
                return
            }
        }
        $script:statusLabel.Text = '正在同步...'
        Invoke-StdSync $scope $false
        Sync-AndroidPathDisplay
        $script:statusLabel.Text = '同步完成'
    } catch {
        Write-SyncMsg 'err' "同步失败: $($_.Exception.Message)"
        $script:statusLabel.Text = '同步失败'
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '错误',
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    } finally {
        $script:btnSync.Enabled = $true
    }
}

function Show-MoreMenu {
    $script:moreMenu.Show($script:btnMore, 0, $script:btnMore.Height)
}

function Invoke-GuiAdbCheck {
    $cfg = Get-StdConfig
    if ($cfg.androidMode -ne 'adb') {
        Write-Warn '当前是文件夹中转模式。请先选择「数据线直连手机」, 再检查连接。'
        return
    }
    Show-AdbDiagnostics
    try {
        $dir = Resolve-AdbSavesDir $cfg
        Sync-AndroidPathDisplay
        Write-Ok "已自动检测到手机存档路径: $dir"
    } catch {
        Write-Err "未能定位手机存档路径: $($_.Exception.Message)"
    }
}

function Sync-AndroidPathDisplay {
    if ($script:ResolvedRemoteSavesDir) {
        $cfg = Get-StdConfig
        $cfg.androidDevicePath = $script:ResolvedRemoteSavesDir
        $script:txtMobile.Text = $script:ResolvedRemoteSavesDir
    }
}

function Open-WindowsSaves {
    $cfg = Get-StdConfig
    if (-not (Test-Path -LiteralPath $cfg.windowsSavesPath)) {
        New-Item -ItemType Directory -Force -Path $cfg.windowsSavesPath | Out-Null
    }
    Start-Process explorer.exe -ArgumentList $cfg.windowsSavesPath
}

function Change-BackupDir {
    $cfg = Get-StdConfig
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    $d.Description = '选择备份目录'
    if ($cfg.backupDir -and (Test-Path -LiteralPath $cfg.backupDir)) { $d.SelectedPath = $cfg.backupDir }
    $d.ShowNewFolderButton = $true
    if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $cfg.backupDir = $d.SelectedPath
        Save-StdConfig
        Write-Ok "备份目录已改为: $($cfg.backupDir)"
    }
}

function Pick-Folder([string]$current, [string]$description) {
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    $d.Description = $description
    if ($current -and (Test-Path -LiteralPath $current)) { $d.SelectedPath = $current }
    $d.ShowNewFolderButton = $true
    if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { return $d.SelectedPath }
    return $null
}

function Browse-WindowsPath {
    $p = Pick-Folder $script:txtWin.Text '选择电脑上的存档目录(默认 %appdata%\StardewValley\Saves)'
    if ($p) { $script:txtWin.Text = $p }
}

function Browse-AndroidPath {
    $p = Pick-Folder $script:txtMobile.Text '选择手机存档镜像文件夹(网盘同步/USB 拷贝)'
    if ($p) { $script:txtMobile.Text = $p }
}

function Browse-AdbExe {
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Title = '选择 adb.exe'
    $d.Filter = 'adb 程序|adb.exe'
    if ($script:txtAdb.Text -and (Test-Path -LiteralPath $script:txtAdb.Text)) {
        $d.InitialDirectory = Split-Path -Parent $script:txtAdb.Text
    }
    if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:txtAdb.Text = $d.FileName
    }
}

# 初始显示
Update-ModeUi
Write-SyncMsg 'info' '欢迎使用 星露谷物语 存档同步器'
Write-SyncMsg 'info' '使用方法: 选连接方式 → 确认存档位置 → 点「双向同步」。'
Write-SyncMsg 'info' ("电脑存档(已自动检测): {0}" -f $cfg.windowsSavesPath)
Write-SyncMsg 'info' ("手机连接: {0}" -f $(if ($cfg.androidMode -eq 'adb') { '数据线直连' } else { '文件夹中转' }))
if (-not (Test-Path -LiteralPath $cfg.windowsSavesPath)) {
    Write-Warn '电脑存档目录目前不存在: 请先在电脑上玩一次星露谷再同步, 或点「选目录」手动指定。'
}
if ($cfg.androidMode -eq 'adb' -and $cfg.adbPath) {
    Write-SyncMsg 'info' ("adb 程序(已自动检测): {0}" -f $cfg.adbPath)
}

# 自动化冒烟测试钩子(仅当设置了环境变量时启用, 正常使用不会触发)
if ($env:STARDEW_SYNC_GUI_SMOKE -eq '1') {
    $script:Form.Add_Shown({
        $resultFile = $env:STARDEW_SYNC_GUI_RESULT
        try {
            Save-GuiSettings
            Invoke-GuiScan
            if ($env:STARDEW_SYNC_GUI_SHOT) {
                $bmp = New-Object System.Drawing.Bitmap($script:Form.Width, $script:Form.Height)
                $script:Form.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $script:Form.Width, $script:Form.Height)))
                $bmp.Save($env:STARDEW_SYNC_GUI_SHOT)
                $bmp.Dispose()
            }
            if ($resultFile) { [System.IO.File]::WriteAllText($resultFile, 'OK') }
        } catch {
            if ($resultFile) {
                [System.IO.File]::WriteAllText($resultFile, "FAIL: $($_.Exception.Message)")
            }
        } finally {
            $script:Form.Close()
        }
    })
}

[void]$script:Form.ShowDialog()
