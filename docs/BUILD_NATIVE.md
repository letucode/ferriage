# 原生媒体依赖构建（方案 B / C）

本文介绍如何为 Ferriage 编译原生媒体兼容层（openh264、libaom 与 FFmpeg），对应 README 中的方案 B（裁剪版）与方案 C（完整版）。

- **只想先运行应用**：请回到 [README](../README.md) 按方案 A（Stub）操作，不需要阅读本文。
- **环境**：以下脚本按 **Windows + DevEco Studio** 编写，请在 Git Bash（或 MSYS2 bash）中执行。
- **构建产物**：所有 `third_party/`、`build/`、`prebuilt/`、`libs/`、`include/` 均已被 `.gitignore` 忽略，不会进入版本库。

## 目录

1. [环境要求与软件安装](#一环境要求与软件安装)
2. [打开 Git Bash 并配置环境变量](#二打开-git-bash-并配置环境变量)
3. [拉取源码](#三拉取源码)
4. [构建 openh264 与 libaom](#四构建-openh264-与-libaom)
5. [方案 B：裁剪版 FFmpeg](#五方案-b裁剪版-ffmpeg)
6. [方案 C：完整版 FFmpeg](#六方案-c完整版-ffmpeg)
7. [原生构建目录与产物](#七原生构建目录与产物)
8. [清理与重建](#八清理与重建)
9. [ABI 与设备/模拟器](#九abi-与设备模拟器)
10. [macOS 与 Linux 说明](#十macos-与-linux-说明)

## 一、环境要求与软件安装

### 1. 基础软件（方案 B / C 都需要）

| 软件 | 用途 | 说明 |
| --- | --- | --- |
| DevEco Studio | 打开工程、签名、最终构建 HAP | 需支持本工程 SDK：`compileSdkVersion 26.0.1`、`targetSdkVersion 26.0.1`、`compatibleSdkVersion 6.1.1(24)` |
| HarmonyOS SDK 与 NDK | 提供交叉编译所需的 LLVM 工具链与 sysroot | 在 DevEco Studio 的 SDK Manager 中安装；NDK 位于 SDK 的 `default/openharmony/native` |
| `ohpm` | 安装工程依赖 | DevEco Studio 自带；命令行使用时需加入 PATH |
| Git for Windows（含 Git Bash） | 获取仓库源码；执行原生构建脚本 | 如果 Git Bash 缺少 `make`/`pkg-config`，可安装 MSYS2 并在 MSYS2 bash 中执行脚本 |

### 2. 原生编译工具

| 工具 | 用途 | 需要方案 | 安装建议 | 校验命令 |
| --- | --- | --- | --- | --- |
| `git` | `fetch_sources.sh` 克隆 FFmpeg/openh264/libaom | B / C | 随 Git for Windows 安装 | `git --version` |
| Python 3 + pip | 安装 Meson | B / C | 安装 Windows 版 Python 并加入 PATH | `python --version`、`python -m pip --version` |
| Meson、Ninja | 编译 openh264 | B / C | `python -m pip install --user meson ninja`，或使用系统包管理器 | `meson --version`、`ninja --version` |
| `make` | 编译 FFmpeg 与部分外部依赖 | B / C | Git Bash 缺少时安装 MSYS2 并安装 `make` | `make --version` |
| `pkg-config` | FFmpeg 查找 openh264/libaom 等依赖 | B / C | Git Bash 缺少时安装 MSYS2 并安装 `pkg-config`（或 `pkgconf`） | `pkg-config --version` |
| `curl`、`tar` | 下载并解压外部依赖源码包 | C（及方案 B 拉取源码时的 `git`） | Git for Windows / MSYS2 通常自带 | `curl --version`、`tar --version` |
| CMake、Ninja（PATH 中） | 完整版编译 Kvazaar 等外部库 | C | 安装并加入 PATH；裁剪版 libaom 优先使用 NDK 自带 CMake/Ninja | `cmake --version`、`ninja --version` |

补充说明：

- `build_aom_ohos.sh` 默认使用 NDK 自带的 `build-tools/cmake/bin/cmake.exe` 与 `ninja.exe`；如果 NDK 中缺少这两个工具，可以通过环境变量 `CMAKE_BIN`、`NINJA_BIN` 指定系统中的路径。
- 完整版会下载 libvpx、LAME、libogg、libvorbis、Kvazaar 的源码压缩包，并在运行时读取 `prebuilt/universal/` 下的 OpenSSL、Opus、dav1d 预编译包；请确保网络可用并预留足够磁盘空间（建议数 GB）。
- 交叉编译 FFmpeg 耗时较长（可能十几分钟到更久），请耐心等待。

### 3. 环境自检（Git Bash）

在 Git Bash 中执行：

```bash
for cmd in git curl tar make pkg-config cmake ninja meson python; do
  if command -v "$cmd" >/dev/null 2>&1; then
    printf "[OK]   %s\n" "$cmd"
  else
    printf "[缺失] %s\n" "$cmd"
  fi
done
```

按方案选择需要关注的命令：

- 方案 B 至少需要：`git`、`make`、`pkg-config`、`meson`、`ninja`、`python`。
- 方案 C 还需要：`curl`、`tar`、`cmake`、`ninja`，以及准备好的 `prebuilt/universal`。

## 二、打开 Git Bash 并配置环境变量

在 Git Bash 中进入原生目录（把 `<仓库目录>` 替换为你的实际仓库路径）：

```bash
cd <仓库目录>/entry/src/main/cpp
```

脚本优先使用 `OHOS_NDK`；如果未设置 `OHOS_NDK`，则使用 `DEVECO_HOME` 下的 `sdk/default/openharmony/native`：

```bash
# 以下为示例路径，请替换为你的实际安装路径
export DEVECO_HOME="C:/Program Files/Huawei/DevEco Studio"
export OHOS_NDK="D:/Huawei/Sdk/default/openharmony/native"
```

说明：

- SDK 的实际安装位置可能不同，请在 DevEco Studio 的 Settings/Preferences 中查看 HarmonyOS SDK 路径；`OHOS_NDK` 应指向其中的 `default/openharmony/native` 目录。
- 路径建议使用带盘符的形式（如 `D:/...`）并保留引号；脚本会自动拼接 `llvm/bin/clang.exe`、`sysroot` 等子路径。
- 上面的 `export` 只对当前 Git Bash 窗口生效；每次新开窗口都需要重新执行，或者写入 `~/.bashrc` 后执行 `source ~/.bashrc` 使其长期生效。

校验 NDK 路径：

```bash
ls "$OHOS_NDK/llvm/bin/clang.exe"
ls "$OHOS_NDK/sysroot"
```

## 三、拉取源码

仍在 `entry/src/main/cpp` 目录执行：

```bash
bash fetch_sources.sh
```

脚本会在 `third_party/` 下克隆（已存在则跳过）：

- `third_party/ffmpeg`（FFmpeg n7.1.5）
- `third_party/openh264`（openh264 v2.6.0）
- `third_party/aom`（libaom v3.9.1）

如果网络受限，可以在执行前通过环境变量切换镜像或本地仓库地址（对应的 `FFMPEG_TAG`、`OPENH264_TAG`、`AOM_TAG` 也可覆盖）：

```bash
FFMPEG_REPO=<ffmpeg 仓库地址> OPENH264_REPO=<openh264 仓库地址> AOM_REPO=<aom 仓库地址> bash fetch_sources.sh
```

## 四、构建 openh264 与 libaom

以下命令默认构建 `arm64-v8a`（真机常用架构）。如需 `x86_64`（模拟器等），把 `ABI` 改为 `x86_64` 再分别执行一次。

```bash
ABI=arm64-v8a bash build_openh264_ohos.sh
ABI=arm64-v8a bash build_aom_ohos.sh
```

预期产物：

- `prebuilt/arm64-v8a/openh264/lib/libopenh264.a`，并复制到 `libs/arm64-v8a/`
- `prebuilt/arm64-v8a/aom/lib/libaom.a`，并复制到 `libs/arm64-v8a/`

说明与排查：

- `build_openh264_ohos.sh` 使用 Meson 构建；提示找不到 `meson` 时请参考上文安装 Python 3 + Meson/Ninja。
- `build_aom_ohos.sh` 使用 NDK 自带 CMake/Ninja；缺失时可通过 `CMAKE_BIN`、`NINJA_BIN` 指定：

```bash
CMAKE_BIN=<cmake 路径> NINJA_BIN=<ninja 路径> ABI=arm64-v8a bash build_aom_ohos.sh
```

## 五、方案 B：裁剪版 FFmpeg

确认 openh264 与 libaom 构建成功后执行：

```bash
ABI=arm64-v8a bash build_ffmpeg_trimmed.sh
```

说明：

- 裁剪版只依赖 openh264 与 libaom，不需要 `prebuilt/universal`，也不需要外部编解码库。
- 脚本以 `--disable-gpl --disable-nonfree` 配置，仅启用裁剪后的协议、封装与编解码器。
- 预期产物：
  - 头文件：`entry/src/main/cpp/include/libavformat/avformat.h` 等
  - 静态库：`entry/src/main/cpp/libs/arm64-v8a/libavformat.a`、`libavcodec.a` 等
  - 中间目录：`entry/src/main/cpp/prebuilt/arm64-v8a/ffmpeg/`

确认产物：

```bash
ls "$PWD/include/libavformat/avformat.h"
ls "$PWD/libs/arm64-v8a/libavformat.a"
```

完成后回到 DevEco Studio 重新构建 HAP；`CMakeLists.txt` 检测到头文件与静态库后会编译真实的 `ffmpeg_bridge.cpp`。

## 六、方案 C：完整版 FFmpeg

完整版在裁剪版基础上额外需要：

1. 外部编解码库：libvpx、LAME、libogg、libvorbis、Kvazaar；
2. `prebuilt/universal/` 下的 OpenSSL、Opus、dav1d 预编译包（**仓库不包含，需要自行准备**）；
3. 完整版 FFmpeg 配置（启用 OpenSSL、Opus、dav1d、libvpx、LAME、libvorbis、Kvazaar 等）。

### 1. 准备 `prebuilt/universal/`

需要自行准备如下目录结构（`arm64` 对应 `arm64-v8a`；如果构建 x86_64，则目录名改为 `openssl-x86_64`、`opus-x86_64`、`dav1d-x86_64`）：

```text
entry/src/main/cpp/prebuilt/universal/
├─ openssl/openssl-arm64/
│  ├─ include/
│  ├─ lib/libssl.a
│  ├─ lib/libcrypto.a
│  └─ lib/pkgconfig/*.pc
├─ opus/opus-arm64/
│  ├─ include/
│  ├─ lib/libopus.a
│  └─ lib/pkgconfig/*.pc
└─ dav1d/dav1d-arm64/
   ├─ include/
   ├─ lib/libdav1d.a
   └─ lib/pkgconfig/*.pc
```

脚本会改写这些 `.pc` 文件中的前缀，`CMakeLists.txt` 也会按上述目录寻找静态库。没有这些预编译包时，请使用方案 A 或方案 B，不要直接构建完整版。

### 2. 构建外部依赖

```bash
# 真机只需要 arm64-v8a；需要两个 ABI 时使用 both（默认值）
bash build_external_deps_ohos.sh arm64-v8a
```

- 位置参数可以是 `arm64-v8a`、`x86_64` 或 `both`（默认 `both`）。
- 脚本会下载并解压 libvpx 1.14.1、LAME 3.100、libogg 1.3.5、libvorbis 1.3.7、Kvazaar 2.3.1 到 `third_party/`，构建后输出到 `prebuilt/<ABI>/{vpx,lame,ogg,vorbis,kvazaar}`。
- 该步骤需要 `curl`、`tar`、`make`、`cmake`、`ninja`、`pkg-config` 以及可用网络。

### 3. 构建完整版 FFmpeg

确认外部依赖与 `prebuilt/universal` 就绪后执行：

```bash
ABI=arm64-v8a bash build_ffmpeg_ohos.sh
```

如果遇到汇编（asm）相关编译错误，可禁用汇编后重新构建：

```bash
DISABLE_ASM=1 ABI=arm64-v8a bash build_ffmpeg_ohos.sh
```

产物同样输出到 `include/`、`libs/<ABI>/` 与 `prebuilt/<ABI>/ffmpeg/`。

## 七、原生构建目录与产物

所有脚本都在 `entry/src/main/cpp` 目录下工作，主要目录如下（全部被 `.gitignore` 忽略，不会入库）：

```text
entry/src/main/cpp/
├─ third_party/            # fetch_sources.sh 与外部依赖下载的源码
├─ build/                  # 各库编译中间文件
├─ prebuilt/
│  ├─ <ABI>/               # openh264 / aom / vpx / lame / ogg / vorbis / kvazaar / ffmpeg
│  └─ universal/           # 需自行准备的 OpenSSL / Opus / dav1d 预编译包
├─ libs/
│  └─ <ABI>/               # CMake 最终链接使用的静态库（libavformat.a 等）
├─ include/                # FFmpeg 头文件（libavformat/avformat.h 等）
├─ CMakeLists.txt          # 原生桥接层构建入口
├─ ffmpeg_bridge.cpp       # 真实 FFmpeg 桥接实现
└─ ffmpeg_stub.cpp         # 找不到 FFmpeg 时的桩实现
```

## 八、清理与重建

- 只清理编译中间文件：删除 `entry/src/main/cpp/build/` 后重新执行对应脚本。
- 彻底重建某个库：删除对应的 `prebuilt/<ABI>/<库名>/` 产物，再按顺序重新执行脚本。
- 强制重新拉取源码：删除 `entry/src/main/cpp/third_party/` 下对应目录，再执行 `bash fetch_sources.sh`（已存在目录会被跳过）。
- 清理 `libs/<ABI>/` 与 `include/` 后需要重新执行 FFmpeg 构建脚本。
- **注意**：`prebuilt/universal/` 是自行准备的预编译包；清理整个 `prebuilt/` 会把它一起删除，请先确认可以重新获取。
- DevEco Studio 侧如遇到缓存问题，可使用 Clean Project 后重新构建。

## 九、ABI 与设备/模拟器

- `entry/build-profile.json5` 中：
  - debug 构建包含 `arm64-v8a`、`x86_64` 两个 ABI；
  - release 构建仅包含 `arm64-v8a`。
- 真机通常只需要构建 `arm64-v8a` 的原生库。
- 如果要在 x86_64 模拟器上使用原生媒体能力，把脚本的 `ABI` 改为 `x86_64` 并重新构建对应库（完整版还需要 x86_64 的 `prebuilt/universal` 目录）。
- 如果某个 ABI 没有对应的 FFmpeg 静态库，CMake 会为该 ABI 回退到 `ffmpeg_stub.cpp`；这不一定导致构建失败，但该 ABI 不具备原生媒体能力。

## 十、macOS 与 Linux 说明

当前 `entry/src/main/cpp/*.sh` 与 `toolchains/*.cmake` 按 Windows + DevEco Studio 路径编写（包含 `.exe` 与 Windows 路径约定），**macOS / Linux 暂未适配**。非 Windows 环境可以：

- 使用方案 A（Stub）直接构建；
- 或自行调整脚本中的编译器/NDK 路径与工具名后再构建。

## 相关文档

- [README](../README.md)
- [AI 辅助开发环境搭建指南](AI_SETUP.md)
- [签名配置指南](SIGNING.md)
- [常见问题与排错](FAQ.md)
