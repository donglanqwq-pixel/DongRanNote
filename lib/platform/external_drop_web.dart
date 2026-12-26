import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui';

import 'package:web/web.dart' as web;

import 'external_drop_payload.dart';
import 'browser_note_drag_web.dart'
    show browserLocalDragActive, isCurrentWindowDrag;

const _maxBatchBytes = 32 * 1024 * 1024;
const _maxBatchItems = 8;
const _internalMime = 'application/x-dongrannote-internal-note';
// 16 MiB of base64 plus the data URI header. The encoded form is checked
// before allocating the decoded bytes.
const _maxDataUriChars = 24 * 1024 * 1024;

/// Prevents browser navigation while the receiver's route decides where to import.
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
    _enter = ((web.Event event) => _guard(event, false)).toJS;
    _over = ((web.Event event) => _guard(event, true)).toJS;
    _drop = ((web.Event event) => _handleDrop(event as web.DragEvent)).toJS;
    web.document.addEventListener(
      'dragenter',
      _enter,
      web.AddEventListenerOptions(capture: true),
    );
    web.document.addEventListener(
      'dragover',
      _over,
      web.AddEventListenerOptions(capture: true),
    );
    web.document.addEventListener(
      'drop',
      _drop,
      web.AddEventListenerOptions(capture: true),
    );
  }
  final bool Function(Offset) accept;
  final Future<void> Function(List<ExternalDropPayload>, List<String>) onDrop;
  final bool Function(Offset) onBegin;
  final void Function(String) onError;
  final bool documents, pdf;
  final int viewId;

  bool _acceptDocument(String name) =>
      switch (ExternalDropPayload.documentExtension(name)) {
        'pdf' || 'md' || 'markdown' => documents || pdf,
        'dlnote' => documents,
        _ => false,
      };
  late final JSFunction _enter, _over, _drop;
  final web.EventListenerOptions _options = web.EventListenerOptions(
    capture: true,
  );
  final Set<web.AbortController> _aborts = {};
  bool _disposed = false, _busy = false;

  Offset _point(web.DragEvent event) =>
      Offset(event.clientX.toDouble(), event.clientY.toDouble());

  bool _isInternal(web.DataTransfer data) =>
      data.types.toDart.any((type) => type.toDart == _internalMime) &&
      (browserLocalDragActive ||
          isCurrentWindowDrag(data) ||
          !data.types.toDart.any(
            (type) =>
                type.toDart == 'Files' ||
                type.toDart.toLowerCase() == 'text/plain',
          ));

  bool _hasExternalOffer(web.DataTransfer data) {
    for (final type in data.types.toDart) {
      final value = type.toDart.toLowerCase();
      if (value == 'files' ||
          value.startsWith('image/') ||
          value == 'text/html' ||
          value == 'text/uri-list' ||
          value.startsWith('text/plain')) {
        return true;
      }
    }
    final items = data.items;
    for (var i = 0; i < items.length; i++) {
      if (items[i].kind == 'file') return true;
    }
    return false;
  }

  /// Capture phase only prevents the browser from opening a dropped file or
  /// image as a new tab. It never stops propagation into Flutter or the
  /// application's own note drag handlers.
  void _guard(web.Event event, bool over) {
    if (_disposed) return;
    final e = event as web.DragEvent;
    final data = e.dataTransfer;
    if (data == null || _isInternal(data) || !_hasExternalOffer(data)) return;
    e.preventDefault();
    if (over) data.dropEffect = accept(_point(e)) ? 'copy' : 'none';
  }

  void _handleDrop(web.DragEvent event) {
    if (_disposed) return;
    final data = event.dataTransfer;
    if (data == null || _isInternal(data) || !_hasExternalOffer(data)) return;
    // DataTransfer contents are only readable during the drop event.
    event.preventDefault();
    final point = _point(event);
    final accepted = accept(point);
    final files = <web.File>[];
    final fileList = data.files;
    for (var i = 0; i < fileList.length; i++) {
      final file = fileList.item(i);
      if (file != null) files.add(file);
    }
    if (files.isEmpty) {
      // Some browsers expose file items before they appear in files.
      final items = data.items;
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        if (item.kind != 'file') continue;
        final file = item.getAsFile();
        if (file != null) files.add(file);
      }
    }
    final html = data.getData('text/html');
    final uriList = data.getData('text/uri-list');
    final text = data.getData('text/plain');
    // A rejected location must still cancel navigation, but must not import.
    if (!accepted) return;
    if (files.isNotEmpty) {
      files.removeWhere(
        (file) =>
            !_acceptDocument(file.name) &&
            !file.name.toLowerCase().endsWith('.txt') &&
            !ExternalDropPayload.isImageName(file.name) &&
            !const {
              'image/png',
              'image/jpeg',
              'image/webp',
              'image/bmp',
            }.contains(file.type.toLowerCase()),
      );
      // An explicit plain-text item can accompany file attachments. HTML and
      // URI offers describe the same dragged web content, so their plain-text
      // representation must not be inserted as an extra caption or link.
      final plainText = html.isEmpty && uriList.trim().isEmpty ? text : '';
      if (files.isNotEmpty || plainText.trim().isNotEmpty) {
        _receive(files, '', '', plainText, point);
      }
      return;
    } else if (html.isEmpty &&
        (text.trim().isEmpty || uriList.trim().isNotEmpty)) {
      return;
    }
    _receive(files, html, uriList, text, point);
  }

  Future<void> _receive(
    List<web.File> files,
    String html,
    String uriList,
    String text,
    Offset point,
  ) async {
    if (_disposed) return;
    if (_busy) {
      onError('正在导入，请稍后再拖入');
      return;
    }
    if (!onBegin(point)) {
      onError('未找到可放置的位置');
      return;
    }
    _busy = true;
    try {
      final failures = <String>[];
      final payloads = files.isNotEmpty
          ? await _fromFiles(files, point, failures, accompanyingText: text)
          : await _fromOffer(html, uriList, text, point, failures);
      if (_disposed) return;
      if (payloads.isNotEmpty) {
        await onDrop(payloads, failures);
      } else if (failures.isNotEmpty) {
        onError(failures.join('\n'));
      }
    } catch (e) {
      if (!_disposed) {
        onError(e is FormatException ? e.message : '拖入失败，请使用导入图片或粘贴');
      }
    } finally {
      _busy = false;
    }
  }

  Future<List<ExternalDropPayload>> _fromOffer(
    String html,
    String uriList,
    String text,
    Offset point,
    List<String> failures,
  ) async {
    final sources = _imageSources(html, uriList);
    if (sources.isNotEmpty) return _fromSources(sources, point, failures);
    if (text.trim().isEmpty || uriList.trim().isNotEmpty) return const [];
    return [
      ExternalDropPayload(
        position: point,
        text: ExternalDropPayload.validateText(text),
      ),
    ];
  }

  Future<List<ExternalDropPayload>> _fromFiles(
    List<web.File> files,
    Offset point,
    List<String> failures, {
    required String accompanyingText,
  }) async {
    // Count and aggregate declared sizes are checked before reading any bytes.
    final hasText = accompanyingText.trim().isNotEmpty;
    if (files.length + (hasText ? 1 : 0) > _maxBatchItems) {
      throw FormatException(
        documents || pdf ? '每次最多拖入 8 项' : '每次最多拖入 8 张图片或文字',
      );
    }
    var total = 0, documentBytes = 0;
    for (final file in files) {
      if (_acceptDocument(file.name)) {
        documentBytes += file.size;
      } else if (!file.name.toLowerCase().endsWith('.txt')) {
        total += file.size;
      }
    }
    if (documentBytes > ExternalDropPayload.maxDocumentBytes) {
      throw const FormatException('拖入文件为空或文档合计超过 128 MiB');
    }
    if (total > _maxBatchBytes) {
      throw const FormatException('每批拖入内容不能超过 32 MiB');
    }
    final payloads = <ExternalDropPayload>[];
    for (final file in files) {
      if (_disposed) return const [];
      try {
        final document = _acceptDocument(file.name);
        final plainText = file.name.toLowerCase().endsWith('.txt');
        if (document) {
          if (file.size <= 0) {
            throw const FormatException('拖入文件为空或文档合计超过 128 MiB');
          }
        } else if (plainText) {
          if (file.size <= 0 ||
              file.size > 4 * ExternalDropPayload.maxTextLength) {
            throw const FormatException('拖入文字为空或超过 10 万字符');
          }
        } else if (file.size <= 0 ||
            file.size > ExternalDropPayload.maxImageBytes) {
          throw const FormatException('拖入图片为空或超过 16 MiB');
        }
        final bytes = (await file.arrayBuffer().toDart).toDart.asUint8List();
        if (_disposed) return const [];
        if (document) {
          payloads.add(
            ExternalDropPayload.prepareDocument(bytes, file.name, point),
          );
        } else if (plainText) {
          payloads.add(
            ExternalDropPayload(
              position: point,
              name: file.name,
              text: ExternalDropPayload.validateText(utf8.decode(bytes)),
            ),
          );
        } else {
          payloads.add(
            await ExternalDropPayload.prepareImage(
              bytes,
              point,
              name: file.name,
            ),
          );
        }
      } catch (error) {
        failures.add(_itemError(error));
      }
    }
    if (hasText) {
      try {
        payloads.add(
          ExternalDropPayload(
            position: point,
            text: ExternalDropPayload.validateText(accompanyingText),
          ),
        );
      } catch (error) {
        failures.add(_itemError(error));
      }
    }
    return payloads;
  }

  String _itemError(Object error) =>
      error is FormatException ? error.message : '拖入失败，请使用导入图片或粘贴';

  /// Extract only explicit img src values from the template contents. Template
  /// contents belong to a separate document without a browsing context, so
  /// parsing exposes fields without loading or executing other HTML. A relative
  /// src is never resolved again: the source document already resolved it
  /// before putting resource URLs into text/uri-list (WHATWG drag-and-drop
  /// 6.11.5), so the listed URI is the image itself, and any base element in
  /// the fragment cannot influence it.
  List<String> _imageSources(String html, String uriList) {
    if (html.isEmpty) return const [];
    final template = web.HTMLTemplateElement()..innerHTML = html.toJS;
    final images = template.content.querySelectorAll('img');
    final rawSources = <String>[];
    for (var i = 0; i < images.length; i++) {
      final element = images.item(i) as web.Element?;
      final raw = element?.getAttribute('src')?.trim() ?? '';
      if (raw.isNotEmpty) rawSources.add(raw);
    }
    if (rawSources.isEmpty) return const [];
    final relativeCount = rawSources.where((raw) {
      final parsed = Uri.tryParse(raw);
      return parsed == null || !parsed.hasScheme;
    }).length;
    if (relativeCount == 0) return rawSources;
    final uris = _validUris(uriList);
    if (rawSources.length == 1 && uris.length == 1) {
      return [uris.single.toString()];
    }
    if (uris.length == rawSources.length) {
      // Absolute sources anchor the ordered mapping. A mixed batch is safe
      // only when every such anchor matches its already-resolved resource;
      // never reorder links or resolve a relative src against the target.
      for (var i = 0; i < rawSources.length; i++) {
        final source = Uri.tryParse(rawSources[i]);
        if (source?.hasScheme == true && source != uris[i]) {
          throw const FormatException('图片地址不完整');
        }
      }
      return [
        for (var i = 0; i < rawSources.length; i++)
          Uri.tryParse(rawSources[i])?.hasScheme == true
              ? rawSources[i]
              : uris[i].toString(),
      ];
    }
    throw const FormatException('图片地址不完整');
  }

  List<Uri> _validUris(String value) {
    final uris = <Uri>[];
    for (final line in value.split(RegExp(r'\r?\n'))) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      final uri = Uri.tryParse(trimmed);
      if (uri != null && uri.hasScheme) uris.add(uri);
    }
    return uris;
  }

  Future<List<ExternalDropPayload>> _fromSources(
    List<String> sources,
    Offset point,
    List<String> failures,
  ) async {
    if (sources.length > _maxBatchItems) {
      throw const FormatException('每次最多拖入 8 张图片');
    }
    final payloads = <ExternalDropPayload>[];
    var total = 0;
    for (final source in sources) {
      if (_disposed) return const [];
      try {
        final bytes = await _loadSource(source, _maxBatchBytes - total);
        total += bytes.length;
        payloads.add(await ExternalDropPayload.prepareImage(bytes, point));
      } catch (error) {
        failures.add(_itemError(error));
      }
    }
    return payloads;
  }

  Future<Uint8List> _loadSource(String source, int remaining) async {
    final scheme = Uri.tryParse(source)?.scheme.toLowerCase() ?? '';
    if (scheme == 'data') return _decodeDataUri(source, remaining);
    if (scheme != 'http' && scheme != 'https') {
      throw const FormatException('仅支持 http/https 或 data 图片地址');
    }
    return _fetchImage(source, remaining);
  }

  Uint8List _decodeDataUri(String source, int remaining) {
    if (source.length > _maxDataUriChars) {
      throw const FormatException('拖入图片为空或超过 16 MiB');
    }
    final data = Uri.tryParse(source)?.data;
    if (data == null) throw const FormatException('图片地址无效');
    final mime = data.mimeType.toLowerCase();
    if (mime.isNotEmpty && !mime.startsWith('image/')) {
      throw const FormatException('拖入的地址不是图片');
    }
    final bytes = data.contentAsBytes();
    _checkLength(bytes.length, remaining);
    return bytes;
  }

  void _checkLength(int length, int remaining) {
    if (length <= 0 || length > ExternalDropPayload.maxImageBytes) {
      throw const FormatException('拖入图片为空或超过 16 MiB');
    }
    if (length > remaining) {
      throw const FormatException('每批拖入内容不能超过 32 MiB');
    }
  }

  Future<Uint8List> _fetchImage(String source, int remaining) async {
    final controller = web.AbortController();
    _aborts.add(controller);
    web.ReadableStreamDefaultReader? reader;
    try {
      web.Response response;
      try {
        response = await web.window
            .fetch(
              source.toJS,
              web.RequestInit(credentials: 'omit', signal: controller.signal),
            )
            .toDart;
      } catch (_) {
        if (_disposed) throw const FormatException('已取消');
        throw const FormatException('图片下载失败，可能受站点跨域限制或网络不可用');
      }
      if (!response.ok) {
        throw FormatException('图片请求失败（HTTP ${response.status}）');
      }
      final type = response.headers.get('content-type');
      if (type != null && type.isNotEmpty) {
        final mime = type.split(';').first.trim().toLowerCase();
        if (!mime.startsWith('image/')) {
          throw const FormatException('拖入的地址不是图片');
        }
      }
      final declared = int.tryParse(
        response.headers.get('content-length') ?? '',
      );
      if (declared != null) _checkLength(declared, remaining);
      final body = response.body;
      if (body == null) throw const FormatException('图片内容为空');
      reader = body.getReader() as web.ReadableStreamDefaultReader;
      final builder = BytesBuilder(copy: false);
      var total = 0;
      while (true) {
        if (_disposed) throw const FormatException('已取消');
        final result = await reader.read().toDart;
        if (result.done) break;
        final chunk = result.value;
        if (chunk == null) continue;
        final bytes = (chunk as JSUint8Array).toDart;
        total += bytes.length;
        _checkLength(total, remaining);
        builder.add(bytes);
      }
      final bytes = builder.takeBytes();
      _checkLength(bytes.length, remaining);
      return bytes;
    } catch (_) {
      // Every failure exits by ending the request before the controller leaves
      // the active set; otherwise dispose can no longer cancel it.
      controller.abort();
      rethrow;
    } finally {
      if (reader != null) {
        try {
          await reader.cancel().toDart;
        } catch (_) {}
        reader.releaseLock();
      }
      _aborts.remove(controller);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final controller in _aborts.toList()) {
      controller.abort();
    }
    _aborts.clear();
    web.document.removeEventListener('dragenter', _enter, _options);
    web.document.removeEventListener('dragover', _over, _options);
    web.document.removeEventListener('drop', _drop, _options);
  }
}
