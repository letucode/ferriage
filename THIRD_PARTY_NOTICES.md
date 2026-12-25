# 第三方组件与许可声明

本项目自身代码以 Apache License 2.0 发布（见 `LICENSE`）。应用构建时还会获取并静态链接以下第三方开源组件；各组件的著作权与许可归其各自作者所有，具体条款以组件上游发布的许可证文本为准。

| 组件 | 版本（以构建脚本为准） | 许可证 | 源码 / 上游地址 | 用途 |
| --- | --- | --- | --- | --- |
| FFmpeg | n7.1.5 | LGPL-2.1-or-later（构建时关闭 GPL 组件） | https://github.com/FFmpeg/FFmpeg | 媒体解码、转码与封装处理 |
| openh264 | v2.6.0 | BSD-2-Clause | https://github.com/cisco/openh264 | H.264 编解码 |
| libaom | v3.9.1 | BSD-2-Clause | https://aomedia.googlesource.com/aom | AV1 编解码 |
| libvpx | v1.14.1 | BSD-3-Clause | https://github.com/webmproject/libvpx | VP8 / VP9 编解码 |
| LAME (libmp3lame) | 3.100 | LGPL-2.1 | https://downloads.sourceforge.net/project/lame/lame/3.100/ | MP3 编码 |
| libogg | 1.3.5 | BSD-3-Clause | https://downloads.xiph.org/releases/ogg/ | Ogg 容器解析 |
| libvorbis | 1.3.7 | BSD-3-Clause | https://downloads.xiph.org/releases/vorbis/ | Vorbis 音频编解码 |
| Kvazaar | v2.3.1 | LGPL-2.1 | https://github.com/ultravideo/kvazaar | HEVC 编码 |
| OpenSSL | 由本地预编译依赖提供 | Apache-2.0 | https://www.openssl.org/source/ | FFmpeg TLS/加密支持 |
| Opus | 由本地预编译依赖提供 | BSD-3-Clause | https://opus-codec.org/ | Opus 音频编解码 |
| dav1d | 由本地预编译依赖提供 | BSD-2-Clause | https://code.videolan.org/videolan/dav1d | AV1 解码 |

## 获取与重建

- FFmpeg、openh264、libaom 由 `entry/src/main/cpp/fetch_sources.sh` 按上述版本拉取。
- libvpx、LAME、libogg、libvorbis、Kvazaar 及预编译依赖由 `entry/src/main/cpp/build_external_deps_ohos.sh` 等脚本准备。
- 各依赖的静态库与头文件不纳入本仓库（见 `.gitignore`），构建方法见 `README.md`。

## LGPL 合规说明

- FFmpeg、LAME、Kvazaar 等 LGPL 组件以静态库方式链接进原生库。依据 LGPL 许可证要求，若分发二进制产物，需向接收者提供对应组件源码或可重新链接的目标文件/构建方式。
- 本仓库已提供源码获取脚本、构建脚本与源码版本信息，可用于重新构建对应组件与原生库。
- 如你分发本应用的二进制版本，请自行确保满足 LGPL 及其他第三方许可证的全部义务，包括提供许可证文本与源码获取渠道。

## 其他

- 应用内“开源许可”页面与本文件内容可能存在展示差异，以本文件及组件上游许可证为准。
- Nextcloud 名称与图标商标归 Nextcloud GmbH 所有；本应用为独立第三方客户端，与 Nextcloud GmbH 无隶属关系。
