# iOS／iPadOS 同步接入

## 当前状态

Note 随源码提供 GlobalSend Apple SDK **ABI 1.134**。原生代码来自官方 `GlobalSend-AppleSDK-source-20261227-164034-b323634d.zip`（含 Runtime Dart 适配层、普通文件并行派发、大批次元数据缓存修正、安装最近活动查询、账号授权管理、Keychain 查询修正、中继大帧签名修正及同目标多批调度修复）；本项目合包保留既有源码包随附的 curl 8.23.0 与 Mbed TLS 4.1.2 离线源码归档（含 TF-PSA-Crypto 和 framework），`apple_peer_tls.mm` 中的 `objc_precise_lifetime` 使用显式类型 `dispatch_data_t const`。iPad 和 iPhone 通过扫码或系统浏览器独立登录；本机 GlobalSend 不参与构建和独立登录。Apple 没有可用的本机关联入口时不显示该按钮。

普通文件与笔记同步共用原安装和队列。发送截图时，Note 使用 `gs_batch_dispatch_pump_file_apple` 单独推进对应请求，不等待在途笔记传完。Mac 构建时会检查这个导出符号；真机验收以接收端能打开图片为准。

从 0.4.2+33 起，iPad 与 Windows、Android 使用相同的同步选路。先尝试局域网和公网直连；直连未通时继续发现，点「中继」只批准当前显示的批次与目标。原批次已变化时需重新选择。发送使用 SDK 的 Apple 受限中继调度和原安装钥匙串签名，收件使用同一同步空间的签名轮询，按游标续取，落盘后复用原批次回执。收件方无需另批一次。Xcode 在链接后检查调度、审批、签名轮询与停止轮询的导出符号。

ABI 1.125 增加当前账号与本应用安装授权管理。1.126 扩展安装最近活动查询，Note 在所有分页调用 `accountAuthorizations(includeActivity: true, after: ...)`。Runner 须导出 `gs_center_account_authorizations`、`gs_center_account_authorizations_with_activity` 与 `gs_center_revoke_app_authorization`，由构建阶段检查。

中心通过原有请求按安装覆盖记录最近一次成功建立 SDK 会话或使用有效会话访问中心的 UTC 时间，不补历史、不保存活动轨迹；SDK 只读 `lastActiveAt`。Note 将已知时间转为本地时间显示，未知时隐藏，当前安装标为「本机」。后台联网也会更新时间，该值不表示设备在线或前台操作。未传 `includeActivity` 的旧请求与响应保持不变。GS 已于 2026-12-21 22:45 上线该接口。

ABI 1.134 的 `runtimeSyncActivity` 从原任务库读取候选批次、目标和批准令牌，并核对目标活动、中心实例和组。读取不批准中继；点击时保留界面当时的令牌、批次与原目标，`approveWhenIdle` 等待在途直连结束再复核。若对端已经收下就不再批准；身份、授权或批次已变化则不代为批准下一条。Runner 链接检查包含 `gs_center_discovery_receive_target`、`gs_batch_dispatch_signal_nearby`、`gs_batch_dispatch_signal_directory`、`gs_batch_sync_relay_details`、`gs_batch_dispatch_evidence` 和 ABI 1.131 新增的 `gs_batch_sync_dispatch_changes`；新接口查询逐安装派发变化，沿用原 store 与任务。Apple 最终链接符号由 Mac 构建后的逐架构检查确认。

iOS / iPadOS 从隐藏或暂停恢复时，即使系统没有触发传输检查点、局域网地址也没变，Note 仍在同一会话内等待两条派发通道归还，重新建立收件监听、附件服务和局域网发现，随后刷新中心目录。短暂失焦不触发重绑。关停返回 BUSY 时保留原句柄，由下一次地址检查重试，不清理原任务。

Flutter 和原生端的恢复请求共用一条队列。即使前台通知早于通道连接，也先处理连接时的检查点快照。原生恢复已要求本轮更换监听时，随后到达的 Flutter 前台刷新沿用新端口。下次挂起重新判断；即使没有传输检查点，也要重建监听。

恢复失败时保留原任务，分别在 0.5、2 和 5 秒后自动重试。如果 SDK 仍明确返回忙（`BUSY`），且应用保持在前台，此后每 15 秒再试一次，直到成功或状态改变。其他错误不继续定时重试。新的检查点、离开前台和关闭执行者都会撤销旧的重试。

触发过传输检查点时，旧端口保持停用，直到新监听接手。新端口先发送局域网公告，再开始阻塞式读包。中心暂时不可达时，只要本地监听有效，前台恢复继续沿用上次目录和已授权的原目标。手动刷新仍会报告中心故障；认证、证书和存储错误按原流程处理。

本地已覆盖分页、重复通知、恢复后的回执隔离及构建脚本。最终链接和 iPad 运行仍需 Mac 与原机验证。

## iPad 在二维码或浏览器出现前报错 20

两种登录先在同一个执行者准备本机安装身份，再请求授权。旧 Apple SDK 按只适用于 macOS 的过滤条件查询钥匙串。修正版按持久引用分别读取密钥和证书，并回读刚发布的证书。此修复不改变安装标识或中心绑定。

- 冷启动按原安装 ID 打开。已有完整密钥和证书时复用原句柄；仅从未准备完成且 SDK 明确返回 `NO_CONTENT` 的安装，可在用户登录时创建密钥。创建返回 20 后只按原 ID 再打开一次，不重复创建。
- 读取仍返回 20 时，不认领未完成的钥匙串记录。可先解锁重试。旧版首次登录留下的半成品若仍无法恢复，用户可在「同步」面板右上角选择「重置本机同步」并确认。此操作让旧任务停止，保留本地笔记和旧身份目录，下一次登录使用独立安装，不继承旧授权。离开面板、取消确认或重试均不重置。
- 真机回测用原签名团队和 Bundle ID 覆盖安装，分别检查扫码、浏览器授权入口和重启后复用。若仍失败，按设备控制台 `GS.Keychain:` 的操作名和 OSStatus 区分未完成的登记、证书不匹配或系统拒绝。不要提供密钥、证书内容或授权码。

## 复用的 Note 数据与事务


- **唯一业务仓库**：`openPlatformStore()` 使用 `getApplicationSupportDirectory()/lightweight_notes_v1`，按 `FileKeyValueStore → PageBlockStore` 打开；同步借用原 `LibraryRepository`。
- **提供者私有同步空间**：`NoteSyncProfileStore.forProvider` 从 `StorePrivateDirectory` 得到 `<privateRoot>/sync-sdk-v1/com.donglan.dongrannote`，SDK journal 为 `journal.sqlite`，附件位于 `attachments/`。整个资料库为一个空间。
- **一致快照与正文**：`library_sync_source.dart`、`library_sync_revisions.dart` 提供已提交检查点、不可变完整投影及校验过的附件。保存／恢复使旧候选失效。
- **一次业务提交**：`commitLibrarySyncApplication` 在原文件事务同时发布目录、笔记、附件、head／分支正文和完整原批次凭据。之后原 SDK actor 补齐保护，再发布依赖正文的待发／冲突记录与 APPLIED；重开按原 head 和凭据对账，不重写正文。旧保护保留到新保护确证，GC 关闭。
- **代次与去重**：`NoteSyncBusiness.currentEpoch／lookup／applyOnce` 继续使用真实业务事实；正常重开保留代次，整库替换才换代次。
- **编辑屏障**：先保存当前编辑，再远端应用、重载和关闭。笔迹及内部 JSON 保留结构化语义，并发保留双方版本。
- **执行机会**：复用 `NoteSyncHost` 的前台恢复 refresh 与正常 close；系统后台机会及终结后的恢复须在 Apple 平台验收。

## 已交付的公开 SDK 接缝

以下接口自 1.111 起已交付，Note 后续只消费公共接口，共用原 center／store／业务执行者。

| 能力 | 公开入口与消费约束 |
| --- | --- |
| 系统信任与固定中心 | `core.fetchCenterTrust(appleTrust:true, caPem:Uint8List(0), ...)`；保留已固定 instance／issuer，`NativeCenterOptions.appleTrust` 使用系统 CA |
| 安装密钥 | `createKeyStoreIdentity`／`openKeyStoreIdentity`；仅新安装前台解锁时创建，旧安装重开原 key／certificate。`sign` 签原消息，`close` 保留 Keychain 项，`delete` 是独立显式操作 |
| 持久 center | `openPersistentCenterClient(options,statePath:...,engineOwnerScope:...)`，Apple scope 使用已公开的 `gs_engine_owner_open_apple_center` |
| engine scope | 宿主通过公共 C `gs_engine_owner_create`／`gs_engine_owner_close` 管理每 engine 一个 scope，再经私有桥传 scopeId 给 Dart；配套 Dart 未提供 scope create／close 包装 |
| 控制及附件监听 | 原 center 的 `openAppleBatchListener`／`openAppleBatchAttachmentListener`；由成功绑定 listener 的 `port` 发布真实端点 |
| Work 借用 | listener 的 `createReceiveWork(store:...)`／`createAttachmentServiceWork(store:...)`，仍借用同一原生 SDK 内的 center／store |
| 有界收件 | `core.serveAppleBatchOnce`／`serveAppleBatchAttachmentOnce`；仅 accept 空闲返回 false，已连接后的 TLS／I/O 错误正常上报 |
| 下载 | serve 通过 `onDownloadOffered` 交出 `NativeBatchDownloadWork`，随后 `runBatchDownloadWork`；cancel 后等待 worker 返回再 close，下载完成不等于业务 APPLIED |
| 持久调度 | 原 store 的 `createDispatchWork(center:...)` → `pumpAppleBatchDispatchWork(work, options:..., knownRevoked:...)`；直传 pump 没有 signer 参数，不新增宿主队列或重试引擎 |
| 登记与签名 | 原 center 的 `enrollSigned`／`joinSigned`／`refreshSigned` 使用原 Keychain identity 的 `sign`；独立配置沿用用户明确选择的空间与安装权限 |

Keychain 使用 after-first-unlock、this-device-only，不新增共享 access group。无效或不一致的原安装记录应按 SDK 恢复错误处理，不能暗建新设备或替换原密钥。

`NoteSyncKeyStoreIdentity` 复用原 Windows 身份实现，通过同一公开 `gs_keystore_*` API 支持系统密钥，显式接收宿主 `engineOwnerScope` 并原样传给持久 center。`NoteSyncRuntimeIdentity` 在 Apple 上要求有效的宿主 scope，并选择 `appleTrust`；Windows 原无 scope／系统信任路径及 Android 原 Java Work 路径保持。安装身份、证书与配置仍逐项匹配，失败关闭只释放句柄，不替换原密钥。真实 Windows DLL 的普通／scoped 两条检查均通过：scope 关闭重建后仍用原安装密钥和原 journal 批次；这证明共享层及 C scope 转交，不证明 Keychain 或 Apple TLS。

收件业务入口复用原 `NoteSyncWindowsReceiver` 的 epoch pin、同步凭据快照、业务提交及补确认链；Apple listener 使用公开 `serveAppleBatchOnce`，只交出普通 download Work，serve 返回并释放业务 pin 后再下载和应用。附件源、下载与 dispatcher 的 worker 根据实际平台调用 Apple 接口；每个 isolate 在同一进程通过 `linked()` 使用原核心，不另开中心或队列。Windows 继续保留原 job wrapper 的关闭合同，Android 继续使用原短准入屏障。上述 Apple 分支仍等待实际目标系统验收。

停止顺序为撤公告、`closeAppleBatchListenerForWork` 唤醒 accept／TLS、等 native worker／下载及回调排空、关闭原 listener／store／center，最后释放宿主 scope。scope close 返回 BUSY 时保留同一 scope 并等真实在途工作结束，成功前不初始化 successor。engine 已不可用后的回收不能依赖已死亡的 Dart isolate。与 Android 一样，原 store 的 native inbox 与元数据／业务恢复使用短准入屏障，不持业务锁等待回调。

## Runner 接入位置

| 对象 | 当前事实与待接线 |
| --- | --- |
| 工程 | `ios/Runner.xcodeproj/project.pbxproj` 使用现有 Flutter Swift Package Manager 插件；部署目标 iOS15。保留 SPM，不编辑 `ios/Flutter/ephemeral` |
| 隐式 engine | `AppDelegate.swift.didInitializeImplicitFlutterEngine` 已注册文件、对话框、Pencil、OCR 等桥；`NotesSyncEngineBridge` 在同一 engine 注册并 publish，按需创建 scope，经私有 MethodChannel 借给原 actor；Activity／页面变更不释放 |
| 静态核心 | `GlobalSendNative.linked()` 为 `DynamicLibrary.process()`；Debug／Release／Profile 均强制链接随包编译的静态库。`native_sync_sdk.dart` 已支持 iOS 的静态加载及 Apple 能力检查；缺库或缺关键导出时构建失败 |
| 控制器与执行者 | 身份、批次／附件监听、下载、dispatch 和发现 worker 已有 Apple 分支；控制器及 actor 已接受 iOS；中心信任走 Apple 系统 CA，center／store 绑定同一宿主 scope。原 actor 成功排空所有监听、下载、业务桥并关闭 identity 后发送 nativeDrained；根执行者同时等到该凭据与 isolate 实际退出，再释放 scope。BUSY 保留原 scope |
| 应用身份 | Bundle ID 与 SDK applicationId 统一为 `com.donglan.dongrannote`，需要对应的签名配置和独立授权 |

## 宿主生命周期尚需核对

### 发送后台执行保护（2026-12-10 源码候选）

当前使用 1.134 源包，保留 1.116 的执行保护合同。`third_party/globalsend_sdk/apple-transfer/`原样保存官方 `TransferExecution.swift` 和 `AppleTransferExecution.swift`，来源记录在同目录`origin.json`；Runner直接编译这两份薄适配，不链接第二套同步核心。

- AppDelegate在启动返回前构造并保留单个`GlobalSendTransferExecution`。前缀为本iOS Bundle的`.sdk.transfer`；Info.plist声明`processing`及`com.donglan.dongrannote.sdk.transfer.*`，最低iOS15不变，编译需要Xcode26+。
- `TransferExecutionBridge.swift`只保管OS lease。原actor通过根isolate转发begin／finish；文件使用原`note-export_`请求ID，手动资料库同步使用原路由和正文决定的batch ID，在SDK接纳／dispatch前取得lease。自动后台排队不伪装成用户发起的新系统任务。
- 普通切后台不关闭worker、engine、center、store、密钥或附件源。RECEIVE／NEED_ATTACHMENTS和待应用不结束lease；只有原所有目标的持久applied／cancelled结果，且dispatcher与当前附件服务调用已排空，才释放。
- 系统过期通过原actor的管理门暂停dispatcher、收件和附件源准入，排空当前有界调用；保留listener、业务仓库、原journal和原ID。回前台恢复同一执行者；正常关闭在实际排空后结束剩余OS lease，不取消持久批次。
- 原生过期回调只通知 Flutter，不等任务排空。暂停与前台恢复使用上述同一队列。
- 这条路独立于本机GS。没有增加静音音频、定位、APNs或蓝牙，也没有改变正文／应用凭据的一次业务提交。

GS已补1.116公开字节观测，Note按原batch、device及installation每秒采样原store的`outboundByteProgress`，不进入管理门、访问中心或唤醒调度。只汇总真实TLS正文区间的`sentUniqueBytes`；任一原目标未知则保持未知，不用重传wire字节、文件长度或attempt次数代替。100%仍等待原applied／cancelled及工作排空；过期和空闲停止采样，关闭先等待在途采样。该指标覆盖直连附件HTTPS源，不覆盖inline或relay。SDK的后台URLSession下载和系统择机`BGProcessing`仍是另外的宿主接缝；本轮没有把原native下载假称为OS托管，也没有自动创建冷后台engine。

Flutter 的[插件清理回调](https://api.flutter.dev/ios-embedder/protocol_flutter_plugin-p.html)针对插件从 engine 移除，通常发生在 engine 析构，并要求通过 `publish` 注册实例。它不能作为普通页面关闭或 ViewController 重挂的资源回收信号。原[FlutterEngine 公共合同](https://api.flutter.dev/ios-embedder/_flutter_engine_8h_source.html)还允许显式 `destroyContext`；目标版本必须验证这条路径实际停止后，才能回收 scope，不直接照搬 Android 的 engine 查询办法。

已交付1.111的 `src/engine_owner_abi.cpp` 关闭的是 scoped stores／centers；`gs_keystore_*` 另有独立、显式的 close。当前共享身份层正常关闭依次释放 center 和 key，但 engine 已销毁时的宿主 key 句柄保管、监听／下载中止和真实 worker 排空尚未固化。上游已于2026-12-09核实这是未交付的 SDK 接缝。当前宿主在 engine detach 时若仍持有未确认排空的 scope，进程内隔离该 owner，后续 engine 返回 recovery_required，要求重启应用；不伪造排空、不从私有字段取得 key handle，也不允许 successor 抢写。此保护不等于强销毁后同进程恢复已完成。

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
