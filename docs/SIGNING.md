# 签名配置指南

本文介绍 Ferriage 在 DevEco Studio 中的签名配置方法，面向第一次构建 HarmonyOS 应用的开发者。

- 只按 README 的方案 A 跑通应用时，使用本文的“DevEco Studio 自动签名”即可。
- 本文不包含任何真实证书、口令或本机路径示例。

## 目录

1. [签名材料说明](#一签名材料说明)
2. [DevEco Studio 自动签名（推荐新手）](#二deveco-studio-自动签名推荐新手)
3. [手动配置签名](#三手动配置签名)
4. [发布签名](#四发布签名)
5. [签名安全与版本控制（重要）](#五签名安全与版本控制重要)
6. [常见签名问题](#六常见签名问题)

## 一、签名材料说明

将 HAP 安装到 HarmonyOS 设备通常需要有效签名，涉及以下材料（名称可能随 DevEco Studio 版本略有差异）：

| 材料 | 常见后缀 | 说明 |
| --- | --- | --- |
| 密钥库 | `.p12` | 保存签名私钥，需要保护，不能提交到仓库 |
| 证书 | `.cer` | 与私钥对应的证书 |
| Profile | `.p7b` | 调试或发布 Profile，需与包名匹配 |
| 密钥别名 | — | 密钥库中的私钥别名 |
| 密钥库口令 / 密钥口令 | — | 访问密钥库与私钥的口令 |
| 签名算法 | — | 例如 SHA256withECDSA |

本工程包名为 `com.ferriage.app`（见 `AppScope/app.json5`），签名 Profile 需与包名匹配。

## 二、DevEco Studio 自动签名（推荐新手）

1. 用 DevEco Studio 打开仓库根目录，等待 Sync 完成。
2. 登录华为账号（自动签名需要）。
3. 打开 `File -> Project Structure -> Signing Configs`（不同版本的菜单名称可能略有差异，以实际界面为准）。
4. 勾选自动生成签名（Automatically generate signature），按向导选择模块/设备并等待生成。
5. 等待 DevEco Studio 生成本地调试证书、Profile 与密钥库，并在 `build-profile.json5` 中写入签名配置。
6. 关闭设置窗口，回到工程点击 Run 运行，或执行构建。

自动签名完成后，本地通常会生成 `.sign/` 目录以及 `.p12`、`.cer`、`.p7b` 等文件；它们均已被 `.gitignore` 忽略，**不能提交到版本库**。

## 三、手动配置签名

如果你已有 `.p12`、`.cer`、`.p7b`，或需要配置正式签名：

1. 若还没有密钥库，可在 DevEco Studio 中通过 `Build -> Generate Key and CSR...`（菜单名称以实际版本为准）生成 `.p12` 与 `.csr`，再按证书申请流程获取 `.cer` 与 `.p7b`。
2. 打开 `File -> Project Structure -> Signing Configs`，新增一个签名配置。
3. 按界面填写：
   - 密钥库文件与密钥库口令；
   - 密钥别名与密钥口令；
   - 签名算法；
   - Profile 文件；
   - 证书文件。
4. 为需要构建的产品/模块选择对应的签名配置。
5. 重新构建 HAP。

## 四、发布签名

- 发布（release）构建应使用自己的发布证书与发布 Profile，**不要复用调试签名**。
- 发布证书与发布 Profile 需要通过华为开发者/应用市场相关流程申请，并确保 Profile 中的包名与 `com.ferriage.app` 一致。
- 本仓库不包含任何发布证书、发布 Profile 或签名配置。

## 五、签名安全与版本控制（重要）

DevEco Studio 自动签名会修改被 Git 跟踪的 `build-profile.json5`，其中可能包含本机绝对路径和口令字段；同时会在本地生成 `.sign/`、`.p12`、`.cer`、`.p7b` 等文件。

### 提交前必须检查

```bash
git status --short
git diff -- build-profile.json5
```

如果 `build-profile.json5` 只多出本机签名配置，请还原后再提交：

```bash
git checkout -- build-profile.json5
```

还原后下次构建可能需要重新配置签名，这是正常现象；可以在 DevEco Studio 中重新执行自动签名。

### 严禁提交的内容

- `.sign/`
- `signature/`
- `*.p12`、`*.cer`、`*.p7b`、`*.csr`、`*.keystore`、`*.jks`
- `local.properties`
- 任何包含真实口令、私钥或证书的文件与构建产物

`.gitignore` 已忽略上述内容，但仍需确认没有误用 `git add -f`。如果不慎把签名私钥或口令提交并推送到远程，应立即吊销并重新生成证书，而不是只删除工作区文件。

## 六、常见签名问题

- **构建或安装时提示签名信息不一致**：确认设备、构建模式（debug/release）与签名配置匹配，且证书和 Profile 在有效期内、Profile 包名与 `com.ferriage.app` 一致。如果设备上已有不同签名的同包名应用，请按正常应用管理流程处理（注意备份数据）后再安装。
- **Profile 过期或包名不匹配**：重新生成/申请与当前包名一致的 Profile，并在 Signing Configs 中重新选择。
- **提交前发现 `build-profile.json5` 有签名配置**：按上一节还原，不要提交。

更多应用构建与安装问题见 [常见问题与排错](FAQ.md)。

## 相关文档

- [README](../README.md)
- [AI 辅助开发环境搭建指南](AI_SETUP.md)
- [原生媒体依赖构建](BUILD_NATIVE.md)
- [常见问题与排错](FAQ.md)
