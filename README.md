# Ferriage

Ferriage 是一个面向 HarmonyOS 的独立 Nextcloud 第三方客户端，使用 ArkTS / ArkUI 开发，提供文件管理、相册与媒体浏览、备份、动态、共享等功能。

> 本项目是独立的第三方客户端，与 Nextcloud GmbH 没有隶属、授权、赞助或合作关系，也不是 Nextcloud 官方应用。Nextcloud 名称及相关商标归 Nextcloud GmbH 所有，本项目仅用于说明兼容关系。

## 不会搭环境？让 AI 助手带你一步步完成

如果你第一次接触 HarmonyOS，不清楚要装什么软件、点哪里、命令怎么用，可以把下面这段提示词发给**能读取本仓库的 AI 编程助手 / Agent**（如 DevEco Code、Cursor、Claude Code、Copilot 等），或把提示词和仓库文档粘贴给网页聊天 AI。AI 会先做只读体检，每次只带你走一步。

```text
你是一名耐心、严谨的 HarmonyOS 开发环境搭建助手。请在 Windows 上帮我从零搭好环境并运行当前仓库的 Ferriage 项目。

开始前请先阅读仓库里的 README.md、docs/AI_SETUP.md、docs/BUILD_NATIVE.md、docs/SIGNING.md、docs/FAQ.md，所有命令和脚本参数以仓库文档和脚本为准，不要编造。

我的目标：先按方案 A（Stub 构建，不编译 FFmpeg）跑通应用；原生媒体（方案 B/C）稍后再做。
要求：
1. 一次只给我一个步骤；每步给出验证命令和预期输出，等我贴回结果后再继续。
2. 只读检查优先；安装软件、修改系统环境变量、删除/清理文件前必须先解释并征得我同意。
3. 不要向我索要口令、私钥、证书内容或账号密码；我也不会提供。
4. 不要建议提交签名材料或 build-profile.json5 中的签名配置；不要建议 git add -f、git clean -fdX、git reset --hard。
5. 使用中文，命令按 Windows 说明。如果我已安装某项工具，请先检查，不要让我重复安装。

现在请先做只读环境体检：操作系统版本、是否安装 DevEco Studio、HarmonyOS SDK/NDK 路径（应指向 default/openharmony/native）、ohpm、Git 等，并用表格告诉我已安装/缺失/下一步该做什么。
```

**安全提醒：**

- 不要向 AI 发送口令、私钥、完整证书或账号密码。
- AI 给出的下载地址、DevEco 菜单或脚本命令请以官方页面、仓库文档和实际界面为准。
- AI 建议删除/清理/提交文件时先确认；尤其不要提交 `build-profile.json5` 中的本机签名配置。

完整版总提示词、分阶段提示词（环境体检、基础环境安装、方案 A 跑通、报错排查、方案 B/C 原生编译）、常见 AI 踩坑与输出反馈模板见 [docs/AI_SETUP.md](docs/AI_SETUP.md)。

## 5 分钟跑通应用（方案 A：Stub 构建）

不想编译 FFmpeg？按下面 4 步即可在真机或模拟器上运行应用。此方式使用 Stub 桩实现，不包含原生媒体兼容能力；需要完整媒体能力时见[我该选哪种构建方案](#我该选哪种构建方案)。

### 准备

- 安装 DevEco Studio（需支持本工程 SDK：`compileSdkVersion 26.0.1`、`targetSdkVersion 26.0.1`、`compatibleSdkVersion 6.1.1(24)`，`runtimeOS: HarmonyOS`）。
- 首次启动 DevEco Studio 时，在 SDK Manager 中安装 HarmonyOS SDK 与 NDK。
- 准备 HarmonyOS 真机（开启开发者模式与 USB 调试）或模拟器。

### 4 步跑通（GUI 与命令行任选其一）

| 步骤 | DevEco Studio（GUI，推荐新手） | 命令行（CLI） |
| --- | --- | --- |
| 1. 打开工程 / 安装依赖 | `File -> Open` 打开仓库根目录，等待 Sync 完成 | 在仓库根目录执行 `ohpm install --all` |
| 2. 配置签名 | `File -> Project Structure -> Signing Configs`，登录华为账号并勾选自动生成签名（Automatically generate signature），确认后回到工程 | 需先在 DevEco Studio 中完成签名配置；`devecocli build` 会读取 `build-profile.json5` 中的签名 |
| 3. 构建并运行 | 选择设备后点击 Run；或使用 `Build -> Build Hap(s)/APP(s)` 构建 HAP | 在仓库根目录执行 `devecocli build` |
| 4. 提交前检查 | 执行 `git status --short`；若 `git diff -- build-profile.json5` 只多出本机签名配置，执行 `git checkout -- build-profile.json5` 还原 | 同左 |

- 构建产物位于 `entry/build/default/outputs/default/`（文件名以实际构建版本为准）。
- **重要**：DevEco 自动签名会把本机路径和签名配置写入被 Git 跟踪的 `build-profile.json5`，提交前务必检查并还原；完整说明见 [docs/SIGNING.md](docs/SIGNING.md)。
- 如果提示找不到 `devecocli`，直接使用 DevEco Studio 构建即可；不同版本的 DevEco Studio 菜单名称可能略有差异，以实际界面为准。
- 更多报错排查见 [docs/FAQ.md](docs/FAQ.md)。

## 我该选哪种构建方案？

| 方案 | 适合谁 | 需要额外做什么 | 原生媒体能力 | 详细文档 |
| --- | --- | --- | --- | --- |
| 方案 A：Stub | 第一次跑通、只改 UI/业务逻辑、不需要原生媒体 | 无需编译原生库 | 无（`ffmpeg_stub.cpp` 桩实现） | 本页[快速开始](#5-分钟跑通应用方案-astub-构建) |
| 方案 B：裁剪版 FFmpeg | 真机常规音视频预览/转码 | 编译 openh264、libaom、裁剪版 FFmpeg | 常见媒体格式 | [docs/BUILD_NATIVE.md](docs/BUILD_NATIVE.md) |
| 方案 C：完整版 FFmpeg | 需要最完整的编解码支持 | 方案 B 前置 + 外部编解码库 + 自备 OpenSSL/Opus/dav1d 预编译包 | 最完整 | [docs/BUILD_NATIVE.md](docs/BUILD_NATIVE.md) |

推荐路线：**先用方案 A 跑通**；需要原生媒体能力时按 [docs/BUILD_NATIVE.md](docs/BUILD_NATIVE.md) 升级到方案 B；只有在已经准备好 `prebuilt/universal` 预编译包时才选方案 C。

## 环境速览

- **所有方案都需要**：DevEco Studio、HarmonyOS SDK（含 NDK）、`ohpm`（DevEco Studio 自带）、Git（获取仓库）。
- **仅方案 B / C 额外需要**：Git Bash / MSYS2、Python 3、Meson、Ninja、`make`、`pkg-config`；方案 C 还需要 `curl`、`tar`、PATH 中的 CMake/Ninja，以及 OpenSSL/Opus/dav1d 预编译包。
- 完整软件清单、安装建议与环境自检命令见 [docs/BUILD_NATIVE.md](docs/BUILD_NATIVE.md#一环境要求与软件安装)。

## 文档导航

- [docs/AI_SETUP.md](docs/AI_SETUP.md)：如何用 AI 助手完成环境体检、基础环境安装、方案 A 跑通、报错排查与原生编译（含可复制提示词）。
- [docs/BUILD_NATIVE.md](docs/BUILD_NATIVE.md)：软件安装与校验、Git Bash/NDK 环境变量、openh264/libaom/FFmpeg 编译（裁剪版/完整版）、产物目录、清理重建、ABI 与模拟器。
- [docs/SIGNING.md](docs/SIGNING.md)：签名材料、DevEco 自动签名、手动签名、发布签名、防签名配置误提交。
- [docs/FAQ.md](docs/FAQ.md)：应用构建/运行、原生编译、清理与平台常见问题。

## 功能概览

- 浏览器授权登录（Nextcloud Login Flow v2）与应用密码登录，支持多账号管理
- 文件与文件夹浏览、上传、下载、移动、复制、重命名、删除、收藏、搜索
- 相册与媒体浏览、预览与播放（原生媒体兼容层支持常见音视频格式）
- 照片/视频备份、联系人备份、文件夹备份
- 分享链接、动态、应用锁、外观与语言设置、缓存与诊断信息

具体功能以实际构建版本为准。

## 目录速览

| 路径 | 说明 |
| --- | --- |
| `AppScope/` | 应用级配置、名称与图标 |
| `entry/src/main/ets/` | ArkTS 页面、视图与业务逻辑 |
| `entry/src/main/resources/` | 字符串、颜色与媒体资源 |
| `entry/src/main/cpp/` | 原生媒体桥接层与构建脚本（第三方源码/静态库不入库） |
| `entry/build-profile.json5` | 模块构建配置与原生 ABI 配置 |
| `build-profile.json5` / `oh-package.json5` | 工程级构建配置与依赖声明 |
| `LICENSE` / `NOTICE` / `THIRD_PARTY_NOTICES.md` | 许可证、版权商标与第三方组件声明 |
| `.github/workflows/repo-guard.yml` | 仓库守卫 CI（敏感文件/内容、大文件、行尾、提交信息检查） |

## 隐私与权限说明

- 应用直接连接用户自行配置的 Nextcloud 服务器；数据仅在设备与该服务器之间传输，不内置遥测、分析 SDK 或硬编码服务器地址。
- 账号应用密码保存在系统安全存储（Asset Store）中。
- `entry/src/main/module.json5` 声明的权限包括：网络访问、网络状态、相册读取（照片/视频备份）、联系人读取（联系人备份）、生物识别（应用锁）、后台数据传输、文件持久访问、隐私窗口；权限仅在对应功能使用时申请与使用。

## 许可证

本项目以 [Apache License 2.0](LICENSE) 发布，版权与商标声明见 [NOTICE](NOTICE)。

原生媒体依赖（FFmpeg、libvpx、openh264、libaom、LAME、libogg、libvorbis、Kvazaar 等）的许可证、版本与源码信息见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。如分发二进制产物，请自行确保满足 LGPL 等第三方许可证的全部义务。
