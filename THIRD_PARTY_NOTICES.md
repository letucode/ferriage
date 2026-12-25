# 第三方组件与许可声明

本项目自身代码以 Apache License 2.0 发布（见 `LICENSE`）。构建时还会获取并静态链接以下第三方开源组件；各组件的著作权与许可归其各自作者所有，具体条款以组件上游发布的许可证文本为准。

| 组件 | 版本（以构建脚本为准） | 许可证 | 源码 / 上游地址 | 用途 |
| --- | --- | --- | --- | --- |
| FFmpeg | n7.1.5（`fetch_sources.sh`） | LGPL-2.1-or-later（`--disable-gpl`、`--disable-nonfree`） | https://github.com/FFmpeg/FFmpeg | 媒体解码、转码与封装处理 |
| openh264 | v2.6.0（`fetch_sources.sh`） | BSD-2-Clause | https://github.com/cisco/openh264 | H.264 编解码 |
| libaom | v3.9.1（`fetch_sources.sh`） | BSD-2-Clause | https://aomedia.googlesource.com/aom | AV1 编解码 |
| libvpx | v1.14.1（`build_external_deps_ohos.sh`） | BSD-3-Clause | https://github.com/webmproject/libvpx | VP8 / VP9 编解码 |
| LAME (libmp3lame) | 3.100（`build_external_deps_ohos.sh`） | LGPL-2.1 | https://downloads.sourceforge.net/project/lame/lame/3.100/ | MP3 编码 |
| libogg | 1.3.5（`build_external_deps_ohos.sh`） | BSD-3-Clause | https://downloads.xiph.org/releases/ogg/ | Ogg 容器解析 |
| libvorbis | 1.3.7（`build_external_deps_ohos.sh`） | BSD-3-Clause | https://downloads.xiph.org/releases/vorbis/ | Vorbis 音频编解码 |
| Kvazaar | v2.3.1（`build_external_deps_ohos.sh`） | LGPL-2.1 | https://github.com/ultravideo/kvazaar | HEVC 编码 |
| OpenSSL | 本地预编译包（版本由环境决定） | Apache-2.0 | https://www.openssl.org/source/ | FFmpeg TLS/加密支持 |
| Opus | 本地预编译包（版本由环境决定） | BSD-3-Clause | https://opus-codec.org/ | Opus 音频编解码 |
| dav1d | 本地预编译包（版本由环境决定） | BSD-2-Clause | https://code.videolan.org/videolan/dav1d | AV1 解码 |

## 获取与重建

- FFmpeg、openh264、libaom 由 `entry/src/main/cpp/fetch_sources.sh` 按上述版本拉取。
- libvpx、LAME、libogg、libvorbis、Kvazaar 由 `entry/src/main/cpp/build_external_deps_ohos.sh` 构建；该脚本会从 `entry/src/main/cpp/prebuilt/universal/` 读取 OpenSSL、Opus、dav1d 的预编译包。
- FFmpeg 提供完整版（`build_ffmpeg_ohos.sh`）与裁剪版（`build_ffmpeg_trimmed.sh`）；裁剪版仅依赖 openh264 与 libaom。两个脚本均以 `--disable-gpl --disable-nonfree` 配置，不启用 GPL/nonfree 组件。
- 各依赖的静态库与头文件不纳入本仓库（见 `.gitignore`），构建方法见 `README.md`。

## LGPL 合规说明

- FFmpeg、LAME、Kvazaar 等 LGPL 组件以静态库方式链接进原生库。依据 LGPL 许可证要求，若分发二进制产物，需向接收者提供对应组件源码或可重新链接的目标文件/重建方式，并随附相应许可证文本。
- 本仓库提供源码获取脚本、构建脚本与源码版本信息，便于重建对应组件与原生库；但源码仓库本身不等于自动满足二进制分发的全部合规义务。
- 本文件仅作组件索引与声明，不构成法律意见；分发二进制版本前请自行确认 LGPL 及其他第三方许可证的全部义务。

## 其他

- 本文件为仓库及分发物料中的第三方组件与许可声明；如其他渠道另有展示，以本文件及组件上游许可证为准。
- Nextcloud 名称与图标商标归 Nextcloud GmbH 所有；本应用为独立第三方客户端，与 Nextcloud GmbH 无隶属关系。
