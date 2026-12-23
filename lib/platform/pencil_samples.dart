import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/interaction.dart';

/// A process-local claim, never a persisted pointer or object identity.
class PencilStrokeClaim {
  const PencilStrokeClaim(
    this.epoch,
    this.token,
    this.downMicros, {
    this.liveSamples = false,
  });
  final bool liveSamples;
  final int epoch, token, downMicros;
}

class PencilStrokeHistory {
  PencilStrokeHistory({
    required this.samples,
    required this.cancelled,
    required this.estimatedPropertiesPresent,
  });
  final Float64List samples;
  final bool cancelled, estimatedPropertiesPresent;

  /// Reprojects position and azimuth into the same current screen frame without
  /// allocating a second list of corrected samples.
  List<PointerSample> toPointerSamples({
    required int pointer,
    required Offset Function(Offset physical) toLocal,
    double capturedRotation = 0,
    double currentRotation = 0,
  }) => [
    for (var i = 0; i < samples.length; i += 6)
      PointerSample(
        pointer: pointer,
        device: InputDevice.stylus,
        position: toLocal(Offset(samples[i], samples[i + 1])),
        timeStamp: Duration(microseconds: samples[i + 2].toInt()),
        pressure: samples[i + 3],
        tilt: samples[i + 4],
        orientation: samples[i + 5] - capturedRotation + currentRotation,
      ),
  ];
}

/// Reads incremental preview and sealed history from the same claimed UIKit
/// stroke. Flutter retains pointer ownership and gesture arbitration.
class PencilSampleBridge {
  const PencilSampleBridge({
    this.channel = const MethodChannel('lightweight_notes/pencil_samples'),
  });
  final MethodChannel channel;
  bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  Future<PencilStrokeClaim?> claim({
    required int device,
    required int downMicros,
  }) async {
    if (!supported) return null;
    Map<dynamic, dynamic>? result;
    try {
      result = await channel.invokeMapMethod<dynamic, dynamic>('claimStroke', {
        'device': device,
        'downMicros': downMicros,
      });
    } on MissingPluginException {
      // Older/unsupported hosts retain their original Flutter input contract.
      return null;
    }
    if (result?['status'] != 'ok' ||
        result?['epoch'] is! int ||
        result?['token'] is! int) {
      throw PlatformException(
        code: 'pencil_history_unavailable',
        message: '触控笔历史采样无法绑定。',
      );
    }
    return PencilStrokeClaim(
      result!['epoch'] as int,
      result['token'] as int,
      downMicros,
      liveSamples: result['liveSamples'] == true,
    );
  }

  /// Reads only unseen native samples. Leaves the sealed history intact.
  Future<({Float64List samples, bool more})> preview(
    PencilStrokeClaim claim,
    int offset,
  ) async {
    final r = await channel.invokeMapMethod<dynamic, dynamic>('previewStroke', {
      'epoch': claim.epoch,
      'token': claim.token,
      'offset': offset,
    });
    final bytes = r?['samples'];
    if (r?['status'] != 'ok' ||
        r?['epoch'] != claim.epoch ||
        r?['token'] != claim.token ||
        r?['offset'] != offset ||
        bytes is! Float64List ||
        bytes.length % 6 != 0 ||
        bytes.length > 1024 * 6 ||
        r?['more'] is! bool ||
        (bytes.isEmpty && r?['more'] == true)) {
      throw const FormatException('触控笔实时采样游标无效');
    }
    return (samples: bytes, more: r!['more'] as bool);
  }

  Future<PencilStrokeHistory> take(
    PencilStrokeClaim claim, {
    required int upMicros,
  }) async {
    final result = await channel.invokeMapMethod<dynamic, dynamic>(
      'takeStroke',
      {'epoch': claim.epoch, 'token': claim.token},
    );
    final samples = result?['samples'];
    final count = result?['sampleCount'];
    final terminal = result?['terminal'];
    final down = result?['downMicros'], end = result?['endMicros'];
    if (result?['status'] != 'ok' ||
        result?['epoch'] != claim.epoch ||
        result?['token'] != claim.token ||
        down is! int ||
        end is! int ||
        (down - claim.downMicros).abs() > 1 ||
        end < down ||
        (terminal != 'cancelled' && (end - upMicros).abs() > 1) ||
        (terminal != 'ended' && terminal != 'cancelled') ||
        samples is! Float64List ||
        count is! int ||
        count < 1 ||
        count > 262144 ||
        samples.length != count * 6) {
      throw PlatformException(
        code: 'pencil_history_incomplete',
        message: '触控笔历史采样不完整。',
      );
    }
    var previous = -1.0;
    for (var i = 0; i < samples.length; i += 6) {
      for (var j = 0; j < 6; j++) {
        if (!samples[i + j].isFinite) throw const FormatException('非有限触控笔采样');
      }
      final time = samples[i + 2],
          pressure = samples[i + 3],
          tilt = samples[i + 4];
      if (time < 0 ||
          time < previous ||
          time > end + 1 ||
          time != time.truncateToDouble() ||
          pressure < 0 ||
          pressure > 1 ||
          tilt < 0 ||
          tilt > math.pi / 2) {
        throw const FormatException('无效触控笔采样顺序或参数');
      }
      previous = time;
    }
    if (terminal != 'cancelled' &&
        (samples[samples.length - 4] - end).abs() > 1) {
      throw const FormatException('缺少触控笔终点采样');
    }
    return PencilStrokeHistory(
      samples: samples,
      cancelled: terminal == 'cancelled',
      estimatedPropertiesPresent: result?['estimatedPropertiesPresent'] == true,
    );
  }

  Future<void> discard(PencilStrokeClaim claim) async {
    try {
      await channel.invokeMethod<void>('discardStroke', {
        'epoch': claim.epoch,
        'token': claim.token,
      });
    } on MissingPluginException {
      // Older hosts have no native history to release.
    } on PlatformException {
      // Cleanup must not revive a cancelled input or interrupt view disposal.
    }
  }
}
