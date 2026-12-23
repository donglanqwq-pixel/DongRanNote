part of 'globalsend_native.dart';

/// Apple system transports use the same authenticated center, queues and
/// manifests. Capability checks do not imply that the host has local-network
/// permission or that the operating system will keep its worker running.
extension GlobalSendAppleNetworkCapabilities on GlobalSendNative {
  bool get supportsAppleDirectoryLink =>
      abiVersion >= 0x00010043 &&
      supportsCenterDirectory &&
      (featureBits & (1 << 51)) != 0 &&
      _library.providesSymbol('gs_center_send_listed_link_apple');

  bool get supportsAppleDirectoryDeviceLink =>
      abiVersion >= 0x00010055 &&
      supportsAppleDirectoryLink &&
      _library.providesSymbol('gs_center_drive_listed_device_link_apple');

  bool get supportsAppleLinkListener =>
      abiVersion >= 0x00010044 &&
      supportsAppleDirectoryLink &&
      (featureBits & (1 << 52)) != 0 &&
      _library.providesSymbol('gs_center_open_link_listener_apple') &&
      _library.providesSymbol('gs_link_listener_serve_apple_once') &&
      _library.providesSymbol('gs_link_listener_close_apple');

  bool get supportsAppleDirectoryBatch =>
      abiVersion >= 0x00010045 &&
      supportsCenterDirectory &&
      supportsProviderBatch &&
      (featureBits & (1 << 53)) != 0 &&
      _library.providesSymbol('gs_center_send_listed_batch_apple');

  bool get supportsAppleBatchListener =>
      supportsAppleDirectoryBatch &&
      _library.providesSymbol('gs_center_open_batch_listener_apple') &&
      _library.providesSymbol('gs_batch_listener_serve_apple_once') &&
      _library.providesSymbol('gs_batch_listener_close_apple');

  bool get supportsAppleRoutedSync =>
      abiVersion >= 0x0001006f &&
      supportsAppleBatchListener &&
      _library.providesSymbol('gs_batch_listener_serve_routed_sync_apple_once');

  bool get supportsAppleBatchAttachmentListener =>
      supportsAppleDirectoryBatch &&
      _library.providesSymbol('gs_center_open_batch_attachment_listener_apple') &&
      _library.providesSymbol('gs_batch_listener_serve_attachment_apple_once') &&
      _library.providesSymbol('gs_batch_listener_close_apple');

  bool get supportsAppleRestrictedRelay =>
      abiVersion >= 0x00010047 &&
      supportsAppleDirectoryBatch &&
      (featureBits & (1 << 40)) != 0 &&
      _library.providesSymbol('gs_batch_dispatch_pump_apple_restricted_relay');

  bool get supportsAppleLimitedRelay =>
      abiVersion >= 0x0001004a &&
      supportsAppleRestrictedRelay &&
      (featureBits & (1 << 56)) != 0 &&
      _library.providesSymbol(
        'gs_batch_dispatch_pump_apple_restricted_relay_limited',
      );
}
