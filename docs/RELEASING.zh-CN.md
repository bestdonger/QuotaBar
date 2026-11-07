# QuotaBar 发布指南

[English](RELEASING.md)

## 分发约定

- 只发布稳定版，支持 Apple Silicon、macOS 14+，Bundle ID 保持 `local.quotabar.app`。
- `scripts/build.sh` 安装开发包，禁用官方更新；`scripts/package.sh release /绝对路径/QuotaBar.app` 只打包，不安装、不启动。
- Sparkle 2.10.1 固定在 `Package.swift` 和 `Package.resolved` 中，framework 及其已签名辅助进程一起打包；主 App 使用 ad-hoc 签名。
- 没有 Developer ID、公证或 CI 签名凭据。Ed25519 更新签名不等于 Apple 签名，不能免除首次安装的 Gatekeeper 检查。
- 官方包首次启动询问自动检查权限；允许后每天检查，下载与安装仍需原生弹窗确认。不上传系统信息，不自动下载。
- 更新源固定为 `https://github.com/bestdonger/QuotaBar/releases/latest/download/appcast.xml`。每个公开稳定版必须带有该文件、签名 ZIP 和 `SHA256SUMS`。
- 更新源和安装包均要求签名。修改后必须重新生成和签名，不能原地修改已公开版本的附件。ZIP 链接指向具体版本 tag，而不是 latest。

## 签名密钥与备份

发布私钥保存在本机登录 Keychain 的 Sparkle 签名条目下，account 为 **QuotaBar-bestdonger**。源码只保存公钥。发布脚本签名前检查公钥匹配，不会导出私钥。

执行 `swift package resolve` 后，可查看公钥：

```bash
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account QuotaBar-bestdonger -p
```

**正式发布前应手动完成加密备份。** 选择仓库外的私密目录，明确执行导出：

```bash
umask 077
.build/artifacts/sparkle/Sparkle/bin/generate_keys \
  --account QuotaBar-bestdonger -x /绝对路径/私密备份/quotabar-signing-key
```

将导出文件存入加密离线存储或密码管理器，确认备份可用后删除明文副本。不要提交、上传、粘贴到聊天或附在 Release 中。恢复时在可信 Mac 上执行 `generate_keys --account QuotaBar-bestdonger -f /备份路径`，再用 `-p` 核对公钥。

**丢失唯一私钥会中断现有安装的更新链。** 当前没有 Developer ID 作为备用验证方式，单纯生成新密钥不能更新旧安装，用户需要手动重装。计划内换钥必须在旧密钥仍可用时另行验证并授权。

## 创建草稿

需要 README 所述 Swift/SDK、Python 3、已登录的桌面会话、以维护者身份认证的 GitHub CLI，以及本机签名密钥访问权限。

1. 修改 `Resources/Info.plist` 的版本号，并严格递增整数构建号 `CFBundleVersion`。源码中的 `QBDistribution` 保持 `development`。
2. 编写包含中英文的 `docs/releases/<版本>.md`。
3. 运行 `bash scripts/test.sh` 和 `python3 scripts/test-updates.py`，审查代码与结果。
4. 提交并推送到 `main`。脚本要求工作区干净，且 HEAD 与 GitHub main 一致。
5. 执行：

   ```bash
   bash scripts/release.sh
   ```

脚本重跑两组测试，构建 arm64 包，在包内运行不联网的自检，生成嵌入更新说明的签名 appcast、验证签名并计算哈希，最后**仅创建 GitHub 草稿**，tag 为 `v<版本>`。不会安装新包、替换正在运行的 App、正式发布或导出密钥。

产物保存在 `dist/releases/<版本>/`，临时 App 会清理。已有输出目录与 Release 不会被覆盖。失败后先检查日志及远端草稿状态，需要重试时明确移走本地旧输出；不要修改已公开版本的附件。

## 人工审查与发布

检查草稿对应的提交、版本与构建号、Apple Silicon ZIP、Sparkle framework 和许可证、更新说明、签名 appcast 和哈希，确认 ZIP 下载地址指向当前版本，并完成密钥备份。

**正式发布是独立的人工操作。** 在 GitHub 发布为稳定版并设为 latest；草稿和预发布版本不应进入稳定更新源。发布后，以未登录方式确认 latest appcast 和版本 ZIP 均可访问且内容未变。在首个稳定版公开前，更新源没有可用的公开版本。

源码用户须在正式发布后手动安装一次官方包：退出 App 后替换 `~/Applications/QuotaBar.app`，Bundle ID 不变，偏好设置保留。之后官方版本才能通过 Sparkle 自更新。准备草稿期间，保留本机已安装的开发包不变。

## 验证范围

`scripts/test-updates.py` 使用固定版本的 Sparkle 编译独立模拟 App，采用唯一 Bundle ID、隔离偏好设置、仅监听 loopback 的本机 HTTP 更新源和临时测试密钥（结束后删除）。通过进程内点击真实 Sparkle 按钮验证权限、下载和安装确认，覆盖：

- 旧包升级、重启及偏好设置保留。
- 无新版。
- 篡改安装包在解压前被拒绝。
- 篡改更新源被拒绝，且不下载安装包。
- 下载不存在的文件失败，旧包不变。

日志和模拟窗口截图保存在输出的临时目录；测试应用、下载包、偏好设置会清理。不使用真实 QuotaBar 或发布私钥。HTTP/本地网络例外仅存在于测试 App，正式包没有此配置。

这些测试**不等于**公开 GitHub 下载链路验证、公证验证、旧 macOS 兼容性认证或完整 24 小时定时检查测试。草稿无法验证公开访问，须在授权发布后检查。生产可执行文件也会在打包后运行自检，不请求真实额度或更新源。
