# 常见问题与排错（FAQ）

本文按问题类型整理了 Ferriage 的常见报错。按场景选择对应小节；涉及原生编译的详细步骤见 [原生媒体依赖构建](BUILD_NATIVE.md)，签名细节见 [签名配置指南](SIGNING.md)。

## 应用构建与运行

### 1. 提示找不到 `devecocli`

直接使用 DevEco Studio GUI 构建即可。如果必须使用命令行，请确认已安装并配置 DevEco Studio 命令行工具，将 `devecocli` 所在目录加入 `PATH`。

### 2. `ohpm install --all` 失败

检查网络与代理设置，确认 `ohpm` 可执行文件来自 DevEco Studio 自带工具并在 `PATH` 中；也可以直接用 DevEco Studio 打开工程，让 IDE 自动同步依赖。

### 3. 提交前发现 `build-profile.json5` 出现签名配置

这是 DevEco Studio 自动签名写入的本机配置。提交前执行：

```bash
git status --short
git diff -- build-profile.json5
```

若只多出本机签名配置，执行以下命令还原后再提交：

```bash
git checkout -- build-profile.json5
```

详见 [签名安全与版本控制](SIGNING.md#五签名安全与版本控制重要)。

### 4. 安装到设备失败 / 提示签名不一致

确认：

- 设备已开启开发者模式和 USB 调试；
- 构建模式（debug/release）与签名配置匹配；
- 签名证书与 Profile 在有效期内，且 Profile 中的包名与 `com.ferriage.app` 一致；
- 如果之前安装过不同签名的同包名应用，请按正常应用管理流程处理签名冲突（注意备份数据），再重新安装。

## 原生 FFmpeg 编译（方案 B / C）

以下问题仅在按 [原生媒体依赖构建](BUILD_NATIVE.md) 编译 FFmpeg 时出现。

### 5. 提示 `meson: command not found` 或 `ninja: command not found`

安装 Python 3 后执行：

```bash
python -m pip install --user meson ninja
```

重新打开 Git Bash，确认 `meson --version`、`ninja --version` 可以输出版本号；必要时把 Python 的 `Scripts` 目录加入 `PATH`。

### 6. 找不到 `clang.exe` 或提示 NDK 路径不存在

检查 `OHOS_NDK` 是否指向 SDK 下的 `default/openharmony/native`：

```bash
ls "$OHOS_NDK/llvm/bin/clang.exe"
ls "$OHOS_NDK/sysroot"
```

如果路径不存在，在 DevEco Studio 的 SDK Manager / 设置中确认 HarmonyOS SDK 与 NDK 的实际安装位置，并重新 `export OHOS_NDK=...`。注意需要安装 NDK 组件，而不仅仅是 ArkTS SDK。

### 7. 提示 `make`、`pkg-config`、`cmake` 或 `ninja` 找不到

Git Bash 自带工具不一定包含这些命令。可以安装 MSYS2，在 MSYS2 bash 中执行原生脚本（同时按文档设置环境变量），或者把对应工具安装并加入 `PATH`。

如果 NDK 缺少自带的 CMake/Ninja，可在执行 `build_aom_ohos.sh` 时指定：

```bash
CMAKE_BIN=<cmake 路径> NINJA_BIN=<ninja 路径> ABI=arm64-v8a bash build_aom_ohos.sh
```

### 8. 提示缺少 `libopenh264.a` 或 `libaom.a`

确认已按顺序执行：

```bash
ABI=arm64-v8a bash build_openh264_ohos.sh
ABI=arm64-v8a bash build_aom_ohos.sh
```

并检查 `prebuilt/arm64-v8a/openh264/lib/libopenh264.a` 与 `prebuilt/arm64-v8a/aom/lib/libaom.a` 是否存在，ABI 是否一致。

### 9. 完整版 FFmpeg 配置失败（找不到 OpenSSL / Opus / dav1d 等）

确认 `entry/src/main/cpp/prebuilt/universal/` 是否按 [BUILD_NATIVE.md](BUILD_NATIVE.md#六方案-c完整版-ffmpeg) 的布局准备好了 OpenSSL、Opus、dav1d 的 `include`、`lib` 与 `lib/pkgconfig/*.pc`。如果暂时没有这些预编译包，请改用方案 B（裁剪版）或方案 A（Stub）。

### 10. 完整版 FFmpeg 汇编（asm）编译报错

使用禁用汇编的方式重新构建：

```bash
DISABLE_ASM=1 ABI=arm64-v8a bash build_ffmpeg_ohos.sh
```

### 11. 原生库已经编译好，但应用里媒体能力还是 Stub

- 确认 `entry/src/main/cpp/include/libavformat/avformat.h` 和 `entry/src/main/cpp/libs/<ABI>/libavformat.a` 存在；
- 确认 ABI 与设备/模拟器匹配（真机通常用 `arm64-v8a`，x86_64 模拟器需要 `x86_64`）；
- 在 DevEco Studio 中 Clean 后重新 Sync/构建 HAP；必要时删除 `entry/src/main/cpp/build/` 让 CMake 重新配置。

## 清理与平台

### 12. 如何彻底清理原生构建产物？

- 仅清理中间文件：删除 `entry/src/main/cpp/build/`。
- 清理某个 ABI 的产物：删除 `entry/src/main/cpp/prebuilt/<ABI>/` 与 `entry/src/main/cpp/libs/<ABI>/`；清理 `entry/src/main/cpp/include/` 会影响所有 ABI，需要重新构建。
- 清理源码：删除 `entry/src/main/cpp/third_party/` 中对应目录。
- **再次提醒**：不要误删或随意清理 `prebuilt/universal/`，除非你能够重新获取 OpenSSL、Opus、dav1d 预编译包。

### 13. 使用 macOS / Linux 怎么办？

原生脚本目前只适配 Windows 路径与工具链。可以先用方案 A（Stub）构建，或参照 `entry/src/main/cpp` 下脚本与 `toolchains/*.cmake` 自行调整 NDK 路径和工具名。

## 相关文档

- [README](../README.md)
- [AI 辅助开发环境搭建指南](AI_SETUP.md)
- [原生媒体依赖构建](BUILD_NATIVE.md)
- [签名配置指南](SIGNING.md)
