# 磁盘清理 · AppDataCleaner

> 一个轻量的 Windows C 盘清理工具。67 条预置规则 + 动态缓存发现，深色三栏界面，无后台服务、无端口占用、无遥测。

![platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-0078D6?logo=windows)
![electron](https://img.shields.io/badge/Electron-33-47848F?logo=electron)
![vue](https://img.shields.io/badge/Vue-3-4FC08D?logo=vue.js)
![license](https://img.shields.io/badge/license-MIT-blue)

---

## 截图

| 主界面 | 清理确认 | 清理进度 |
|:--:|:--:|:--:|
| ![main](screenshots/main.png) | ![confirm](screenshots/confirm.png) | ![progress](screenshots/progress.png) |

> 截图放在 `screenshots/` 目录下，文件名对应上方引用。

---

## 特性

### 扫描与识别

- **67 条预置规则** —— 覆盖浏览器、微信 / QQ / 钉钉、WPS、Steam、IDE、开发工具链等常见软件
- **动态缓存发现** —— 不依赖规则库，按通用特征名（`Cache` / `GPUCache` / `CachedData` / `logs` / `Crashpad` 等）遍历 `AppData` 三大目录，自动识别任意软件的缓存
- **风险三级分类** —— 安全（默认勾选）/ 谨慎（需二次确认）/ 只读（仅报告，不参与清理）

### 界面

- **三栏布局** —— 左栏分类导航，中栏项目列表，右栏详情面板
- **自定义标题栏** —— 无系统白框，深色按钮与界面统一，支持拖拽 / 双击最大化 / 边缘吸附
- **实时进度** —— 扫描和清理都有逐项进度反馈
- **跳过原因归因** —— 清理后明确告知「权限不足」「文件被占用」「路径已不存在」等具体原因
- **多路径逐条打开** —— 一个规则涉及多个目录时（如浏览器缓存的 5 处），可分别定位

### 分类体系

| 分类 | 判据 | 删了会怎样 |
|:--|:--|:--|
| **系统垃圾** | 操作系统与驱动自身产生，与装了什么应用无关 | 系统自动重建 |
| **常用软件垃圾** | 具体应用产生，路径带应用名 | 应用下次使用时重新下载 |
| **注册表垃圾** | 卸载残留的注册表键值 | 清除无效项 |
| **快捷方式** | 失效的 `.lnk` 文件 | 删掉无效链接 |
| **使用痕迹** | 最近文件、缩略图索引 | 系统重建 |
| **仅报告** | 程序本体、聊天记录、用户文档 | **不参与清理**，只告诉你磁盘被什么占着 |

---

## 快速开始

### 方式一：安装包（推荐）

下载 `AppDataCleaner-Setup-1.0.0.exe`，双击安装。

- 可选安装目录
- 自动创建桌面快捷方式和开始菜单项
- 控制面板可正常卸载

### 方式二：免安装

下载 `磁盘清理.exe`，双击运行。

### 方式三：从源码运行

```bash
git clone https://github.com/<your-name>/AppDataCleaner.git
cd AppDataCleaner/electron

# 国内网络建议先设镜像
export ELECTRON_MIRROR=https://npmmirror.com/mirrors/electron/

npm install
npm start
```

---

## 使用说明

### 1. 扫描

点击右上角「扫描」，等待完成（首次约 2 分钟，取决于磁盘中软件数量）。

扫描过程**只读**，不会删除任何文件。

### 2. 查看结果

左栏显示各分类的占用大小。点击任意分类筛选，中栏列出该分类下的项目。

点击任意项目，右栏显示：

- 占用空间
- 所属应用
- 全部路径（逐条可打开）
- 用途说明
- 包含条目数

### 3. 选择与清理

- **安全项**默认勾选
- **谨慎项**需要手动勾选，清理前会二次确认
- **只读项**不参与清理

点击底部「清理 N GB」开始，弹窗确认后执行。

### 4. 查看清理结果

清理完成后会显示：

```
成功 142 项，跳过 73 项
释放 5.28 GB

跳过原因：
  权限不足（需管理员运行） —— 48 项
  文件被占用（程序正在运行） —— 19 项
  路径已不存在 —— 6 项

磁盘可用：129.62 GB
```

---

## 工作原理

```
┌─────────────┐   IPC    ┌──────────────┐  spawn   ┌──────────────────┐
│  Vue 渲染层  │ ←──────→ │  Electron    │ ───────→ │  PowerShell      │
│  (三栏界面)  │          │  主进程      │ ←─────── │  Worker          │
└─────────────┘          └──────────────┘  stdout  └──────────────────┘
                                                  stderr(进度)
```

- **渲染层**：Vue 3 声明式界面，通过 `contextBridge` 调用 `window.api.*`
- **主进程**：管理窗口、转发 IPC、用 `spawn` 启动 PowerShell 子进程
- **Worker**：纯 PowerShell 脚本，负责实际的文件系统操作
  - `stdout` 输出 JSON 结果
  - `stderr` 输出 `PROGRESS|名称|百分比` 进度行

**没有 HTTP 服务，没有本地端口，没有后台常驻进程。**

### 为什么用 PowerShell

文件系统遍历和删除用 PowerShell 写比用 Node 快一个数量级，且天然支持 Windows 的权限模型和错误信息。

---

## 规则库

`rules.json` 支持 8 种规则类型：

| 类型 | 说明 | 示例 |
|:--|:--|:--|
| `path` | 按路径匹配 | `AppData/Local/Google/Chrome/User Data/Default/Cache` |
| `contents` | 按目录内容匹配 | 遍历父目录下所有子目录中名为 `Cache` 的 |
| `dir-leaf` | 按叶子目录名匹配 | 匹配所有叫 `GPUCache` 的目录 |
| `file-leaf` | 按文件名匹配 | 匹配 `*.dmp` |
| `squirrel` | Electron/Squirrel 更新残留 | `app-1.2.3` 旧版本目录 |
| `command` | 执行命令获取路径 | `npm cache dir` |
| `special` | 特殊处理 | 回收站、WER 报告 |
| `shortcut` | 快捷方式 | 失效的 `.lnk` |

每条规则可声明：

```json
{
  "id": "chrome-cache",
  "name": "浏览器缓存",
  "category": "software",
  "risk": "confirm",
  "type": "path",
  "paths": [
    "AppData/Local/Google/Chrome/User Data/Default/Cache",
    "AppData/Local/Google/Chrome/User Data/Default/Code Cache"
  ],
  "note": "浏览器页面缓存与 JS 编译缓存，加速网页回访，删后首次加载变慢",
  "driveScope": "all"
}
```

- `risk`: `safe` / `confirm` / `readonly`
- `driveScope`: `system`（仅系统盘）/ `all`（所有盘）
- `<DRIVE>` 占位符会被替换为实际盘符

### 添加自己的规则

1. 编辑 `rules.json`，在 `rules` 数组中追加一条
2. 同步到 `electron/workers/rules.json`
3. 重启程序即可生效

---

## 项目结构

```
AppDataCleaner/
├── electron/                     Electron 版（当前主版本）
│   ├── main.js                   主进程：窗口 + IPC + worker 调度
│   ├── preload.js                contextBridge 安全桥
│   ├── package.json              依赖与打包配置
│   ├── renderer/                 Vue 界面
│   │   ├── index.html            三栏模板 + 弹窗 + 窗口按钮
│   │   ├── app.js                Vue 逻辑
│   │   ├── style.css             全部样式
│   │   └── vue.global.prod.js    Vue 3 运行时
│   ├── workers/                  PowerShell 脚本
│   │   ├── Core.ps1              共享库（679 行）
│   │   ├── ScanWorker.ps1        扫描
│   │   ├── CleanWorker.ps1       清理
│   │   ├── AnalyzeWorker.ps1     分析
│   │   ├── AutoScan.ps1          动态缓存发现
│   │   ├── rules.json            规则库
│   │   └── config.json           配置
│   ├── release/                  免安装运行目录
│   └── dist/                     安装包输出
│
├── src/                          C# 版源码（备选，体积 238 KB）
│   ├── NativeUI.cs               纯 GDI+ 自绘界面
│   ├── Entry.cs                  启动器
│   ├── DarkDialog.cs             深色对话框
│   └── Setup.cs                  安装向导
│
├── native/                       C# 版编译产物
├── config.json                   配置中心（原始位置）
├── rules.json                    规则库（原始位置）
├── app.ico                       图标
└── app.manifest                  DPI 感知 + 兼容性声明
```

---

## 开发与构建

### 环境要求

- Node.js 18+
- npm 9+
- PowerShell 3.0+（Windows 10/11 自带 5.1）

### 开发

```bash
cd electron
npm install
npm start
```

### 打包

```bash
cd electron

# 安装包（NSIS）
npx electron-builder --win nsis --x64

# 免安装目录
npx electron-builder --win dir --x64
```

产物在 `electron/dist/`。

### 编译 C# 版

```powershell
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"

& $csc /nologo /target:winexe /platform:anycpu /optimize+ `
  /win32icon:"app.ico" /win32manifest:"app.manifest" `
  /out:"native\AppDataCleaner.exe" `
  /r:System.dll /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll `
  /resource:"Core.ps1",Core.ps1 /resource:"ScanWorker.ps1",ScanWorker.ps1 `
  /resource:"CleanWorker.ps1",CleanWorker.ps1 /resource:"AnalyzeWorker.ps1",AnalyzeWorker.ps1 `
  /resource:"AutoScan.ps1",AutoScan.ps1 `
  /resource:"rules.json",rules.json /resource:"config.json",config.json /resource:"app.ico",app.ico `
  "src\NativeUI.cs" "src\Entry.cs" "src\DarkDialog.cs"
```

---

## 两个版本对比

| 指标 | Electron 版 | C# 自绘版 |
|:--|--:|--:|
| 分发体积 | 83 MB（安装包） | **303 KB** |
| 解压后 | 268 MB | **238 KB** |
| 内存占用 | 324 MB（4 进程） | **35 MB**（1 进程） |
| 启动时间 | 0.94 秒 | **0.47 秒** |
| 界面技术 | Vue 3 + CSS | WinForms GDI+ 自绘 |
| 迭代速度 | 快（改 CSS 即可） | 慢（每个控件手写绘制） |
| Win7/8 支持 | ✗ | ✓ |

Electron 版界面开发快、动效好，代价是 83 MB 的下载量；C# 版 300 KB 点开就下完，但改界面要动绘制代码。

---

## 兼容性

| 系统 | Electron 版 | C# 版 |
|:--|:--:|:--:|
| Windows 11 | ✓ | ✓ |
| Windows 10 | ✓ | ✓ |
| Windows 8.1 | ✗ | ✓ 需 .NET 4.0 + WMF 4.0 |
| Windows 7 SP1 | ✗ | ✓ 需 .NET 4.0 + WMF 4.0 |

Electron 23+ 官方最低要求 Windows 10，这是 Chromium 内核的限制。

---

## 常见问题

**Q: 扫描出来 63 GB，为什么只能清理 8 GB？**

A: 63 GB 里大部分是「仅报告」项——已安装程序本体（30 GB）、系统还原点（9 GB）、用户文档（3 GB）、聊天记录（2 GB）。这些删了软件就打不开、文档就没了，所以只报告不清理。真正能清的是缓存（8 GB 左右）。

**Q: 为什么清理时很多项被跳过？**

A: 三种常见原因：① 目标文件正在被程序使用（关掉对应软件重试）；② 需要管理员权限（右键选择「以管理员身份运行」）；③ 路径已不存在（软件已卸载）。清理完成弹窗会按原因分类统计。

**Q: 会误删我的文件吗？**

A: 只删规则明确指向的缓存目录。用户数据目录（`User` / `Profiles` / `User Data` / `Local Storage` / `IndexedDB` / `databases`）在动态发现时被显式排除。程序本体、聊天记录、文档全部标记为「只读」，不参与清理。

**Q: 支持清理其他盘吗？**

A: 支持。顶部盘符下拉切换，规则中声明 `driveScope: "all"` 的项会应用到所有盘。

---

## 免责声明

本工具会**永久删除文件**，删除后无法从回收站恢复。

- 使用前请确认已备份重要数据
- 「谨慎」类项目请阅读右栏的用途说明后再决定
- 首次使用建议先只清理「安全」类项目
- 作者不对因使用本工具造成的数据丢失负责

建议先在虚拟机或非生产环境中试用。

---

## 贡献

欢迎提交 Issue 和 PR，特别是：

- 补充软件缓存规则（附上路径和实测大小）
- 报告误报（哪个规则删了不该删的东西）
- 界面改进
- 文档修正

---

## License

[MIT](LICENSE)

---

## 致谢

界面设计参考了 [火绒安全](https://www.huorong.cn/) 的分类体系与 [Ghostty](https://ghostty.org/) 的深色配色。
