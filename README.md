# Ferriage

Ferriage 是一个面向 HarmonyOS 的独立 Nextcloud 第三方客户端，使用 ArkTS / ArkUI 开发，支持文件管理、相册与媒体浏览、备份、动态、共享等常用功能。

> 本项目是独立的第三方客户端，与 Nextcloud GmbH 没有隶属、授权、赞助或合作关系，也不是 Nextcloud 官方应用。Nextcloud 名称及相关商标归 Nextcloud GmbH 所有，本项目仅用于说明兼容关系。

## 功能概览

- 浏览器授权登录（Nextcloud Login Flow v2）与应用密码登录，多账号管理
- 文件与文件夹浏览、上传、下载、移动、复制、重命名、删除、收藏、搜索
- 相册与媒体浏览、预览与播放（原生媒体兼容层支持常见音视频格式）
- 照片/视频备份、联系人备份、文件夹备份
- 分享链接、动态、应用锁、外观与语言设置、缓存与诊断信息

具体功能以实际构建版本为准。

## 环境要求

- DevEco Studio
- HarmonyOS SDK：`compileSdkVersion 26.0.1`、`targetSdkVersion 26.0.1`、`compatibleSdkVersion 6.1.1(24)`，`runtimeOS: HarmonyOS`
- ohpm
- HarmonyOS NDK / CMake / BiSheng 工具链（构建原生媒体桥接库所需）
- 设备类型：phone、tablet、2in1

## 构建

### 1. 安装依赖

在项目根目录执行：

```bash
ohpm install --all
```

### 2. 准备并构建原生媒体依赖

原生库位于 `entry/src/main/cpp/`，源码与静态库不入库，需要本地生成。脚本默认 ABI 为 `arm64-v8a`，部分脚本支持传入 `x86_64` 或 `both`，具体用法以各脚本头部注释为准。

```bash
cd entry/src/main/cpp

# 拉取 FFmpeg、openh264、libaom 源码
bash fetch_sources.sh

# 构建 libvpx、LAME、libogg、libvorbis、Kvazaar 等外部依赖
bash build_external_deps_ohos.sh

# 构建 openh264 与 libaom（FFmpeg 的前置依赖）
bash build_openh264_ohos.sh
bash build_aom_ohos.sh

# 构建 FFmpeg（按需选择完整版或裁剪版）
ABI=arm64-v8a bash build_ffmpeg_ohos.sh
# 或：ABI=arm64-v8a bash build_ffmpeg_trimmed.sh
```

如果仅需要无原生媒体能力的桩实现，可跳过上述步骤：`CMakeLists.txt` 在找不到 FFmpeg 静态库时会回退构建 `ffmpeg_stub.cpp`。

### 3. 构建 HAP

回到项目根目录执行：

```bash
devecocli build
```

或直接使用 DevEco Studio 打开工程并运行。产物位于 `entry/build/default/outputs/default/`。

## 签名说明

本仓库**不包含任何签名材料**。请使用 DevEco Studio 自动签名或自行准备调试/发布证书，并确保以下内容不被提交到版本库：

- `.sign/`
- `signature/`
- `*.p12`、`*.cer`、`*.p7b`、`*.csr`、`*.keystore`、`*.jks`
- `local.properties`

## 法务正文

应用内“隐私政策”与“用户协议”正文读取自：

- `entry/src/main/resources/rawfile/legal/privacy-policy.txt`
- `entry/src/main/resources/rawfile/legal/user-agreement.txt`

该目录已被 `.gitignore` 忽略，仓库不包含正式法务文本。发布者需自行准备符合实际运营主体、权限使用和分发地区要求的正式文本，并放入上述路径。

正文为纯文本，解析约定（见 `entry/src/main/ets/service/LegalDocumentService.ets`）：

- `# 文档标题`
- `版本：...`
- `生效日期：...`
- `## 章节标题`
- 空行分段；以 `- `、`* `、`• ` 或 `1. ` 开头的行作为列表项

文件缺失时应用内会以空文档兜底，不影响构建与启动。

## 隐私与权限说明

- 应用直接连接用户自行配置的 Nextcloud 服务器；数据仅在设备与该服务器之间传输，不内置遥测、分析 SDK 或硬编码服务器地址。
- 账号应用密码保存在系统安全存储（Asset Store）中。
- `entry/src/main/module.json5` 声明的权限包括：网络访问、网络状态、相册读取（照片/视频备份）、联系人读取（联系人备份）、生物识别与应用锁、后台数据传输、文件持久访问、隐私窗口等。权限仅在对应功能使用时申请与使用。

## 许可证

本项目以 [Apache License 2.0](LICENSE) 发布，版权与商标声明见 [NOTICE](NOTICE)。

原生媒体依赖（FFmpeg、libvpx、openh264、libaom、LAME、libogg、libvorbis、Kvazaar 等）的许可证、版本与源码信息见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。如分发二进制产物，请自行确保满足 LGPL 等第三方许可证的全部义务。

## 参与贡献

欢迎通过 GitHub Issue 反馈问题或提交 Pull Request。提交前请：

- 遵循 Conventional Commits 提交信息规范；
- 确保 `devecocli build` 通过；
- 不要提交签名材料、证书、密码、`local.properties` 或真实法务正文；
- 涉及权限、隐私或第三方依赖变更时，同步更新相关文档与声明。

安全敏感问题请勿公开提交 Issue，请通过仓库维护者的私密渠道或 GitHub Security Advisories 联系。
