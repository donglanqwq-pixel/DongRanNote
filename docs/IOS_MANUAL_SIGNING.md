# 冬冉Note：iOS 手动签名前的构建产物

本项目不自动签名、不上传 App Store，也不索取 Apple ID、证书密码或私钥。

仅仓库所有者可在 GitHub Actions 中手动运行 [未签名 IPA 工作流](../.github/workflows/unsigned-ipa.yml)。选择 **Run workflow** 和要构建的分支。推送、标签、拉取请求以及其他工作流均不会构建 IPA。

运行成功后，在这次运行的 **Artifacts** 中下载 `dongran-note-ios-unsigned`。

包内的 `DongRanNote-unsigned.ipa` 是 **手动签名输入**，不是已签名安装包；
不能直接点开安装。解压 artifact 外层 ZIP 后，保留 IPA 原文件。

## 校验与状态

`DongRanNote-unsigned.ipa.sha256` 保存摘要；`.ipa.json` 记录构建提交、
Bundle ID、版本和大小。macOS/Linux 可用 `shasum -a 256 -c ...ipa.sha256`
核对。Windows 可用 `Get-FileHash ...ipa -Algorithm SHA256` 比对。

打包器检查 iPhoneOS 声明、ARM64 Mach-O 头、可执行权限和归档完整性，
保留包内安全符号链接，拒绝逃逸路径和签名私钥/描述文件。它不替代
Xcode 构建、代码签名验证、Simulator 测试或真机验收。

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
flutter pub get
flutter build ios --release --no-codesign
python3 tool/package_unsigned_ios.py \
  --app build/ios/iphoneos/Runner.app \
  --output build/ios/DongRanNote-unsigned.ipa
```

21 项打包器回归使用合成测试夹具，不应被写成 21 项 iOS 真机测试。

模拟器测试仅使用本地 ad-hoc 身份（`-`）启动测试宿主，不使用开发者证书。
这不改变之前构建的 iPhoneOS release / IPA，它们仍未进行安装用签名。
10 项命令契约测试使用模拟命令，验证失败传播与执行顺序，不等同于 XCTest。
