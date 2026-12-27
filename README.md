# 冬冉Note

当前版本：0.4.2+82。

[iPad／iPhone 构建](docs/SYNC_APPLE_INTEGRATION.md#mac-构建与验收条件)：使用 Xcode 26+、CMake、Ninja 和 Python 3.9+。在项目根目录运行 `flutter pub get` 和 `flutter build ios --release --no-codesign`，Runner 自动编译、链接并检查随包的 GlobalSend SDK。

[未签名 IPA](docs/IOS_MANUAL_SIGNING.md) 仅由仓库所有者在 GitHub Actions 中手动构建。推送、标签和拉取请求不会触发构建。

冬冉Note 是一款 Flutter 本地优先手写笔记应用。它提供笔记库、连续页面画布、手写/触控/鼠标输入、对象编辑、PDF 与图片导入导出，以及完整备份恢复。核心编辑和本地文件无需账号或联网。

0.4.2+82 已撤除笔记库同步，保留本地笔记、自动快照、导入导出和完整备份恢复。跨设备交付使用用户主动发送的截图或文件，不会自动合并另一台设备的笔记库。

升级后首次启动会自动清理旧共享 journal、同步附件、旧记录及旧待发；未清理完的项目在后续启动重试。账号、安装身份、本地笔记和备份保留。新的普通文件任务独立存放在 `file-delivery-v1`，不恢复旧共享队列。

- [快速开始与功能说明](docs/README.md)
- [开发、构建与验证](docs/BUILDING.md)
- [数据存储与文件格式](docs/storage-format.md)
- [输入、手写和编辑](docs/EDITOR.md)

Web 优先作为日常使用和反馈入口；Android、iOS/iPadOS 与 Windows 桌面版按各自平台工具链构建。
