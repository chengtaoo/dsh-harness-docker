# Windows 11 x64 离线桌面版

使用 [DeepSeek Harness 0.3.0-rc.4](https://github.com/deepseek-ai/deepseek-harness/releases/tag/dsh-v0.3.0-rc.4) 的 Electron 桌面程序和内置 Host。这是社区构建的未签名预发布版。Windows 可能提示未知发布者。请按所在单位策略检查来源和 SHA-256。

## 运行

从 [Releases](https://github.com/chengtaoo/dsh-harness-docker/releases) 下载一个附件和 SHA256SUMS.txt。用 `Get-FileHash .\文件名 -Algorithm SHA256` 比对。源码 ZIP 不包含可执行程序。

- 免安装版 `DSH-0.3.0-rc.4-win-x64-offline.zip`。完整解压到较短的本地路径，双击 `win-unpacked\DeepSeek Harness.exe`。保留旁边的文件和 resources 目录。配置和会话仍写入用户目录。
- 安装版 `deepseek-harness-0.3.0-rc.4-win-x64-unsigned.exe`。双击安装，完成后从开始菜单启动。已有同名桌面程序请优先用单独的 Windows 测试账号试用，避免共用配置和快捷方式。

无需安装 Docker、Node 或开发工具。设置中添加自定义 OpenAI 兼容模型，填内网服务给出的 API 基址（通常以 /v1 结尾）、模型 ID 和密钥，保存并选用后发一条消息。不要向仓库提交密钥。模型权重、网络搜索、在线登录、扩展下载和第三方服务不随包提供。离线版不配置在线更新，未禁止所有出站请求。需要严格隔离时使用内网网络策略。

## 联网构建

在 Windows x64 上使用 PowerShell 7.3+、Git、Node 24.24.0、Corepack、Python、tar、VS 2022 C++ x64 工具、Windows SDK 和 .NET 10 SDK。仓库根目录执行 `./desktop/build-windows.ps1`，或手动运行 [Windows 工作流](https://github.com/chengtaoo/dsh-harness-docker/actions/workflows/build-desktop-windows.yml)。可用 -SourceDir 指定专用上游目录，-OutputDir 指定尚不存在的输出目录。默认输出 desktop/artifacts。

SOURCE.json 固定上游提交。offline.patch 让未签名 Windows 构建使用本地配置，单独设置应用 ID，省略远程强制更新策略。一次打包同时产生安装器和可解压程序目录。上游会重新解析部分运行时依赖，重建的哈希可能不同。
