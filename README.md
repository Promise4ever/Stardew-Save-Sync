# 星露谷物语 存档同步器（Windows ⇄ Android）

根据 [中文星露谷 Wiki《存档》页面](https://zh.stardewvalleywiki.com/%E5%AD%98%E6%A1%A3) 描述的存档位置与格式制作，用于在 Windows 电脑与安卓手机之间**双向同步**星露谷物语存档。

> 🤖 **本项目 100% 由 Vibe Coding（AI 氛围编程）完成**：从创意、代码、测试到文档，全部由 AI 生成与维护，未由人类逐行手写。请按“AI 生成代码”的预期谨慎使用，重要存档请自行备份（程序在覆盖前也会自动备份）。

## 存档位置（依据 Wiki）

| 平台 | 路径 |
| --- | --- |
| Windows | `%appdata%\StardewValley\Saves` |
| Android | `/storage/emulated/0/Android/data/com.chucklefish.stardewvalley/files/Saves` |

每个存档是一个 `农场名_一串数字` 文件夹，内含同名主存档文件（XML）和 `SaveGameInfo`，两个文件缺一不可。安卓端还可能有 `EMERGENCY_SAVE` 紧急存档（退出后台时自动生成）和 `_old` 后缀的上一日备份。

## 功能

- **双向同步**：扫描两侧存档，自动把新增/更新的内容复制到另一端。
- **防误覆盖**：记录上次同步状态，用「上次同步值 + MD5 哈希 + 修改时间」判断哪一端改过；只有一端改过时，正确地把改动传到另一端。
- **冲突处理**：两端都改过且时间接近时进入冲突处理（默认保留修改时间较新的一方；可在设置中改为“每次询问”或“跳过”）。冲突时绝不静默覆盖，被覆盖的旧文件都会进备份。
- **自动备份**：每次覆盖或删除前，旧版本自动备份到 `backups\时间戳\` 目录。
- **删除保护**：默认不传播删除（`none`），即手机端删掉某个文件不会连带把电脑端删掉；可改为 `mirror` 镜像删除。
- **安全过滤**：忽略 `*_STARDEWVALLEYSAVETMP*` 异常残留和 SMAPI 的 `*.back.*` 备份文件；推送至安卓前提示 mod 风险。
- **画面缩放保留**：星露谷会把缩放（`zoomLevel`/`uiScale`）写进主存档文件，直接同步会互相带走对方画面缩放。本工具同步到某侧时会自动恢复该侧原有的缩放值，比较时也忽略缩放差异；可在设置中改为“只保留电脑端 / 只保留手机端 / 不保留”。
- **零依赖**：纯 PowerShell 脚本，Windows 10/11 直接运行，无需安装 Python 等环境。

## 文件说明

| 文件 | 用途 |
| --- | --- |
| `StardewSaveSync.bat` | 双击启动命令行版（推荐首次使用） |
| `StardewSaveSync-GUI.bat` | 双击启动图形界面版 |
| `StardewSaveSync.ps1` | 核心程序（命令行/脚本调用） |
| `StardewSaveSync-GUI.ps1` | 图形界面 |
| `StardewSaveSync-config.json` | 设置（运行时自动生成，**不入库**） |
| `StardewSaveSync-state.json` | 上次同步记录（运行时自动维护，**不入库**） |
| `backups\` | 自动备份目录（运行时生成，**不入库**） |
| `tests\run-tests.ps1` | 功能自测脚本 |

## 系统要求

- Windows 10/11（Windows PowerShell 5.1 及以上，系统自带）
- 可选：adb / platform-tools（仅「数据线直连」模式需要，会自动检测）
- 可选：手机开启 USB 调试（仅「数据线直连」模式需要）

## 快速开始

### 方式一：图形界面

双击 `StardewSaveSync-GUI.bat`，在界面中：

1. 在「1. 手机怎么连」选择连接方式：**数据线直连手机** 或 **文件夹中转**。
2. 在「2. 存档位置」确认路径（**电脑上的存档** 默认即 `%appdata%\StardewValley\Saves`；手机侧根据连接方式填对应路径，都有「选目录」按钮）。
3. 点 **双向同步** 即可；想先预览就点 **先看看要同步什么**。设置会在扫描/同步时自动保存。

其他不常用操作（只拉取/只推送、检查连接、查看备份、修改备份目录等）收在 **更多操作** 菜单里。

### 方式二：命令行

双击 `StardewSaveSync.bat` 进入菜单，或直接运行：

```powershell
.\StardewSaveSync.ps1 -Scan    # 只预览，不执行
.\StardewSaveSync.ps1 -Sync    # 双向同步
.\StardewSaveSync.ps1 -Pull    # 仅 安卓 → Windows
.\StardewSaveSync.ps1 -Push    # 仅 Windows → 安卓
.\StardewSaveSync.ps1 -Status  # 查看配置
```

常用附加参数：`-Force`（跳过确认，适合定时任务）、`-ConflictPolicy newest|ask|skip`、`-DeletePolicy none|mirror`、`-ResetState`（忽略上次同步记录，全量按时间比较）。

## 安卓接入方式

### 方式 A：folder（推荐，无需 adb）

把手机存档先弄到电脑上的一个文件夹里，程序在该文件夹与电脑本机存档之间同步。可行方案：

- 手机端用 FolderSync / Drives 之类的应用，把 `Android/data/com.chucklefish.stardewvalley/files/Saves` 上传到网盘（坚果云、OneDrive、微云等）；Windows 端把网盘目录设为“安卓侧目录”。
- 或者用数据线把手机 `Saves` 文件夹拷到电脑任意目录（例如 `D:\AndroidSaves`），同步完再拷回手机。程序也会把 Windows 端新增/更新的存档写进这个目录，方便反向拷贝。

在设置中把“安卓侧目录”指向该文件夹即可。

> GUI 中该输入框旁有「浏览」按钮，可以直接选择目录；输入框下方的灰色提示会随模式切换说明当前应填什么路径。

### 方式 B：adb（USB 直连）

1. 电脑安装 [platform-tools](https://developer.android.com/tools/releases/platform-tools)（解压后记录 `adb.exe` 位置），或安装 Android SDK。
2. 手机开启「开发者选项 → USB 调试」，连接电脑并在手机上允许授权。
3. 在设置中选择 `adb` 模式；`adb 路径` 留空会自动查找，找不到就手动填。
4. 程序会自动尝试 `/storage/emulated/0`、`/sdcard`、`/data/media/0` 等常见路径定位存档。

> 部分国产 ROM（MIUI/ColorOS 等）在 Android 11+ 可能限制 shell 访问 `Android/data`，如提示无法访问，请改用 folder 模式，或用支持直接读取 `Android/data` 的网盘/文件管理器完成中转。

## 同步规则

对每个存档文件夹里的每个文件：

1. 只有一端有 → 复制到另一端（新存档/新文件）。
2. 两端都有但内容相同 → 跳过。
3. 两端内容不同：
   - 上次同步值等于某一端 → 说明另一端改过，把改动同步过去。
   - 两端都改过 → 比较修改时间，明显较新者胜（旧版本进备份）；时间接近则按冲突策略处理。
4. 某端被删除的文件/文件夹 → 默认只警告不传播；`mirror` 策略下镜像删除（同样先备份）。

## 注意事项

- **同步前请关闭游戏**，否则可能覆盖游戏正在写入的存档。
- **PC → 安卓前若有 mod，必须先移除 mod 内容**，否则存档可能在手机端损坏（Wiki 原话）。
- 安卓卸载游戏可能删除存档（Wiki 提到 Android 1.5+ 例外情况），建议定期用本工具把存档同步到电脑。
- `EMERGENCY_SAVE` 是安卓端的“紧急存档”，同步后电脑端会多出该文件；它在 PC 端无副作用，但在“从上次离开处继续”时用于恢复。不需要可自行删除。
- 画面缩放保留默认开启（`preserveZoom: both`）：从手机同步回电脑时，电脑端仍用你原来的缩放；从电脑推到手机时，手机端也保持它原来的缩放。若某侧存档原本没有缩放记录，则不做改写。
- 首次运行任一侧目录不存在时会有提示；确认路径无误后继续，程序会创建目录并把另一侧存档复制过去。

## 测试

`tests\run-tests.ps1` 覆盖了首次同步、双向更新、冲突、删除策略、备份、过滤规则、路径自动检测、画面缩放保留等 26 项场景，全部通过：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

`tests\gui-smoke.ps1` 会自动启动图形界面，在临时目录中执行一次“保存设置 → 扫描对比”后自动关闭，验证界面流程正常（不会触碰你的真实配置）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\gui-smoke.ps1
```

`tests\adb-write-smoke.ps1` 是可选的 adb 读写冒烟测试（需要手机已通过 USB 调试授权并连接）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\adb-write-smoke.ps1
```

## 开发与贡献

- 本项目的 GitHub Actions 工作流会在 Windows 上自动运行核心测试和语法检查（见 `.github/workflows/ci.yml`）。
- 提 PR 前请先在本地跑一遍 `tests\run-tests.ps1`。
- 欢迎提交 Issue 报告问题（尤其是各类安卓 ROM 上 adb 访问 `Android/data` 的表现）。

## 免责声明

本工具是个人制作的第三方工具，与 ConcernedApe 及星露谷物语官方无关。使用前请自行备份存档。

## 许可证

MIT License，详见 [LICENSE](LICENSE)。
