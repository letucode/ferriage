# AI 辅助开发环境搭建指南

本文教你如何让 AI 编程助手一步一步带你完成 Ferriage 的开发环境搭建、运行与排错。

- 第一次接触 HarmonyOS、不清楚该装什么软件时，从这个文档和 [README](../README.md) 开始即可。
- AI 只是助手：它可以帮你做只读检查、解释报错、给出下一步命令；**安装软件、改系统设置、删除文件、提交代码前请自己确认**。
- 仓库里的权威信息以文档和脚本为准：[README](../README.md)、[原生媒体依赖构建](BUILD_NATIVE.md)、[签名配置指南](SIGNING.md)、[常见问题与排错](FAQ.md)。

## 目录

1. [适用方式](#一适用方式)
2. [安全红线（先读）](#二安全红线先读)
3. [推荐协作流程](#三推荐协作流程)
4. [总提示词（完整版）](#四总提示词完整版)
5. [分阶段提示词](#五分阶段提示词)
6. [AI 常见错误提醒](#六ai-常见错误提醒)
7. [如何向 AI 反馈终端输出](#七如何向-ai-反馈终端输出)
8. [完成标准](#八完成标准)

## 一、适用方式

### 方式 A：使用能读取本仓库的 AI 编程助手 / Agent

例如 DevEco Code、Cursor、Claude Code、GitHub Copilot 等支持本地仓库的助手：

1. 在助手中打开本仓库根目录（包含 `README.md`、`build-profile.json5` 的目录）。
2. 复制本文的[总提示词](#四总提示词完整版)发送给 AI。
3. 如果 AI 可以执行终端命令，要求它先只读检查；安装、删除、修改系统设置前必须征得你的同意。
4. 每完成一步，确认结果后再让 AI 继续下一步。

### 方式 B：使用网页聊天 AI

如果 AI 不能读取本地仓库：

1. 把总提示词粘贴给 AI，并补充你的系统版本和已安装软件情况。
2. 当 AI 需要了解项目细节时，把相关文档内容粘贴给它（优先 `README.md` 与 `docs/FAQ.md`）。
3. 自己执行 AI 给出的命令，把完整终端输出贴回给 AI；不要贴口令、私钥、证书内容。
4. 涉及安装软件、修改环境变量、删除文件时，先让 AI 解释原因再决定是否执行。

> 推荐路线：先按**方案 A（Stub 构建）**跑通应用；确认环境和签名都正常后，再按需让 AI 指导方案 B / C 的原生 FFmpeg 编译。

## 二、安全红线（先读）

- **不要向 AI 提供**：密钥库口令、密钥口令、私钥内容、完整证书文件、华为账号密码等敏感信息。
- **只读检查优先**：让 AI 先输出检查命令，确认输出后再让它给下一步；不要一上来就让 AI 自动改系统。
- **安装/修改前确认**：安装软件、修改系统环境变量（如 `OHOS_NDK`）、删除/清理目录、改动配置文件前，必须让 AI 解释目的与影响。
- **不要执行破坏性命令**：尤其是 AI 给出的 `git clean -fdX`、`git reset --hard`、`rm -rf` 等；这些可能删除未备份的签名材料或代码。确实需要清理时，先备份并逐条确认。
- **不要提交签名材料**：`.sign/`、`signature/`、`*.p12`、`*.cer`、`*.p7b`、`*.csr`、`local.properties` 以及 `build-profile.json5` 中的本机签名配置都不要提交。
- **核实 AI 的说法**：下载地址以官方页面为准；DevEco 菜单名称、脚本名称与参数以仓库文档、`entry/src/main/cpp/*.sh` 和实际界面为准，不要照抄 AI 编造的内容。
- **不要向公共聊天粘贴**：公司内部资料、个人证书、本机绝对路径中的用户名等敏感信息。

## 三、推荐协作流程

| 步骤 | 你做什么 | 完成标志 |
| --- | --- | --- |
| 0. 选择方式 | 用能读取仓库的 Agent，或把总提示词粘贴到网页 AI | AI 明确表示遵循“一次一步、先只读、先确认”规则 |
| 1. 只读环境体检 | 发送[提示词 1](#提示词-1只读环境体检) | AI 给出“项目 / 状态 / 版本或路径 / 下一步”的体检表 |
| 2. 补齐基础环境 | 按体检结果安装 DevEco Studio、HarmonyOS SDK、NDK、Git、ohpm 等 | `ohpm` 可用；SDK 下能找到 `default/openharmony/native` 与 `clang.exe` |
| 3. 方案 A 跑通 | 发送[提示词 3](#提示词-3方案-a-跑通应用)，按 README 4 步打开工程、自动签名、构建运行 | 应用能安装并启动，或成功生成 HAP |
| 4. 提交前检查 | `git status --short`、`git diff -- build-profile.json5`，有本机签名配置就还原 | 工作区没有签名配置与签名文件改动 |
| 5. 报错排查 | 用[提示词 4](#提示词-4报错排查模板) 把完整报错贴给 AI，先查 FAQ | 报错被定位并解决，未执行破坏性命令 |
| 6. 可选：原生编译 | 按需发送[提示词 5](#提示词-5可选方案-b-裁剪版-ffmpeg-环境) 或[提示词 6](#提示词-6可选方案-c-完整版-ffmpeg-环境) | `include/`、`libs/<ABI>/` 出现 FFmpeg 头文件与静态库 |

> 建议每一步完成后都停下来确认结果，再进入下一步；不要让 AI 一次性把所有步骤自动执行完。

## 四、总提示词（完整版）

把下面整段复制给 AI（网页聊天 AI 同样适用）：

```text
你是一名耐心、严谨的 HarmonyOS 开发环境搭建助手。请帮助我在 Windows 上从零搭好开发环境，并运行当前仓库中的 Ferriage 项目。

【项目事实】
- 项目：Ferriage，HarmonyOS Stage 模型应用，ArkTS + C++ 原生桥接，应用包名 com.ferriage.app。
- 构建配置：compileSdkVersion 与 targetSdkVersion 为 26.0.1，compatibleSdkVersion 为 6.1.1(24)，runtimeOS 为 HarmonyOS。
- 仓库文档：README.md、docs/AI_SETUP.md、docs/BUILD_NATIVE.md、docs/SIGNING.md、docs/FAQ.md；请先阅读相关文档，命令与脚本参数以仓库文档和脚本为准，不要编造。
- 构建方式：DevEco Studio（推荐）或命令行 devecocli build；依赖安装使用 ohpm install --all（不是 npm / yarn）。
- 我的目标：先按方案 A（Stub 构建，不编译 FFmpeg）跑通应用；原生媒体构建（方案 B / C）稍后再做。
- 原生编译仅适配 Windows + Git Bash（或 MSYS2 bash）；原生脚本位于 entry/src/main/cpp。
- DevEco 自动签名会改写被 Git 跟踪的 build-profile.json5 并生成本地签名材料；提交前必须还原；.sign/、signature/、*.p12、*.cer、*.p7b、*.csr、local.properties 均不可提交。

【协作规则】
1. 一次只给我一个步骤；每步请按“目的 -> 操作/命令 -> 预期结果 -> 失败时下一步”的格式输出，等我贴回结果后再继续。
2. 只读检查优先；安装软件、修改系统环境变量、删除/清理文件前必须先解释并征得我同意。
3. 不要向我索要口令、私钥、证书内容或账号密码，我也不会提供；不要建议我把这些内容粘贴到对话里。
4. 不要建议提交签名材料或 build-profile.json5 中的签名配置；不要建议执行 git add -f、git clean -fdX、git reset --hard 或递归删除签名/备份目录。
5. 不要编造 DevEco Studio 菜单名称、脚本名称、脚本参数或下载地址；下载安装包必须以官方页面为准。
6. 使用中文回答，命令按 Windows 环境说明；如果我已安装某项工具，请先检查，不要让我重复安装。

现在请先做只读环境体检，不要修改任何文件或系统设置：检查操作系统版本、是否已安装 DevEco Studio、HarmonyOS SDK 与 NDK 路径（NDK 应位于 SDK 的 default/openharmony/native）、ohpm、Git 等，并用表格告诉我：项目 / 状态 / 版本或路径 / 下一步建议。
```

## 五、分阶段提示词

### 提示词 1：只读环境体检

在第 1 步使用，只检查不改动：

```text
请先做只读环境体检，不要安装或修改任何东西。请检查并输出表格：操作系统版本、是否安装 DevEco Studio、HarmonyOS SDK/NDK 路径（确认是否存在 default/openharmony/native 以及 llvm/bin/clang.exe）、ohpm、Git；另外检查这些原生命令是否存在：python、meson、ninja、make、pkg-config、cmake。表格列为：项目 / 状态（已安装/缺失）/ 版本或路径 / 下一步建议。最后只告诉我下一步最该做的一件事。
```

### 提示词 2：安装 / 补全基础环境

确认缺失项后使用；要求一次只装一项：

```text
根据刚才的体检结果，请帮我补齐基础环境。要求：
1. 一次只装一个软件或做一项配置，先说明目的、下载来源的官方页面类型和验证命令，等我确认后再进行下一步。
2. 优先用 DevEco Studio 自带的 SDK Manager 安装 HarmonyOS SDK 与 NDK，并告诉我如何在 DevEco Studio 中查看 SDK 路径。
3. 需要把 ohpm 或其他命令行工具加入 PATH 时，请按 Windows 环境给出具体步骤和验证命令。
4. 每完成一步，给出验证命令和预期输出；不要修改项目源码，不要删除任何文件。
现在请先告诉我第一步要装什么、如何验证。
```

### 提示词 3：方案 A 跑通应用

基础环境就绪后使用：

```text
基础环境检查通过，现在请按仓库 README.md 的“5 分钟跑通应用（方案 A：Stub 构建）”一步一步带我跑通。要求：
1. 同时给出 DevEco Studio 界面操作与命令行方式（如 ohpm install --all、devecocli build），并提醒我菜单名可能随版本不同。
2. 一次只给一步，等我反馈结果后再继续；步骤包括打开工程/安装依赖、自动签名、构建运行、提交前检查。
3. 自动签名后提醒我检查 build-profile.json5，提交前还原本机签名配置；不要建议提交签名材料。
4. 遇到报错时，请先阅读 docs/FAQ.md 中的相关条目，再给我一个可验证的下一步。
现在请先告诉我第一步该做什么。
```

### 提示词 4：报错排查模板

遇到报错时使用（把输出粘贴到尖括号位置，并先隐去口令/账号等敏感信息）：

```text
我遇到了一个报错，请帮我排查。我执行了：<命令或界面操作>
完整输出如下（已隐去口令和个人敏感信息）：
<粘贴完整终端输出或报错截图文字>
我期望的结果是：<期望结果>
我已经尝试过：<已尝试的步骤>
请先阅读 docs/FAQ.md 中相关条目，再按以下要求回答：
1. 先用一句话复述你理解的错误原因，并说明依据；
2. 只给出一个最可能的检查或修复步骤（一个命令/一个界面操作），告诉我预期的成功输出；
3. 如果需要安装软件、删除文件或修改系统设置，必须先征得我同意；
4. 不要建议 git clean -fdX、git reset --hard、git add -f 等破坏性操作。
```

### 提示词 5（可选）：方案 B 裁剪版 FFmpeg 环境

需要原生媒体能力、且只做裁剪版时使用：

```text
我想在本机搭建并编译方案 B（裁剪版 FFmpeg）的原生媒体依赖。请先阅读 docs/BUILD_NATIVE.md，然后一步一步指导我：
1. 先检查 Git Bash/MSYS2、git、Python 3、Meson、Ninja、make、pkg-config 是否可用，并告诉我缺失项的安装建议（安装前先征得我同意）。
2. 指导我在 Git Bash 中设置 OHOS_NDK（指向 SDK 的 default/openharmony/native）并校验 clang.exe 路径；路径使用 Windows 形式并加引号，不要让我重复安装已有工具。
3. 按顺序执行：bash fetch_sources.sh → ABI=arm64-v8a bash build_openh264_ohos.sh → ABI=arm64-v8a bash build_aom_ohos.sh → ABI=arm64-v8a bash build_ffmpeg_trimmed.sh；默认只构建 arm64-v8a，除非我说明需要 x86_64 模拟器。
4. 一次只给一条命令，给出预期输出与失败时检查项；未经我同意不要修改仓库脚本。
现在请先做只读检查并告诉我缺什么。
```

### 提示词 6（可选）：方案 C 完整版 FFmpeg 环境

只有在已准备或计划准备 OpenSSL、Opus、dav1d 预编译包时使用：

```text
我想搭建方案 C（完整版 FFmpeg）的原生环境。请先阅读 docs/BUILD_NATIVE.md 的相关章节，然后一步一步指导我：
1. 检查 entry/src/main/cpp/prebuilt/universal/ 下是否已有 openssl、opus、dav1d 的 arm64 目录结构（include、lib/*.a、lib/pkgconfig/*.pc）；如果没有，先停下来告诉我缺少什么，不要编造下载地址，并提醒我可以改用方案 B 或方案 A。
2. 确认外部依赖：在 Git Bash 执行 bash build_external_deps_ohos.sh arm64-v8a（注意它使用位置参数，不是 ABI= 前缀；需要两个 ABI 才用 both）。
3. 执行 ABI=arm64-v8a bash build_ffmpeg_ohos.sh；若遇到汇编报错，再尝试 DISABLE_ASM=1 ABI=arm64-v8a bash build_ffmpeg_ohos.sh。
4. 一次只给一步并给出验证命令；不要擅自修改脚本或删除目录。
现在请先帮我检查 prebuilt/universal 与外部依赖工具是否就绪。
```

## 六、AI 常见错误提醒

AI 有时会给出与本项目无关或危险的命令，请对照下面几条核对：

- **技术栈搞错**：这是 HarmonyOS 应用，不是 Android、iOS 或 Flutter。不要安装 Android Studio、Xcode、Flutter 等无关工具。
- **包管理器搞错**：本项目依赖使用 `ohpm`，不要用 `npm` / `yarn` 安装项目依赖。
- **平台搞错**：原生编译脚本只适配 Windows + Git Bash/MSYS2，不要直接在 Linux/macOS 按原命令执行。
- **脚本参数搞错**：`build_external_deps_ohos.sh` 用位置参数（`arm64-v8a` / `x86_64` / `both`，默认 `both`），其他原生脚本用 `ABI=...` 环境变量；`DISABLE_ASM=1` 仅用于完整版 FFmpeg。
- **编造内容**：AI 可能编造 DevEco 菜单名、脚本名、项目不存在的文件或下载地址；请以 `entry/src/main/cpp/*.sh`、仓库文档和官方页面为准。
- **签名相关误操作**：不要提交 `.sign/`、`signature/`、`.p12`/`.cer`/`.p7b`/`.csr`、`local.properties`；DevEco 自动签名改写 `build-profile.json5` 后，提交前要还原（`git checkout -- build-profile.json5`）。不要执行 `git add -f`。
- **破坏性清理**：不要执行 `git clean -fdX`（会删除被忽略的签名材料与本地配置）、`git reset --hard`、`rm -rf` 等，除非你已完全理解并做好备份。
- **敏感信息**：不要向 AI 发送口令、私钥、完整证书、华为账号密码或公司内部资料。

## 七、如何向 AI 反馈终端输出

把命令输出贴回给 AI 时，尽量包含完整上下文，并先隐去敏感信息：

```text
我执行了：<命令>
完整输出如下（已隐去口令、账号、个人路径等敏感信息）：
<粘贴完整终端输出>
我期望的结果是：<期望结果>
我已经尝试过：<之前的步骤>
请先阅读 docs/FAQ.md 中的相关条目，说明原因，并只给出下一步一个可验证的命令或界面操作；如果需要安装/删除/修改系统，请先征得我同意。
```

小技巧：

- 不要只贴最后一行报错，尽量提供完整命令与前后文。
- 如果输出里有本机用户名路径、证书路径、口令等，先打码或删除再粘贴。
- 每改一个变量就验证一次，不要同时执行多条不确定的命令。

## 八、完成标准

- [ ] 方案 A：DevEco Studio 能打开工程并完成 Sync，签名配置完成，应用能运行或成功构建 HAP。
- [ ] `git status --short` 不包含 `.sign/`、`signature/`、证书/密钥文件或 `local.properties`。
- [ ] `git diff -- build-profile.json5` 为空，或已自动签名配置已还原。
- [ ] 遇到报错时先查阅了 [docs/FAQ.md](FAQ.md)，且未执行破坏性命令。
- [ ] （可选）方案 B / C：脚本按顺序执行成功，`entry/src/main/cpp/include/libavformat/avformat.h` 与 `entry/src/main/cpp/libs/<ABI>/libavformat.a` 已生成。

## 相关文档

- [README](../README.md)
- [原生媒体依赖构建](BUILD_NATIVE.md)
- [签名配置指南](SIGNING.md)
- [常见问题与排错](FAQ.md)
