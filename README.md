# Ferriage

Ferriage 是一个面向 HarmonyOS 的独立 Nextcloud 第三方客户端，使用 ArkTS / ArkUI 开发，提供文件管理、相册与媒体浏览、备份、动态、共享等功能。

> 本项目是独立的第三方客户端，与 Nextcloud GmbH 没有隶属、授权、赞助或合作关系，也不是 Nextcloud 官方应用。Nextcloud 名称及相关商标归 Nextcloud GmbH 所有，本项目仅用于说明兼容关系。

## 功能概览

- 浏览器授权登录（Nextcloud Login Flow v2）与应用密码登录，支持多账号管理
- 文件与文件夹浏览、上传、下载、移动、复制、重命名、删除、收藏、搜索
- 相册与媒体浏览、预览与播放（原生媒体兼容层支持常见音视频格式）
- 照片/视频备份、联系人备份、文件夹备份
- 分享链接、动态、应用锁、外观与语言设置、缓存与诊断信息

具体功能以实际构建版本为准。

## 环境要求

- DevEco Studio
- HarmonyOS SDK：`compileSdkVersion 26.0.1`、`targetSdkVersion 26.0.1`、`compatibleSdkVersion 6.1.1(24)`，`runtimeOS: HarmonyOS`
- ohpm
- HarmonyOS NDK / CMake / BiSheng 工具链
- 构建完整原生媒体依赖时还需要（Windows + DevEco Studio 环境）：Git Bash、`git`、`curl`、`tar`、`Meson`、`CMake`、`Ninja`
- 设备类型：phone、tablet、2in1

## 构建

### 1. 安装依赖

在项目根目录执行：

```bash
ohpm install --all
```

### 2. 准备并构建原生媒体依赖

原生库位于 `entry/src/main/cpp/`，源码与静态库不入库，需要本地生成。当前脚本按 Windows + DevEco Studio 默认路径编写；需要在 Git Bash 中执行，并通过 `OHOS_NDK`（优先）或 `DEVECO_HOME` 指定 HarmonyOS NDK / DevEco 安装路径。脚本默认 ABI 为 `arm64-v8a`，部分脚本支持传入 `x86_64` 或 `both`，具体用法以各脚本头部注释为准。

```bash
cd entry/src/main/cpp

# 拉取 FFmpeg、openh264、libaom 源码（需要 git 与网络）
bash fetch_sources.sh

# 构建 openh264 与 libaom（FFmpeg 的前置依赖；openh264 需要 Meson）
bash build_openh264_ohos.sh
bash build_aom_ohos.sh

# 方式一：裁剪版 FFmpeg（仅依赖 openh264、libaom）
ABI=arm64-v8a bash build_ffmpeg_trimmed.sh

# 方式二：完整版 FFmpeg（还需 OpenSSL、Opus、dav1d）
# bash build_external_deps_ohos.sh
# ABI=arm64-v8a bash build_ffmpeg_ohos.sh
```

- 如果仅需要无原生媒体能力的桩实现，可跳过上述原生依赖步骤：`CMakeLists.txt` 在找不到 FFmpeg 静态库时会自动回退构建 `ffmpeg_stub.cpp`，此时只需执行 `ohpm install --all` 并配置签名即可构建。
- `build_external_deps_ohos.sh` 会额外构建 libvpx、LAME、libogg、libvorbis、Kvazaar，并读取 `entry/src/main/cpp/prebuilt/universal/` 下的 OpenSSL、Opus、dav1d 预编译包（仓库不入库，版本由本地环境决定）。
- 非 Windows 环境目前未适配上述脚本；如需在 macOS/Linux 上使用原生媒体能力，请自行调整工具链路径，或使用上面的 stub 回退方式构建。

### 3. 构建 HAP

回到项目根目录执行：

```bash
devecocli build
```

或直接使用 DevEco Studio 打开工程并运行。产物位于 `entry/build/default/outputs/default/`。

## 签名说明

本仓库**不包含任何签名材料和签名配置**，`build-profile.json5` 中也没有预设 `signingConfig`。请使用 DevEco Studio 打开工程后配置自动签名，或自行准备调试/发布证书与签名配置；在 DevEco Studio 中完成签名配置后会自动补充对应配置。

如果使用命令行直接构建，请先确保已在 DevEco Studio 或 `build-profile.json5` 中配置可用的签名；未配置签名时请以实际构建输出为准。

并请确保以下内容不被提交到版本库：

- `.sign/`
- `signature/`
- `*.p12`、`*.cer`、`*.p7b`、`*.csr`、`*.keystore`、`*.jks`
- `local.properties`

## 隐私与权限说明

- 应用直接连接用户自行配置的 Nextcloud 服务器；数据仅在设备与该服务器之间传输，不内置遥测、分析 SDK 或硬编码服务器地址。
- 账号应用密码保存在系统安全存储（Asset Store）中。
- `entry/src/main/module.json5` 声明的权限包括：网络访问、网络状态、相册读取（照片/视频备份）、联系人读取（联系人备份）、生物识别（应用锁）、后台数据传输、文件持久访问、隐私窗口；权限仅在对应功能使用时申请与使用。

## 许可证

本项目以 [Apache License 2.0](LICENSE) 发布，版权与商标声明见 [NOTICE](NOTICE)。

原生媒体依赖（FFmpeg、libvpx、openh264、libaom、LAME、libogg、libvorbis、Kvazaar 等）的许可证、版本与源码信息见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。如分发二进制产物，请自行确保满足 LGPL 等第三方许可证的全部义务。

## 参与贡献

欢迎通过 GitHub Issue 反馈问题或提交 Pull Request。提交前请：

- 遵循 Conventional Commits 提交信息规范；
- 确保 `devecocli build` 通过；
- 不要提交签名材料、证书、密码或 `local.properties`；
- 涉及权限、隐私或第三方依赖变更时，同步更新相关文档与声明。

安全敏感问题请勿公开提交 Issue，请通过仓库维护者的私密渠道或 GitHub Security Advisories 联系。
