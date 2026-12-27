# iOS／iPadOS SDK 接入

## 当前状态

0.4.2+82 已撤除笔记库同步，保留本地笔记、自动快照、导入导出和完整备份恢复。跨设备交付使用用户主动发送的截图或文件，不会自动合并另一台设备的笔记库。

升级后首次启动会自动清理旧共享 journal、同步附件、旧记录及旧待发；未清理完的项目在后续启动重试。账号、安装身份、本地笔记和备份保留。新的普通文件任务独立存放在 `file-delivery-v1`，不恢复旧共享队列。

GlobalSend Apple SDK 仍为账号、身份和主动文件发送提供原生支持，不能因撤除笔记库同步而移除 Apple 静态库、HTTPS 离线依赖、Runner 桥接或链接检查。Apple 构建及真机运行需要单独验收。

## Mac 构建与验收条件

在 Mac 上使用 Flutter 3.50.0、完整 Xcode 26+（部署下限仍为 iOS 15）、CMake 3.22+、Ninja 和 Python 3.9+。如工具未装齐，可用 Homebrew 安装缺失项：`brew install cmake ninja python`。选择完整 Xcode 并完成首次启动后，在解压的项目根目录执行：

```sh
flutter pub get
flutter build ios --release --no-codesign
```

也可在 Xcode 中直接构建 Runner。**Build GlobalSend SDK** 从随包源码编译 curl、Mbed TLS 和 GlobalSend 的正式静态库目标 `globalsend_apple_archive_inputs`。真机和 IPA 只构建 iPhoneOS arm64；选择模拟器时才构建模拟器 arm64／x86_64。两种产物在 `build/apple-sync/<平台>/` 下分别缓存。更换源码包、构建脚本或 Xcode 后自动重建。

只有手动运行 `python3 -B tool/prepare_apple_sync.py --source-archive <源码包路径> --build-sdk` 才会打包双平台 XCFramework。Note 的两种构建入口都不调用 SDK 的验收脚本，也不编译其 Swift、HTTPS 或其他测试程序。

Debug、Profile 与 Release 均使用 `ios/Flutter/NoteSyncSDK.xcconfig`，根据 `PLATFORM_NAME` 选择静态库，保留 FFI 导出。**Verify GlobalSend SDK** 在链接后对 Runner 每个架构运行 `xcrun nm`，缺少关键符号直接停止构建。构建日志及导出记录见 `build/apple-sync/sdk-build.log` 和 `build/apple-sync/runner-symbols.json`。若只需检查源码库存，运行 `python3 tool/prepare_apple_sync.py --check-bundle`。

真机验收还需检查本地网络授权、Keychain、系统 TLS、笔记与附件收发、冷恢复及 engine 退出。IPv4 组播受 Apple 签名授权限制，独立登录不依赖组播。
