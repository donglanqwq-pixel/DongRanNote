# 冬冉Note：iOS 手动签名前的构建产物

本项目不自动签名、不上传 App Store，也不索取 Apple ID、证书密码或私钥。

仅仓库所有者可在 GitHub Actions 中手动运行 [未签名 IPA 工作流](../.github/workflows/unsigned-ipa.yml)。选择 **Run workflow** 和要构建的分支。推送、标签、拉取请求以及其他工作流均不会构建 IPA。

工作流使用 macOS 15、Xcode 26.3（17C529）、Flutter 3.50.0、Python 3.12.10、CMake 4.5.1 和 Ninja 1.13.2。找不到指定 Xcode 时，工作流会在下载依赖前停止。构建工具安装在当前任务的虚拟环境中。

Flutter 依赖以 `pubspec.lock` 为准。构建前将 [Swift 依赖锁](../ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved) 同步到 Xcode 工程和工作区两个入口。配置后和编译后都核对实际依赖的提交号。升级插件时，请在 Mac 上确认新的解析结果，连同依赖锁一起提交。

运行成功后，在这次运行的 **Artifacts** 中下载 `dongran-note-ios-unsigned`。

包内的 `DongRanNote-unsigned.ipa` 是 **手动签名输入**，不是已签名安装包；
不能直接点开安装。解压 artifact 外层 ZIP 后，保留 IPA 原文件。

构建失败时，先看失败步骤的日志，再下载 `dongran-note-ios-diagnostics`（保留 7 天）。`configure.log` 记录 Xcode 配置和依赖解析，`compile.log` 记录 Flutter 与 Xcode 编译，`sdk-build.log` 记录 GlobalSend 原生构建，`package.log` 记录导出与封装检查。只收集已生成的日志，过滤环境变量导出行和常见凭据。若在检出或准备工具前失败，直接查看 Actions 步骤输出。

## 校验与状态

`DongRanNote-unsigned.ipa.sha256` 保存摘要；`.ipa.json` 记录构建提交、
Bundle ID、版本和大小。macOS/Linux 可用 `shasum -a 256 -c ...ipa.sha256`
核对。Windows 可用 `Get-FileHash ...ipa -Algorithm SHA256` 比对。

从桌面源码 ZIP 在 Mac 本地构建时，保留项目根目录的 `MANIFEST.json`。没有明确的构建提交时，封装工具把源码包原名记为 `source_archive`、基线提交记为 `source_base_commit`。工作区可能包含未提交的改动，因此 `source_commit` 仍为 `unknown`。Actions 构建继续记录实际检出的提交。

工作流要求 Bundle ID 为 `com.donglan.dongrannote`，版本与构建号取自当前提交的 `pubspec.yaml`。打包前和封装后均核对这些字段、主程序执行权限及每个 Mach-O 切片的真机平台。支持单架构和多切片 ARM64，拒绝混入模拟器。上传前还会检查归档完整性、Flutter 资源和 SDK 导出。

模拟器 XCTest 独立运行。需要验证原生桥时，在 Mac 上执行 `bash tool/verify_ios_native.sh`。

## 手动签名

新版使用 Bundle ID `com.donglan.dongrannote`。旧版若使用其他标识，请先导出备份；新版无法直接读取旧应用的私有资料库。
选择自己的有效签名身份和覆盖所需设备的 provisioning profile；
签名工具必须正确处理嵌套 frameworks、主程序、entitlements 和描述文件。
若必须改 Bundle ID，需确保签名配置和数据迁移策略同步调整。
本项目没有代替用户接受任何开发者协议或自动配置开发者账号。

不要向外部聊天室、公开仓库或开发助手发送 Apple ID 密码、签名私钥、
证书密码或带凭证的配置文件。由你在自己的签名环境中完成签名与安装。

## 可复现命令（macOS / Xcode）

先准备 [Apple SDK 构建工具](SYNC_APPLE_INTEGRATION.md#mac-构建与验收条件)。以下命令也适用于不含 Git 历史的源码包。

```sh
flutter pub get --enforce-lockfile
flutter build ios --release --no-codesign --no-pub
python3 tool/package_unsigned_ios.py \
  --app build/ios/iphoneos/Runner.app \
  --expected-bundle-id com.donglan.dongrannote \
  --expected-version "$(awk '/^version:/ {print $2}' pubspec.yaml)" \
  --output build/ios/DongRanNote-unsigned.ipa
python3 tool/check_ios_ipa.py build/ios/DongRanNote-unsigned.ipa
```

模拟器测试仅使用本地 ad-hoc 身份（`-`）启动测试宿主，不使用开发者证书。
这不改变之前构建的 iPhoneOS release / IPA，它们仍未进行安装用签名。
10 项命令契约测试使用模拟命令，验证失败传播与执行顺序，不等同于 XCTest。
