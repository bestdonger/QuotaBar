<img src="docs/images/app-icon.png" width="96" height="96" alt="QuotaBar 图标">

# QuotaBar

**在 macOS 菜单栏查看 Codex 和 Antigravity 订阅额度。**

无需打开终端或网页，直接查看剩余额度和重置倒计时。使用 SwiftUI + AppKit 构建，在 macOS 26 及以上版本使用原生液态玻璃。

[English](README.md) · [MIT 许可证](LICENSE)

同时勾选两个周额度时的菜单栏示例（应用界面为英文）

<img src="Sources/QuotaBar/ProviderIcons/codex.svg" width="14" height="14" alt="Codex"> <code>83% · 3d 6h</code><br>
<img src="Sources/QuotaBar/ProviderIcons/antigravity.svg" width="14" height="14" alt="Antigravity"> <code>92% · 5d 2h</code>

## 功能

- **账号级订阅额度**：复用 Codex 已有登录态。
- **可配置菜单栏**：独立开关剩余额度、重置倒计时，选择展示哪些额度窗口，也可只保留图标。
- **可选 Antigravity 快照**：菜单栏分两行展示，上行是 Codex 图标和读数，下行是 Antigravity 图标和 Gemini 周额度。面板列出各模型组的额度窗口。
- **默认展示 Weekly**，其他窗口以服务端实际返回为准。
- **自动刷新**：可选 1、5、10、15 分钟，默认 1 分钟，也支持手动刷新。
- **原生液态玻璃**：macOS 26+ 使用 Liquid Glass，设置窗口的标题栏与内容区共用一整块玻璃背景；较早的受支持系统使用系统材质。
- **多显示器定位**：额度面板和设置窗口跟随打开位置。
- **明确标记旧数据**：查询失败保留上次读数，并显示 `Stale`。
- **可选开机启动**，默认关闭。
- **签名自更新**：官方发布包通过 Sparkle 2 更新，自动检查由用户选择，下载与安装均需确认。

不显示 Dock 图标、不收集分析数据，也不调用模型生成内容。Sparkle 是唯一的第三方软件包依赖。

## 环境要求

| 用途 | 要求 |
| --- | --- |
| 运行 | macOS 14 及以上；Codex CLI 已通过 ChatGPT 订阅账号登录 |
| 构建 | Swift 6+、macOS 26+ SDK，由 Xcode 或 Command Line Tools 提供 |
| 液态玻璃 | macOS 26 及以上 |
| 测试 | 已登录的 macOS 图形桌面会话；部分检查会创建原生窗口 |

即使构建目标支持较早的 macOS，编译液态玻璃 API 仍需要较新的 SDK。目前已在 Apple Silicon 和 Codex CLI `0.166.0` 上验证，尚未验证 Intel 和较早的 macOS 运行环境。

## 官方安装包与更新

**[下载 QuotaBar 0.3.0（Apple Silicon）](https://github.com/bestdonger/QuotaBar/releases/download/v0.3.0/QuotaBar-0.3.0-arm64.zip)** · 适用于 macOS 14 及以上 · [版本说明](docs/releases/0.3.0.md)

- **首次安装或从源码版切换**：解压 ZIP，退出运行中的 QuotaBar，将 `QuotaBar.app` 移到 `~/Applications/` 并替换旧副本。原有偏好设置会保留。
- **已安装官方 0.2.0**：打开 **Settings → Updates → Check for Updates…**，即可原地升级。
- **要显示 Antigravity 一行**：首次使用时[安装个人快照采集脚本](#antigravity-个人额度快照)。只看 Codex 可以跳过这一步。

安装包使用 ad-hoc 签名，**没有 Apple Developer ID 签名或公证**。首次打开可能被 macOS 阻止。如果你信任该版本，尝试打开后，可在 **系统设置 → 隐私与安全性 → 仍要打开** 中允许运行（如果系统提供此选项）。更新签名不能替代首次安装的 Gatekeeper 检查，不要全局关闭 Gatekeeper。

官方包首次启动时会询问是否自动检查更新。允许后，Sparkle 会在 App 运行期间每天检查一次 GitHub 最新公开稳定版。**Settings → Updates** 提供 **Check for Updates…** 和自动检查开关；原生弹窗展示更新说明，并在下载、安装前请求确认。更新源与安装包均校验签名，后台检查失败不影响额度展示。更新请求会访问 GitHub 及其下载基础设施，不上传系统信息报告。

## 从源码安装

先安装 [Codex CLI](https://developers.openai.com/codex/cli/)，并完成登录：

```bash
codex login
```

然后构建 QuotaBar：

```bash
git clone https://github.com/bestdonger/QuotaBar.git
cd QuotaBar
bash scripts/build.sh
open ~/Applications/QuotaBar.app
```

**构建脚本会直接安装到 `~/Applications/QuotaBar.app`。** 如果 App 正在运行，脚本会关闭它、替换新版并重新打开；原有偏好设置保留。安装过程会校验新包，替换后校验失败则恢复旧版。

源码构建使用本机 ad-hoc 签名，没有 Developer ID 签名和公证。设置页会标明开发包，官方自更新保持禁用。

更新源码安装：

```bash
git pull --ff-only
bash scripts/build.sh
```

## 使用

点击菜单栏图标或额度文字打开面板，在 **Settings…** 中可以：

- 开关 **Remaining quota**（剩余额度）和 **Reset countdown**（重置倒计时）。
- 选择展示哪些可用额度窗口。
- 修改刷新间隔。
- 启用 **Launch at Login**（开机启动）。
- 自动检测失败时，手动选择 Codex 可执行文件。

关闭两个指标，或取消选择全部窗口，都会保留菜单栏图标。设置窗口跟随面板所在屏幕。按 **Escape** 或点击面板外部可关闭面板。

## 数据从哪里来？

每次刷新 Codex 额度都会启动一个短生命周期的 `codex app-server --stdio` 进程，完成初始化握手后调用 `account/rateLimits/read`。

**额度刷新会通过 Codex 联网请求，不是离线读取本地会话日志。** 两次请求之间的倒计时在本地计算。

结果属于当前登录 Codex 的订阅账号。Pi 或其他客户端的使用，只有消耗同一订阅额度时才会反映在这里；独立 API Key 账单不包含在内。

QuotaBar 不发送模型生成请求、不抓取浏览器 Cookie、不复制凭据，也不修改 Codex/Pi 配置。认证及凭据刷新由 Codex 自己处理。Codex 额度快照仅保存在内存中。

### Antigravity 个人额度快照

先登录 Antigravity CLI（`agy` 1.1.11+），并确认本机有 Python 3.8+。如果安装的是官方 App，请下载并解压 [0.3.0 源码包](https://github.com/bestdonger/QuotaBar/archive/refs/tags/v0.3.0.zip)，进入 `QuotaBar-0.3.0` 目录运行下面的命令，无需编译 App。已有源码仓库也可直接在仓库根目录运行。

```bash
python3 scripts/install-antigravity-collector.py
```

采集脚本更新后，再运行一次安装器即可。安装器会把个人采集脚本复制到 Application Support，并注册当前用户的 LaunchAgent。QuotaBar 运行时，脚本按 **Settings → Refresh interval** 的设置查询，可选 1、5、10 或 15 分钟。查询失败会独立退避，保留上次成功的读数。启动或唤醒时会检查快照是否到期。

快照位于 `~/Library/Application Support/QuotaBar/antigravity-quota.json`，包含采集时间和各模型组的额度窗口。启动 App、文件更新或打开面板时，QuotaBar 会读取快照。点击 **Refresh Now** 会联网更新 Codex 额度，Antigravity 一栏只重读本地快照。菜单栏默认增加 Gemini 周额度，其他窗口可在设置中勾选。运行 `python3 scripts/install-antigravity-collector.py --uninstall` 可停止采集，删除快照可清除最后一次读数。

### 不展示的内容

- **账号总 Token 数**：当前额度接口不提供，不用本机会话统计冒充账号总量。
- **订阅到期或续费时间**：倒计时指的是**额度重置**，不是账单周期。
- **未返回的额度窗口**：如果账号没有 Weekly，默认显示 `Weekly: Unavailable`；可在设置中选择其他实际返回的窗口。

## 常见问题

| 状态 | 含义与处理 |
| --- | --- |
| `Unavailable` | 尚未成功获取额度，检查 Codex 安装及订阅登录状态。 |
| `Stale` | 数据已旧或刷新失败，在面板查看错误及最后更新时间。 |
| `Reset pending` | 上次记录的重置时间已到，正在等待新的服务端读数。 |
| `Restricted` | 服务端明确表示普通订阅用量当前不可用。 |
| 要求重新登录 | 在终端运行 `codex login`，然后点击 **Refresh Now**。 |
| 找不到可执行文件 | 在设置中使用 **Choose executable…**；自动检测会检查 `~/.local/bin`、Homebrew 路径和 `PATH`。 |

请求失败后会指数退避重试，不会把失败显示成剩余 0%，也不会假定重置后一定恢复为 100%。

只读连接检查：

```bash
~/Applications/QuotaBar.app/Contents/MacOS/QuotaBar --check
```

该命令会查询真实额度，输出中不含凭据或账号标识，但仍属于个人用量数据，不要随意公开。

## 开发与测试

```bash
# 运行测试，不查询真实账号
bash scripts/test.sh

# 验证真实 Sparkle 弹窗、签名拒绝、安装与重启
# 仅使用临时应用、本机更新源和临时测试密钥，不使用发布私钥
python3 scripts/test-updates.py

# 渲染模拟数据，并检查已连接屏幕上的窗口行为
swift run --build-system native QuotaBar --self-test --render-fixtures "$PWD/dist/qa"
```

测试覆盖解析、RPC 通信、刷新并发、多屏坐标、小尺寸 SwiftUI 布局、偏好设置及安装回滚。自检使用注入的模拟数据和独立偏好设置；安装器测试只操作临时模拟应用包。

脚本目前显式使用 SwiftPM 的 native 构建系统。较新的 Swift 版本可能输出该选项的弃用警告。

| 目录 | 内容 |
| --- | --- |
| `Sources/QuotaCore/` | 额度解析、格式化、RPC 通信、窗口几何计算 |
| `Sources/QuotaBar/` | 应用状态、原生面板、液态玻璃、设置和 UI 检查 |
| `Tests/QuotaCoreTests/` | 独立核心测试，不依赖 XCTest |
| `scripts/` | 构建、事务式安装、测试和图标生成 |
| `Resources/` | 应用元数据和图标 |

欢迎提交 Issue 和 Pull Request，参见 [CONTRIBUTING.md](CONTRIBUTING.md)。打包、签名密钥备份及仅创建草稿的发布流程见 [发布指南](docs/RELEASING.zh-CN.md)。

## 卸载

如果启用了 Antigravity 采集，请先在源码目录运行 `python3 scripts/install-antigravity-collector.py --uninstall`。关闭 **Launch at Login**，退出 QuotaBar，将 `~/Applications/QuotaBar.app` 移到废纸篓。

如需同时删除保存的展示设置：

```bash
defaults delete local.quotabar.app
```

以上操作不会删除 Codex 或其登录信息。

## 许可证

[MIT](LICENSE)。Sparkle 的许可证和第三方声明随安装包提供，位于 `Contents/Resources/Sparkle-LICENSE.txt` 及 framework 中。QuotaBar 是独立项目，与 OpenAI 没有关联，也未获其背书。
