import 'dart:async';
import 'dart:typed_data';

/// Accumulate at most the validated size. Bounds our own buffer, not browser
/// decoder-internal allocations. Total time includes reads and copy yields;
/// cleanup adds at most cancelTimeout. No timer can preempt blocked JS execution.
Future<Uint8List> readBoundedBytes({
  required int expectedLength,
  required int maxLength,
  required Future<Uint8List?> Function() read,
  required Future<void> Function() cancel,
  Future<void> Function()? yieldControl,
  void Function()? release,
  Duration totalTimeout = const Duration(seconds: 30),
  Duration readTimeout = const Duration(seconds: 10),
  Duration cancelTimeout = const Duration(seconds: 1),
  int maxChunks = 4096,
}) async {
  final watch = Stopwatch()..start();
  Duration remaining() {
    final left = totalTimeout - watch.elapsed;
    if (left <= Duration.zero) {
      throw TimeoutException('页面解压超过总时间限制');
    }
    return left;
  }

  Future<void> cancelSafely() async {
    try {
      // Also captures callbacks which throw before returning a Future.
      await Future<void>.sync(cancel).timeout(cancelTimeout);
    } catch (_) {
      // Cleanup failures cannot replace the format/timeout error.
    }
  }

  try {
    if (expectedLength <= 0 ||
        expectedLength > maxLength ||
        maxChunks <= 0 ||
        totalTimeout <= Duration.zero ||
        readTimeout <= Duration.zero ||
        cancelTimeout <= Duration.zero) {
      throw const FormatException('页面解压大小或预算超过安全限制');
    }
    final output = Uint8List(expectedLength);
    var offset = 0;
    var emptyChunks = 0;
    var chunks = 0;
    while (true) {
      final left = remaining();
      final chunk = await read().timeout(
        left < readTimeout ? left : readTimeout,
      );
      remaining();
      if (chunk == null) break;
      if (++chunks > maxChunks) {
        throw const FormatException('页面解压块数量超过安全限制');
      }
      if (chunk.length > expectedLength - offset) {
        throw const FormatException('页面解压大小超过声明长度');
      }
      if (chunk.isEmpty) {
        if (++emptyChunks > 64) throw const FormatException('页面解压流无进展');
      } else {
        emptyChunks = 0;
        for (var start = 0; start < chunk.length; start += 65536) {
          remaining();
          final end = (start + 65536).clamp(0, chunk.length);
          output.setRange(offset, offset + end - start, chunk, start);
          offset += end - start;
          await (yieldControl?.call() ?? Future<void>.delayed(Duration.zero))
              .timeout(remaining());
          remaining();
        }
      }
    }
    if (offset != expectedLength) throw const FormatException('页面解压长度不匹配');
    return output;
  } catch (_) {
    await cancelSafely();
    rethrow;
  } finally {
    watch.stop();
    try {
      release?.call();
    } catch (_) {
      // A platform releaseLock failure must not hide the primary error/result.
    }
  }
}
