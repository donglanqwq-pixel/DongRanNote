# GlobalSend SDK 交付件

Windows、Android、Apple 与公共 Dart 绑定当前使用 ABI 1.134。Windows、Android 与 Dart 来源见 `origin.json`，Windows 原生能力见 `windows/candidate.json`。

Note 使用 `globalsend_runtime.dart` 的 `RuntimeSyncSession.bindExternal`、`withDispatcherIdle`、`targetReachability`、`syncDispatchChanges`、`runDeferredMaintenance`、`receiveDiscoveryTarget`、`signalNearby` 和 `signalDirectoryRefreshed`。本批次须用 `-DartArchive` 指定 `GlobalSend-Dart-Runtime-1.134-directory-20261227-160318.zip`。会话与普通文件调度共用原 store，不同时启动第二套执行者。接入合同见 [Apple 接入说明](../../docs/SYNC_APPLE_INTEGRATION.md)与[普通文件交付](../../docs/SYNC_FILE_DELIVERY.md)。

1.128 的 Windows `pumpFileDispatchWindowsWork` 可按原请求 ID 在独立执行者中推进普通文件，与同一 store 的同步交换并行；每次推进一步，仍须按重试与回执继续，并在关停时等待两路归还。Android 配套入口为 `AndroidBatchDispatcher.pumpFileWork`；Apple 配套入口为 `pumpAppleFileDispatchWork`。

1.127 在打开的 store 内复用批次元数据，避免查询进度时反复读取大正文，连接尚未建立时不再为每次调度读取正文。Windows 修复静默连接不按时超时的问题，Android 在读写有进展时续期，握手仍有上限。Apple 源码保留 apple_peer_tls.mm 的 dispatch_data_t 显式类型修正。

1.125 提供通用账号管理接口 `NativeCenterClient.accountAuthorizations` 与 `revokeAppAuthorization`。以调用方会话确定账号和应用，不能查看或撤销其他应用的授权。

1.126 新增可选安装最近活动查询：Note 在所有分页显式传 `accountAuthorizations(includeActivity: true, after: ...)`，读取 `NativeAppAuthorization.lastActiveAt`。中心借原请求按安装覆盖记录最近一次成功建立 SDK 会话或使用有效会话访问中心的 UTC 时间，不补历史、不保存轨迹；SDK 只读，Note 转本地时间，未知时隐藏，当前安装标为「本机」。后台联网也计入，该时间不表示在线或前台操作。旧请求与响应不变。GS 已于 2026-12-21 22:45 上线该接口。

- `dart/`：正式薄绑定，项目路径依赖。
- `windows/globalsend_sdk.dll`：Windows x64 核心，runner 安装到可执行文件旁。
- `android/globalsend_connected_provider.aar`：由 Gradle 打包的 Android SDK。Java 借用原 Dart center／store；Activity 重挂复用原 engine，真正销毁时先排空再释放同一 scope。
- `android/arm64-v8a/`：AAR 配套核心、JNI 及 C++ runtime，供产物核对和既有打包入口使用。
- `licenses/`：交付件的第三方声明，原生平台在许可证列表展示。

更新时运行项目 `tool/import_globalsend_sdk.ps1`，明确提供 Windows ZIP 和 Android AAR，默认采用 Windows 包内的同版 Dart；先预览，再加 `-Execute`。配套 Dart 可通过 `-DartArchive` 从官方源码 ZIP 导入，或通过 `-DartPackageDirectory` 选择已解压包，两者互斥。导入不包含网络配置和设备身份。

### 中继目标

从 1.124 起，`NativeBatchStore.waitingSyncRelayDetails` 一次读取同一待批准任务的令牌、批次 ID 和目标设备 ID。读取不触发中继。用户确认时只把原令牌交给 `approveSyncRelay`。

1.125 已包含 12 月 21 日 20:47–20:48 的 1.124 修正。它按批次与目标分别保存直连重试进度，批准一批不重置另一批。早一版同为 1.124，能显示目标，但多批发往同一离线设备时会互相覆盖重试进度。

### 中继签名与请求长度

1.121 已包含原先在 Note 1.120 交付件上单独应用的两项修正。直接导入整套官方产物，不再修改 AAR、JNI 或 DLL。

- Windows、Android、Apple 和 Dart 签名入口只对符合规定结构的中继接收与回执消息放宽签名长度，支持最大 1 MiB 的帧。普通身份消息仍限 64 KiB，安装密钥及调用方式不变。
- 生成中继请求后按同一 2 MiB 预算回读 JSON，避免误用普通响应的 256 KiB 限制。逐批批准和移动数据策略不变。

### Apple

Runner 构建时自动编译并链接 `apple/GlobalSend-AppleSDK-source.zip`。该包基于官方 `GlobalSend-AppleSDK-source-20261227-164034-b323634d.zip`，保留原有离线构建所需的 curl 和 Mbed TLS 源码及 `apple_peer_tls.mm` 的显式 `dispatch_data_t const` 修正。Runner 导出检查包括 `gs_center_discovery_receive_target`、`gs_batch_dispatch_signal_nearby`、`gs_batch_dispatch_signal_directory`、`gs_center_account_authorizations_with_activity` 与 `gs_batch_dispatch_pump_file_apple`。该版尚未在 Mac 构建。Mac 构建、Apple 宿主接线与验收见 [Apple 接入说明](../../docs/SYNC_APPLE_INTEGRATION.md)。

本地加载与持久接纳测试：

```powershell
./tool/run_project.ps1 flutter test --no-pub test/native_sync_sdk_test.dart
```

测试只使用 `build/verification/native-sync-sdk/` 的合成库。批准作用域、一次业务提交和正文保护见 [正文保护合同](../../docs/SYNC_CONTENT_PROTECTION.md)。Apple 编译及运行仍需在 Mac 和目标设备验证。
