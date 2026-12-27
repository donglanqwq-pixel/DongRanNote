# 平台支持与交付边界

## Web

Web 是日常开发与使用优先目标。构建命令与测试入口见[构建指南](BUILDING.md)。静态构建需通过 HTTP(S) 提供；首次打开需要下载应用资源。Service Worker缓存应用静态文件，不缓存笔记内容；用户数据存于当前浏览器来源的 IndexedDB。清除站点数据、浏览器配额耗尽或浏览器移除数据会影响本地笔记，需通过 `.dlbackup` 迁移/恢复。

多标签页共享本地数据库并以目录版本检查拒绝陈旧写入；不保证自动合并。浏览器的剪贴板、文件对话框及压力/倾斜能力由浏览器与硬件决定。

## Android

应用 ID：`com.donglan.dongrannote`；用户已批准最低系统提高到 Android 8.0 / API 26，保留官方 SDK 的账号与普通文件能力；SDK目标和构建版本由 `android/app/build.gradle.kts` 当前配置决定。构建需 Flutter、JDK 与对应 Android SDK/NDK，使用仓库 Gradle wrapper。命令：

```sh
flutter build apk --release --split-per-abi
```

产物位于 `build/app/outputs/flutter-apk/`。直接分发的单 ABI APK 上限为 25 MB（25,000,000 字节），保留完整GlobalSend SDK；使用分离调试信息且不混淆的构建命令，见[构建指南](BUILDING.md)。缺少正式 `android/key.properties` 时，release 使用开发签名，只供开发/侧载体验，不代表商店签名；正式分发须使用应用所有者管理的签名身份。同包名覆盖安装通常要求签名一致。变更签名迁移前先导出 `.dlbackup`。安装包签名不需要也不得写入文档的密钥明文。

Android 原生文件桥接处理系统提供的 `content://` URI，不支持把任意路径或远端 URL当本地文件。单项入站传输受设备堆大小及安全上限约束；分享队列超限会报错。Android PDF导出可能栅格化原始 PDF 底稿；笔迹、形状与可嵌入字体文字仍按导出器处理。

## iOS/iPadOS

iOS构建需要 macOS 与 Xcode。未签名构建可使用：

```sh
flutter build ios --release --no-codesign
```

无签名 IPA 不是可直接安装的正式应用。设备安装和分发须由所有者配置有效开发者签名与 provisioning profile。Apple Pencil 双击、UIKit对话框、系统文件提供方和文件导入桥只在支持系统/设备验证；iPad Safari走Web实现，不等同于原生应用。

各平台的应用命令菜单、工具属性及设置选择行共用 Flutter 样式与动效；系统文件选择器、文本／确认弹窗及 Pencil 原生提示保留对应系统能力。

iOS原生PDF组合能力可保留PDF底稿矢量内容；其他平台或桥接不可用时栅格化底稿并提示。需要真实设备确认Pencil压力/倾角、双击系统偏好、掌拒、手势冲突、Files访问与后台/前台恢复。

## Windows

窗口默认外框为1132×751逻辑像素，之后恢复上次的位置、大小与最大化状态。宿主在首帧前按当前显示器、DPI和工作区校正范围；最小化不作为下次的启动状态，副屏移除及窗口超出桌面时自动移回可见区域。窗口偏好与笔记数据分开，关闭前的笔记保存保护保持不变。

Windows 桌面版使用 Flutter 原生 Windows Runner，与 Android/iOS 共用 Dart 笔记界面、模型及原生文件存储。网页版独立保留；Windows 不启动浏览器内核或本地 Web 服务，不再使用 Electron 打包。

构建需要 Flutter 3.50、Visual Studio 的 C++ 桌面开发工具和 Windows SDK。运行 `./tool/build_windows.ps1`，完整运行目录在 `build/windows/x64/runner/Release/`，可分发 ZIP 在 `artifacts/releases/windows-native/`；运行时必须保留随包 DLL 和 data 目录。未配置发布者代码签名时，Windows 仍可能显示发布者未验证。

原生平台桥使用 Windows OLE 提供同一应用与跨应用拖放，支持笔记、PDF、图片与 Unicode 文字；剪贴板支持图片和文字。关闭窗口时先等待 Dart 保存保护链完成，失败保留当前窗口。系统交互与跨应用兼容性需按实际候选验收。

## 系统 OCR

OCR 仅调用系统提供的识别能力，Note 不集成 ML Kit、Tesseract 等第三方识别引擎，不打包或自行下载 OCR 模型。各平台以实际系统接口及运行时能力为准；没有可用系统能力时不提供识别。识别结果用于可重建的本地搜索索引，原始笔迹、图片和 PDF 保持不变。

- Windows：已接入 `Windows.Media.Ocr`。当前本机原生通道已验证英语图像识别、词框像素坐标和重复查询／识别，系统列出 `en-US`、`zh-Hans-CN`；尚未测量中文手写质量。微软文档将正式支持范围限定为有包身份的桌面应用，本机无包身份探针及当前 Runner 实测可用；保留运行时能力检测，不改变现有打包方式。[系统 API 说明](https://learn.microsoft.com/en-us/uwp/api/windows.media.ocr)
- iOS／iPadOS：已添加系统 Vision 桥及注册，运行时查询语言，后台串行识别并返回原始解码像素坐标；尚缺Mac/Xcode编译与真机验证，用户已确认当前无可用Mac。[Vision 接口](https://developer.apple.com/documentation/vision/vnrecognizetextrequest)
- Android／Web：目前没有已接入并验证的系统识别桥，返回不可用，不引入其他识别引擎。

搜索已接系统识别入口：普通标题、文本和PDF文字先完成检索，随后逐页补充识别结果。Windows实际系统识别、整页绘制、搜索和定位链路已有本机证据；Apple仍待平台编译／设备验收，中文手写质量未验证。已提交页复用现有派生缓存，编辑中页使用有界内存缓存，缓存不进入备份或同步。

额外合成笔迹观察出现O／0混淆和字符间空格：HELLO识别为 `H E L L 0`，索引保留系统原文。因此图片链路通过不能推定手写整词准确；详细报告及受外部键盘事件影响的未通过测试见 `artifacts/reports/verification/system-ocr-native/README.md`。

## 验收边界

编译、静态分析、Widget/单元测试、浏览器自动化、原生桥测试和真机体验各自覆盖不同层面。实际交付仅能声称本次产物与对应设备/平台已验证的范围；平台缺少设备时标为未验证。未经授权不自动安装到用户设备、发布或触发远端工作流。
