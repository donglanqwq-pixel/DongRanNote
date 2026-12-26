import 'dart:async';

import 'package:flutter/services.dart';

import 'external_drop_payload.dart';
import 'native_drag_source.dart' show NativeDragRegistry;

class ExternalDropReceiver {
  ExternalDropReceiver({
    required this.accept,
    required this.onDrop,
    required this.onBegin,
    required this.onError,
    this.documents = false,
    this.pdf = false,
    this.viewId = 0,
  }) {
    _receiverStacks.putIfAbsent(_channel.name, () => []);
    _receivers.add(this);
    if (_receivers.length == 1) {
      _channel.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'prepareDrag':
            final request = call.arguments;
            return request is Map
                ? NativeDragRegistry.prepare(
                    request['id'] as String,
                    request['index'] as int,
                  )
                : NativeDragRegistry.prepare(request as String);
          case 'retainDrag':
            NativeDragRegistry.retain(call.arguments as String);
            return null;
          case 'releaseDrag':
            NativeDragRegistry.release(call.arguments as String);
            return null;
          case 'discardDrag':
            NativeDragRegistry.discardUnretained(call.arguments as String);
            return null;
          case 'dragStarted':
            NativeDragRegistry.started(call.arguments as String);
            return null;
          case 'dragEnded':
            NativeDragRegistry.ended(call.arguments as String);
            return null;
          case 'localDrag':
            final value = call.arguments as Map;
            final x = value['x'] as num?, y = value['y'] as num?;
            return NativeDragRegistry.target(
              value['id'] as String,
              x == null || y == null
                  ? null
                  : Offset(x.toDouble(), y.toDouble()),
              value['commit'] == true,
            );
        }
        return _receivers.lastOrNull?._handle(call);
      });
    }
    _activate();
  }

  void _activate() {
    _receiving = false;
    _channel
        .invokeMethod<void>('enable', {
          'receiver': _id,
          'documents': documents,
          'pdf': pdf,
        })
        .catchError((Object _) {});
  }

  Future<Object?> _handle(MethodCall call) async {
    if (_disposed) return false;
    final args = call.arguments;
    if (args is! Map || args['receiver'] != _id) return false;
    if (call.method == 'dropError') {
      _receiving = false;
      onError(args['message']?.toString() ?? '拖入失败');
      return false;
    }
    if (call.method == 'dropBegin') {
      if (_receiving) return false;
      final point = Offset(
        (args['x'] as num).toDouble(),
        (args['y'] as num).toDouble(),
      );
      _receiving = accept(point) && onBegin(point);
      return _receiving;
    }
    if (call.method != 'dropBatch' || !_receiving) return false;
    try {
      final values = args['items'] as List;
      if (values.isEmpty) return true;
      if (values.length > 8) {
        throw const FormatException('拖入数量超限');
      }
      var total = 0, documentBytes = 0;
      // Enforce whole-batch budgets before preparing any independent item.
      for (final value in values.whereType<Map>()) {
        final bytes = value['bytes'];
        if (bytes is! Uint8List) continue;
        if (value['document'] == true) {
          final name = value['name'];
          if (name is! String ||
              (!documents &&
                  !(pdf &&
                      const {'pdf', 'md', 'markdown'}.contains(
                        ExternalDropPayload.documentExtension(name),
                      )))) {
            continue;
          }
          documentBytes += bytes.length;
        } else {
          total += bytes.length;
        }
      }
      if (documentBytes > ExternalDropPayload.maxDocumentBytes) {
        throw const FormatException('拖入文档合计不能超过 128 MiB');
      }
      if (total > 32 * 1024 * 1024) {
        throw const FormatException('每批拖入内容不能超过 32 MiB');
      }
      final payloads = <ExternalDropPayload>[];
      final failures = <Object>[];
      for (final raw in values) {
        if (_disposed || !identical(_receivers.lastOrNull, this)) return false;
        try {
          final value = Map<Object?, Object?>.from(raw as Map);
          final point = Offset(
            (value['x'] as num).toDouble(),
            (value['y'] as num).toDouble(),
          );
          final bytes = value['bytes'];
          if (bytes is Uint8List) {
            final name = value['name'] as String?;
            if (value['document'] == true) {
              if (name == null ||
                  (!documents &&
                      !(pdf &&
                          const {'pdf', 'md', 'markdown'}.contains(
                            ExternalDropPayload.documentExtension(name),
                          )))) {
                continue;
              }
              payloads.add(
                ExternalDropPayload.prepareDocument(bytes, name, point),
              );
              continue;
            }
            payloads.add(
              await ExternalDropPayload.prepareImage(bytes, point, name: name),
            );
          } else {
            payloads.add(
              ExternalDropPayload(
                position: point,
                text: ExternalDropPayload.validateText(value['text'] as String),
              ),
            );
          }
        } catch (error) {
          failures.add(error);
        }
      }
      if (!_disposed && identical(_receivers.lastOrNull, this)) {
        if (payloads.isNotEmpty) {
          await onDrop(payloads, [
            for (final error in failures)
              error is FormatException ? error.message : error.toString(),
          ]);
        } else if (failures.isNotEmpty) {
          onError('拖入失败：${failures.join('\n')}');
        }
      }
      return payloads.isNotEmpty || failures.isEmpty;
    } catch (e) {
      if (!_disposed && identical(_receivers.lastOrNull, this)) {
        onError('拖入失败：$e');
      }
      return false;
    } finally {
      _receiving = false;
    }
  }

  late final MethodChannel _channel = NativeDragRegistry.channelForView(viewId);
  static final _receiverStacks = <String, List<ExternalDropReceiver>>{};
  List<ExternalDropReceiver> get _receivers =>
      _receiverStacks[_channel.name] ?? const [];
  static int _lastId = 0;
  final int _id = ++_lastId;
  final bool Function(Offset) accept;
  final Future<void> Function(List<ExternalDropPayload>, List<String>) onDrop;
  final bool Function(Offset) onBegin;
  final void Function(String) onError;
  final bool documents, pdf;
  final int viewId;
  bool _disposed = false, _receiving = false;
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final wasActive = identical(_receivers.lastOrNull, this);
    _receivers.remove(this);
    if (!wasActive) return;
    final previous = _receivers.lastOrNull;
    if (previous != null) {
      previous._activate();
    } else {
      _channel.setMethodCallHandler(null);
      _receiverStacks.remove(_channel.name);
      unawaited(
        _channel.invokeMethod<void>('disable').catchError((Object _) {}),
      );
    }
  }
}
