# 开发、构建与验证

## 工具链与日常流程

Flutter 工程根目录即仓库根目录。构建目标为 Flutter stable 3.50.0 / Dart 3.14.0；依赖按 `pubspec.lock` 解析。Android 使用仓库 Gradle wrapper；Windows 使用 `windows/` 原生 Runner、Visual Studio C++ 桌面工具和 Windows SDK。iOS 构建必须在 macOS/Xcode 环境完成。

Windows构建进程默认使用BelowNormal优先级，已处于更低优先级时保持原状；仅调整本任务进程，桌面响应仍受影响时再降低并行度。

Flutter 3.50 项目代码应从独立设计系统包导入 UI：`package:material_ui/material_ui.dart`、`package:cupertino_ui/cupertino_ui.dart`；按实际使用将 `material_ui` / `cupertino_ui` 加入 `pubspec.yaml`。旧 `package:flutter/material.dart` 与 `package:flutter/cupertino.dart` 已弃用。Material/Cupertino 本地化委托从相应独立包提供。详见[Flutter 官方迁移指南](https://docs.flutter.dev/release/breaking-changes/material-ui-and-cupertino-ui)。

## 构建与测试

```sh
flutter pub get
flutter analyze --no-pub
flutter test --no-pub --concurrency=2
bash tool/build_web.sh --no-pub
node tool/test_offline_cache.mjs build/web
```

`bash tool/verify.sh` 串行执行依赖解析、分析、Flutter 测试、合成 ML 回归、Web 构建与离线缓存检查；`--checks` 省略构建，`--ios` 在 Mac 上改为无签名 iOS release 构建。一次执行中，分析、测试和 Web 构建复用开头的 `pub get`；iOS release 仍保留默认 `--pub`，按 release 模式更新插件注册器。独立使用 `tool/build_web.sh` 时保留默认依赖解析，已准备好依赖时可传 `--no-pub`。日志位于 `artifacts/reports/verification/`。

Windows 使用 PowerShell 7。构建、分析、测试及浏览器回归通过 `tool/run_project.ps1` 启动；临时编译文件、Flutter 测试产物和隔离浏览器配置统一写入本项目 `build/tool-temp/`，完成或失败后还原调用者的 `TEMP`、`TMP`、`TMPDIR`。只设置本次进程及子进程，不修改用户／系统环境，也不搬迁共享依赖缓存。普通构建产物仍位于 `build/` 的各目标子目录。

```powershell
./tool/run_project.ps1 flutter pub get
./tool/run_project.ps1 flutter analyze --no-pub
./tool/run_project.ps1 flutter test --no-pub --concurrency=2
# 其他本项目工具也使用相同入口：
./tool/run_project.ps1 python tool/browser_snapshot_regression.py --help
```

```powershell
./tool/build_web.ps1
./tool/build_windows.ps1
```

Android、iOS 和 iPadOS 的构建与签名见[平台说明](PLATFORMS.md)。Apple 原生构建需使用[配套 SDK](SYNC_APPLE_INTEGRATION.md#mac-构建与验收条件)。

## 工作区与发布

GitHub Actions 只提供手动入口。未签名 IPA 使用独立的 [unsigned-ipa.yml](../.github/workflows/unsigned-ipa.yml)，仅仓库所有者可发起。普通推送、标签、拉取请求、Web 验证和其他平台打包均不生成 IPA。下载与签名见 [iOS 手动签名](IOS_MANUAL_SIGNING.md)。
