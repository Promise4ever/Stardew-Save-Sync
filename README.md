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
- **游戏设置迁移可选**：星露谷把音乐/音效音量、画面缩放（`zoomLevel`/`uiScale`）、全屏与分辨率、按键绑定等设置**直接写进了主存档 XML**，所以同步存档会连设置一起搬走。默认「不迁移 · 两端各自保留自己的设置」：同步到某侧时自动恢复该侧原有的设置，新存档首次传到某侧时则套用**该侧自己的全局设置**（`default_options`），比较时也忽略设置差异。也可以改成「两端都用电脑端/手机端设置」，或改成「迁移 · 设置随存档一起走」（详见下方注意事项）。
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

常用附加参数：`-Force`（跳过确认，适合定时任务）、`-ConflictPolicy newest|ask|skip`、`-DeletePolicy none|mirror`、`-SettingsPolicy both|pc|android|none`（见下方「游戏设置迁移」）、`-ResetState`（忽略上次同步记录，全量按时间比较）。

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
- **游戏设置迁移**：星露谷没有单独的配置文件，它把设置直接写进了主存档 XML（`<musicVolume>`、`<soundVolume>` 和末尾的 `<options>` 节点——音乐/音效音量、画面缩放 `zoomLevel`/`uiScale`、全屏与分辨率、按键绑定等几十项，外加 `<splitscreenOptions />`）。所以同步存档会把设置一起搬走：电脑上调好的音量和缩放会被手机端覆盖，反之亦然。用 `settingsPolicy` 决定要不要迁移：

  | 取值 | 含义 |
  | --- | --- |
  | `both`（默认，推荐） | 不迁移，两端各自保留自己的设置 |
  | `pc` | 不迁移，两端统一用电脑端的设置 |
  | `android` | 不迁移，两端统一用手机端的设置 |
  | `none` | 迁移，设置随存档一起走（旧版行为） |

  实现上：比较文件时忽略这几段内容（否则两端设置不同会被反复判定为“有变化”），覆盖写某端之前先记住该端原来的设置，写完再原样放回去。
  **新存档第一次传到另一端时也不会沿用对方设置**：设置本质上属于游戏而不是某一份存档，游戏在存档目录的上一级还存了一份全局设置 `default_options`（Windows：`%appdata%\StardewValley\`，安卓：`.../com.chucklefish.stardewvalley/files/`），它的字段与存档里的 `<options>` 完全一致，所以新存档直接用**那一端自己的**全局设置填充。万一读不到（例如安卓沙箱限制），就借用那一端已有存档里的设置；再读不到才暂时沿用另一端的设置，并明确提示。
  若某个存档里出现多处同名设置区段（例如装了改写存档的 mod），程序会**放弃改写设置**并退化为普通文件比较，宁可不动也不改坏存档。
- 首次运行任一侧目录不存在时会有提示；确认路径无误后继续，程序会创建目录并把另一侧存档复制过去。

## 测试

`tests\run-tests.ps1` 覆盖了首次同步、双向更新、冲突、删除策略、备份、过滤规则、路径自动检测、以及游戏设置迁移（`both`/`pc`/`android`/`none` 四种策略、设置差异不导致重复同步、新存档首次同步套用目标端全局设置、读不到全局设置时回退、无设置区段的存档、结构异常的存档）等 66 项场景，全部通过：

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
