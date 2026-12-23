import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'clipboard_native.dart'
    if (dart.library.js_interop) 'clipboard_web.dart'
    as clipboard;
import 'incoming_file.dart';
import 'clipboard_content.dart';
export 'clipboard_content.dart';
export 'incoming_file.dart';

/// One instance owns the channel. Files are buffered until the UI subscribes;
/// clipboard access is deliberately separated from initialization/import.
class NativeFiles {
  NativeFiles({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lightweight_notes/files') {
    _incoming = StreamController<IncomingFile>.broadcast(onListen: _flushFiles);
    _errors = StreamController<String>.broadcast(onListen: _flushErrors);
  }
  final MethodChannel _channel;
  late final StreamController<IncomingFile> _incoming;
  late final StreamController<String> _errors;
  final List<IncomingFile> _queuedFiles = [];
  final List<String> _queuedErrors = [];
  int _queuedBytes = 0;
  bool _disposed = false;
  bool _initialized = false;
  bool _drainAgain = false;
  Future<void>? _draining;
  bool nativeAvailable = false;

  Stream<IncomingFile> get incoming => _incoming.stream;
  Stream<String> get errors => _errors.stream;

  Future<void> initialize() async {
    if (_initialized || _disposed) return;
    _initialized = true;
    if (kIsWeb) return;
    _channel.setMethodCallHandler((call) async {
      if (_disposed) return null;
      if (call.method == 'incomingFiles') {
        await _drain();
      } else if (call.method == 'incomingFileError') {
        _emitError(call.arguments?.toString() ?? '系统传入文件失败');
      }
      return null;
    });
    await _drain();
  }

  Future<void> _drain() {
    if (_disposed) return Future.value();
    if (_draining case final pending?) {
      _drainAgain = true;
      return pending;
    }
    final completer = Completer<void>();
    _draining = completer.future;
    () async {
      try {
        do {
          _drainAgain = false;
          final values = await _channel.invokeListMethod<dynamic>(
            'getPendingFiles',
          );
          nativeAvailable = true;
          if (_disposed) break;
          for (final value in values ?? const []) {
            try {
              if (value is! Map) throw const FormatException('传入文件数据格式无效');
              final file = IncomingFile.fromMap(value);
              if (_incoming.hasListener) {
                _incoming.add(file);
              } else if (_queuedFiles.length < 32 &&
                  _queuedBytes + file.bytes.length <= 256 * 1024 * 1024) {
                _queuedFiles.add(file);
                _queuedBytes += file.bytes.length;
              } else {
                _emitError('等待导入的文件过多，请打开笔记库后分批导入');
              }
            } catch (error) {
              _emitError(error.toString());
            }
          }
        } while (_drainAgain && !_disposed);
      } on MissingPluginException {
        nativeAvailable = false;
      } on PlatformException catch (error) {
        _emitError(error.message ?? '无法接收系统传入文件');
      } catch (error) {
        _emitError('接收文件失败：$error');
      } finally {
        _draining = null;
        completer.complete();
      }
    }();
    return completer.future;
  }

  void _emitError(String message) {
    if (_disposed) return;
    if (_errors.hasListener) {
      _errors.add(message);
    } else if (_queuedErrors.length < 32) {
      _queuedErrors.add(message);
    }
  }

  void _flushFiles() {
    if (_disposed) return;
    for (final file in _queuedFiles) {
      _incoming.add(file);
    }
    _queuedFiles.clear();
    _queuedBytes = 0;
  }

  void _flushErrors() {
    if (_disposed) return;
    for (final error in _queuedErrors) {
      _errors.add(error);
    }
    _queuedErrors.clear();
  }

  /// Invoke directly from a user action to preserve browser user activation.
  Future<IncomingFile?> pasteImage() async {
    if (_disposed) throw StateError('文件接口已关闭');
    final image = await clipboard.readClipboardImage(_channel);
    if (_disposed) throw StateError('文件接口已关闭');
    return image;
  }

  Future<String?> clipboardRevision() async {
    if (_disposed) throw StateError('文件接口已关闭');
    final revision = await clipboard.readClipboardRevision(_channel);
    if (_disposed) throw StateError('文件接口已关闭');
    return revision;
  }

  Future<ClipboardContent> readClipboard({String? internalToken}) async {
    if (_disposed) throw StateError('文件接口已关闭');
    final content = await clipboard.readClipboardContent(
      _channel,
      internalToken: internalToken,
    );
    if (_disposed) throw StateError('文件接口已关闭');
    return content;
  }

  Future<void> dispose() async {
    _disposed = true;
    if (!kIsWeb && _initialized) _channel.setMethodCallHandler(null);
    _queuedFiles.clear();
    _queuedBytes = 0;
    _queuedErrors.clear();
    await _incoming.close();
    await _errors.close();
  }
}
