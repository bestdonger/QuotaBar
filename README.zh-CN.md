<img src="docs/images/app-icon.png" width="96" height="96" alt="QuotaBar 图标">

# QuotaBar

**在 macOS 菜单栏查看 Codex 订阅额度。**

无需打开终端或网页，直接查看剩余额度和重置倒计时。使用 SwiftUI + AppKit 构建，在 macOS 26 及以上版本使用原生液态玻璃。

[English](README.md) · [MIT 许可证](LICENSE)

```text
Weekly: 83% · 3d 6h
```

*以上为展示示例，不是真实账号数据。应用界面目前为英文。*

## 功能

- **账号级订阅额度**：复用 Codex 已有登录态。
- **可配置菜单栏**：独立开关剩余额度、重置倒计时，选择展示哪些额度窗口，也可只保留图标。
- **默认展示 Weekly**，其他窗口以服务端实际返回为准。
- **自动刷新**：可选 1、5、10、15 分钟，默认 1 分钟，也支持手动刷新。
- **原生液态玻璃**：macOS 26+ 使用 Liquid Glass，较早的受支持系统使用系统材质。
- **多显示器定位**：额度面板和设置窗口跟随打开位置。
- **明确标记旧数据**：查询失败保留上次读数，并显示 `Stale`。
- **可选开机启动**，默认关闭。

不显示 Dock 图标，不依赖第三方软件包，不收集分析数据，也不调用模型生成内容。

## 环境要求

| 用途 | 要求 |
| --- | --- |
| 运行 | macOS 14 及以上；Codex CLI 已通过 ChatGPT 订阅账号登录 |
| 构建 | Swift 6+、macOS 26+ SDK，由 Xcode 或 Command Line Tools 提供 |
| 液态玻璃 | macOS 26 及以上 |
| 测试 | 已登录的 macOS 图形桌面会话；部分检查会创建原生窗口 |

即使构建目标支持较早的 macOS，编译液态玻璃 API 仍需要较新的 SDK。目前已在 Apple Silicon 和 Codex CLI `0.166.0` 上验证，尚未验证 Intel 和较早的 macOS 运行环境。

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

构建产物使用本机 ad-hoc 签名，没有 Developer ID 签名和公证。目前不提供已公证的安装包或自动更新。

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

每次刷新都会启动一个短生命周期的 `codex app-server --stdio` 进程，完成初始化握手后调用 `account/rateLimits/read`。

**额度刷新会通过 Codex 联网请求，不是离线读取本地会话日志。** 两次请求之间的倒计时在本地计算。

结果属于当前登录 Codex 的订阅账号。Pi 或其他客户端的使用，只有消耗同一订阅额度时才会反映在这里；独立 API Key 账单不包含在内。

QuotaBar 不发送模型生成请求、不抓取浏览器 Cookie、不复制凭据，也不修改 Codex/Pi 配置。认证及凭据刷新由 Codex 自己处理。额度快照仅保存在内存中，持久化的只有应用偏好设置。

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

欢迎提交 Issue 和 Pull Request，参见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 卸载

关闭 **Launch at Login**，退出 QuotaBar，将 `~/Applications/QuotaBar.app` 移到废纸篓。

如需同时删除保存的展示设置：

```bash
defaults delete local.quotabar.app
```

以上操作不会删除 Codex 或其登录信息。

## 许可证

[MIT](LICENSE)。QuotaBar 是独立项目，与 OpenAI 没有关联，也未获其背书。
