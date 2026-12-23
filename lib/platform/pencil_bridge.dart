import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

@immutable
class PencilCapabilities {
  const PencilCapabilities({
    this.platformSupported = false,
    this.doubleTap = false,
    this.preferredAction = 'unavailable',
    this.reason = 'platform_unavailable',
  });
  final bool platformSupported;

  /// Indicates native API availability and a compatible preference, not a
  /// guarantee that a paired Pencil model has a double-tap sensor.
  final bool doubleTap;
  final String preferredAction;
  final String reason;

  factory PencilCapabilities.fromMap(Map<dynamic, dynamic> data) =>
      PencilCapabilities(
        platformSupported: data['platformSupported'] == true,
        doubleTap: data['doubleTap'] == true,
        preferredAction: data['preferredAction']?.toString() ?? 'unavailable',
        reason: data['reason']?.toString() ?? '',
      );
}

/// Flutter pointer events provide pressure/tilt where supported; this channel
/// adds system Pencil interactions. Unavailable native bridge is a safe no-op.
class PencilBridge {
  /// Read native capability flags without replacing an editor's event handler.
  static Future<PencilCapabilities> queryCapabilities() async {
    try {
      final data = await const MethodChannel('lightweight_notes/pencil')
          .invokeMapMethod<dynamic, dynamic>('capabilities');
      return data == null
          ? const PencilCapabilities()
          : PencilCapabilities.fromMap(data);
    } on MissingPluginException {
      return const PencilCapabilities();
    } on PlatformException catch (e) {
      return PencilCapabilities(reason: e.code);
    }
  }

  PencilBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lightweight_notes/pencil');
  final MethodChannel _channel;
  final _doubleTaps = StreamController<void>.broadcast();
  Stream<void> get doubleTaps => _doubleTaps.stream;
  PencilCapabilities capabilities = const PencilCapabilities();
  bool _disposed = false;

  Future<PencilCapabilities> initialize() async {
    _channel.setMethodCallHandler((call) async {
      if (!_disposed && call.method == 'doubleTap') _doubleTaps.add(null);
      return null;
    });
    try {
      final data = await _channel.invokeMapMethod<dynamic, dynamic>(
        'capabilities',
      );
      capabilities = data == null
          ? const PencilCapabilities()
          : PencilCapabilities.fromMap(data);
    } on MissingPluginException {
      capabilities = const PencilCapabilities();
    } on PlatformException catch (e) {
      capabilities = PencilCapabilities(reason: e.code);
    }
    return capabilities;
  }

  /// Returns false when the platform cannot present the native status icon.
  Future<bool> showToolSwitch({
    required int codePoint,
    required String label,
    required bool dark,
  }) async {
    if (_disposed) return false;
    try {
      return await _channel.invokeMethod<bool>('showToolSwitch', {
            'codePoint': codePoint,
            'label': label,
            'dark': dark,
          }) ==
          true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> hideToolSwitch() async {
    try {
      await _channel.invokeMethod<void>('hideToolSwitch');
    } on MissingPluginException {
      // The Flutter presenter owns unsupported platforms.
    } on PlatformException {
      // Presentation failure must never interrupt a tool change or disposal.
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _channel.setMethodCallHandler(null);
    await hideToolSwitch();
    await _doubleTaps.close();
  }
}
