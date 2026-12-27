import 'dart:io';

import 'package:globalsend_native/globalsend_native.dart';

export 'package:globalsend_native/globalsend_native.dart';

/// Loads the packaged SDK on the provider's background executor.
/// Opening the core does not open a database, discover peers or start a network
/// task. The provider supplies its own private paths and approved scope when
/// calling [GlobalSendBatchOperations.openBatchStore].
GlobalSendNative loadNoteSyncSdk({String? packagedLibraryPath}) {
  if (packagedLibraryPath == null && Platform.isIOS) {
    return _checkNoteSyncCore(GlobalSendNative.linked());
  }
  final String path;
  if (packagedLibraryPath != null) {
    path = packagedLibraryPath;
  } else if (Platform.isWindows) {
    path =
        '${File(Platform.resolvedExecutable).parent.path}'
        '${Platform.pathSeparator}globalsend_sdk.dll';
  } else if (Platform.isAndroid) {
    path = 'libglobalsend_sdk.so';
  } else {
    throw UnsupportedError('当前平台尚未打包 GlobalSend 发送组件');
  }
  return _checkNoteSyncCore(GlobalSendNative.open(path));
}

GlobalSendNative _checkNoteSyncCore(GlobalSendNative sdk) {
  if (!sdk.supportsProviderBatch || !sdk.supportsFileTransfer) {
    throw UnsupportedError('GlobalSend 组件缺少文件发送接口');
  }
  if (Platform.isIOS &&
      (!sdk.supportsAppleEngineCenter ||
          !sdk.supportsAppleBatchAttachmentListener)) {
    throw UnsupportedError('GlobalSend 组件缺少 Apple 设备或附件服务接口');
  }
  return sdk;
}
