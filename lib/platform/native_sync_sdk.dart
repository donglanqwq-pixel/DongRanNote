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
    throw UnsupportedError('当前平台尚未打包 GlobalSend 同步核心');
  }
  return _checkNoteSyncCore(GlobalSendNative.open(path));
}

GlobalSendNative _checkNoteSyncCore(GlobalSendNative sdk) {
  if (!sdk.supportsProviderBatch || !sdk.supportsProviderApply) {
    throw UnsupportedError('GlobalSend 同步核心需要提供 ABI 1.18 批次与业务应用接口');
  }
  if (Platform.isIOS &&
      (!sdk.supportsAppleEngineCenter ||
          !sdk.supportsAppleBatchListener ||
          !sdk.supportsAppleBatchAttachmentListener ||
          !sdk.supportsBatchDownloads)) {
    throw UnsupportedError('GlobalSend 核心缺少 Apple 同步与资源作用域接口');
  }
  return sdk;
}
