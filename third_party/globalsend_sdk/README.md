# GlobalSend SDK 交付件

Windows、Android、Apple 与公共 Dart 绑定当前使用 ABI 1.134。Windows、Android 与 Dart 来源见 `origin.json`，Windows 原生能力见 `windows/candidate.json`。

Note 仅用 SDK 管理账号、选择接收方和发送用户指定的截图或文件。主动发送和续传使用同一个 `file-delivery-v1` 任务库与 `RuntimeDispatcher`。笔记保存不启动网络任务。见[文件发送说明](../../docs/SYNC_FILE_DELIVERY.md)。

- `dart/`：正式薄绑定，项目路径依赖。
- `windows/globalsend_sdk.dll`：Windows x64 核心，runner 安装到可执行文件旁。
- `android/globalsend_connected_provider.aar`：由 Gradle 打包的 Android SDK。Java 借用原 Dart center／store；Activity 重挂复用原 engine，真正销毁时先排空再释放同一 scope。
- `android/arm64-v8a/`：AAR 配套核心、JNI 及 C++ runtime，供产物核对和既有打包入口使用。
- `licenses/`：交付件的第三方声明，原生平台在许可证列表展示。

更新时运行项目 `tool/import_globalsend_sdk.ps1`，明确提供 Windows ZIP 和 Android AAR，默认采用 Windows 包内的同版 Dart；先预览，再加 `-Execute`。配套 Dart 可通过 `-DartArchive` 从官方源码 ZIP 导入，或通过 `-DartPackageDirectory` 选择已解压包，两者互斥。导入不包含网络配置和设备身份。本批次使用 `-DartArchive` 指定 `GlobalSend-Dart-Runtime-1.134-directory-20261227-160318.zip`。

### Apple

Runner 构建时自动编译并链接 `apple/GlobalSend-AppleSDK-source.zip`。该包基于官方 `GlobalSend-AppleSDK-source-20261227-203928-134-fetch.zip`，保留离线构建所需的 curl 和 Mbed TLS 源码及 `apple_peer_tls.mm` 的显式类型修正。见 [Apple 构建说明](../../docs/SYNC_APPLE_INTEGRATION.md)。
