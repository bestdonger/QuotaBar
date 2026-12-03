<img src="docs/images/app-icon.png" width="96" height="96" alt="QuotaBar 图标">

# QuotaBar

**在 macOS 菜单栏查看 Codex 和 Antigravity 订阅额度。**

无需打开终端或网页，直接查看剩余额度和重置倒计时。使用 SwiftUI + AppKit 构建，在 macOS 26 及以上版本使用原生液态玻璃。

[English](README.md) · [MIT 许可证](LICENSE)

同时勾选两个周额度时的菜单栏示例（应用界面为英文）

<img src="Sources/QuotaBar/ProviderIcons/codex.svg" width="14" height="14" alt="Codex"> <code>83% · 3d 6h</code><br>
<img src="Sources/QuotaBar/ProviderIcons/antigravity.svg" width="14" height="14" alt="Antigravity"> <code>92% · 5d 2h</code>

## 功能

- **账号级订阅额度与购买额度**：复用 Codex 已有登录态；账号有购买额度（Credits）时会在 Codex 面板自动展示，也可在设置中按需勾选显示到菜单栏。
- **可配置菜单栏**：独立开关剩余额度、重置倒计时、Codex Credits，选择展示哪些额度窗口，也可只保留图标。
- **交互式 Antigravity `statusLine` 缓存**：监听交互式 `agy` 状态栏传入的本地额度数据并缓存，零后台 CLI 轮询、零额外后端请求；菜单栏第二行展示 Antigravity 图标和 Gemini 周额度，面板列出各模型组。设置页另保留按需手动刷新（`agy usage --json`）。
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
- **要显示 Antigravity 一行**：上方已发布的 0.3.0 ZIP 仍使用[0.3.0 采集脚本说明](https://github.com/bestdonger/QuotaBar/blob/v0.3.0/README.zh-CN.md#antigravity-个人额度快照)；从 `main` 源码构建（及后续新版）改为纯本地读取交互式 `agy` `statusLine` 缓存，不再后台定时启动 CLI。只看 Codex 也可独立使用。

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
- 选择展示哪些可用额度窗口，并可按需勾选将 **Codex Credits** 显示到菜单栏。
- 修改刷新间隔。
- 启用 **Launch at Login**（开机启动）。
- 自动检测失败时，手动选择 Codex 或 Antigravity（`agy`）可执行文件。

关闭两个指标，或取消选择全部窗口，都会保留菜单栏图标。设置窗口跟随面板所在屏幕。按 **Escape** 或点击面板外部可关闭面板。

## 数据从哪里来？

每次刷新 Codex 额度都会启动一个短生命周期的 `codex app-server --stdio` 进程，完成初始化握手后调用 `account/rateLimits/read`。

**额度刷新会通过 Codex 联网请求，不是离线读取本地会话日志。** 两次请求之间的倒计时在本地计算。

结果属于当前登录 Codex 的订阅账号。Pi 或其他客户端的使用，只有消耗同一订阅额度时才会反映在这里；独立 API Key 账单不包含在内。

QuotaBar 不发送模型生成请求、不抓取浏览器 Cookie、不复制凭据，也不修改 Codex/Pi 配置。认证及凭据刷新由 Codex 自己处理。Codex 额度快照仅保存在内存中。

### Antigravity（`statusLine` 缓存与手动 `agy usage --json`）

在 `main` 源码构建（及高于 0.3.0 的新版本）中，QuotaBar **不再在后台定时启动 `agy` 轮询**——遵循 Antigravity 维护者建议（[`antigravity-cli#2053`](https://github.com/google-antigravity/antigravity-cli/issues/2053)），并彻底规避上游并发启动误恢复活跃会话的问题（[`antigravity-cli#1884`](https://github.com/google-antigravity/antigravity-cli/issues/1884)）。

在 `~/.gemini/antigravity-cli/settings.json` 中配置 QuotaBar 内置的静默接收命令，即可由交互式 `agy` 本地同步额度缓存（`stack_with_default: true` 保留 `agy` 原生默认状态栏）：

```json
{
  "statusLine": {
    "type": "command",
    "command": "'/Users/<你的用户名>/Applications/QuotaBar.app/Contents/MacOS/QuotaBar' --ingest-antigravity-statusline >/dev/null 2>&1 || :",
    "stack_with_default": true
  }
}
```

接收命令会剥离邮箱、工作目录、会话 ID 与 transcript 路径，仅在会话上报新值或额度变化时写入（跨会话同值 30 秒节流，同一会话反复触发状态行但额度未变时不会伪造刷新时间掩盖过期），并以仅当前用户可读（`0600`）原子写入 `~/Library/Application Support/QuotaBar/antigravity-quota.json`。QuotaBar 监听该文件变化，重启后直接恢复上次缓存，超过保鲜时长（`max(5 分钟, 刷新间隔 + 30 秒)`）或重置时间已到自动标记 `Stale`。

未打开交互式 `agy` 但想立即查一次时，可在 **Settings → Antigravity connection** 手动点击 **Refresh Now (CLI)** 执行 `agy usage --json`（需 `agy` 1.5.22+）并更新缓存。在上游修复 `antigravity-cli#1884` 前，请避免在另一个交互式 `agy` 正在生成/执行工具时点击手动 CLI 刷新。

> **仍在使用上方已发布的 0.3.0 ZIP？** 0.3.0 仍通过外部 LaunchAgent 采集脚本读取快照，请参考 [0.3.0 采集脚本说明](https://github.com/bestdonger/QuotaBar/blob/v0.3.0/README.zh-CN.md#antigravity-个人额度快照)，升级前不要执行下面的清理命令。
>
> **从 0.3.0 升级后**，请先启动一次新版 QuotaBar（自动迁移旧 LaunchAgent 中记录的自定义 `agy` 路径），再执行以下命令清理旧版 LaunchAgent 采集脚本（保留 `antigravity-quota.json` 可继续沿用缓存）：
>
> ```bash
> launchctl bootout "gui/$(id -u)/local.quotabar.antigravity" 2>/dev/null || true
> rm -f "$HOME/Library/LaunchAgents/local.quotabar.antigravity.plist" \
>       "$HOME/Library/Application Support/QuotaBar/antigravity_collector.py" \
>       "$HOME/Library/Application Support/QuotaBar/collector-session.json"
> ```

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
~/Applications/QuotaBar.app/Contents/MacOS/QuotaBar --check-antigravity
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

关闭 **Launch at Login**，退出 QuotaBar，将 `~/Applications/QuotaBar.app` 移到废纸篓。如曾安装过 0.3.0 的 Antigravity LaunchAgent 采集脚本，可按上方清理命令一并移除。

如需同时删除保存的展示设置：

```bash
defaults delete local.quotabar.app
```

以上操作不会删除 Codex 或其登录信息。

## 许可证

[MIT](LICENSE)。Sparkle 的许可证和第三方声明随安装包提供，位于 `Contents/Resources/Sparkle-LICENSE.txt` 及 framework 中。QuotaBar 是独立项目，与 OpenAI 没有关联，也未获其背书。
