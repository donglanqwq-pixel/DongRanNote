import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../core/models.dart';
import 'encoded_image_size.dart';
import 'export_service.dart';
import 'library_repository.dart';
import 'media_service.dart';

const _relayByteLimit = 32 * 1024 * 1024;
const _relayPixelLimit = 24000000;

void _checkPng(Uint8List bytes) {
  if (bytes.length > _relayByteLimit) {
    throw const FormatException('图片超过 32 MiB，请缩小图片后重试');
  }
  final header = ByteData.sublistView(bytes);
  if (bytes.length < 33 ||
      header.getUint32(0) != 0x89504e47 ||
      header.getUint32(4) != 0x0d0a1a0a) {
    throw const FormatException('无法读取 PNG 图片，请重新选择后重试');
  }
}

/// A relay editor owns only this memory store. Nothing enters the user's library
/// until saveCopy is explicitly requested.
class NoteImageDraft {
  NoteImageDraft._(this.repository, this.notebook, this._store);

  final LibraryRepository repository;
  final Notebook notebook;
  final MemoryKeyValueStore _store;
  final Set<Future<void>> _operations = {};
  bool _closed = false;
  Future<void>? _closing;

  static Future<NoteImageDraft> open(Uint8List png) async {
    _checkPng(png);
    // Keep an immutable original even if the caller reuses its receive buffer.
    final original = Uint8List.fromList(png);
    late final EncodedImageSize size;
    ui.Codec? codec;
    ui.Image? decoded;
    try {
      size = await encodedImageSize(original);
      if (size.width > 8192 ||
          size.height > 8192 ||
          size.width * size.height > _relayPixelLimit) {
        throw const FormatException('图片超过 8192 像素边长或 2400 万像素，请缩小图片后重试');
      }
      // Header validation precedes the asynchronous full decode. A valid header
      // alone must not open an editor on damaged pixel data.
      codec = await ui.instantiateImageCodec(original);
      decoded = (await codec.getNextFrame()).image;
      if (decoded.width != size.width || decoded.height != size.height) {
        throw const FormatException('PNG 图片尺寸不一致，请重新选择后重试');
      }
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('PNG 图片解码失败，请重新选择后重试');
    } finally {
      decoded?.dispose();
      codec?.dispose();
    }

    final store = MemoryKeyValueStore();
    final repository = await LibraryRepository.open(store: store);
    try {
      final image = await repository.putAsset(
        original,
        filename: '图片接力.png',
        mimeType: 'image/png',
      );
      final notebook = await repository.createNotebook(
        '图片接力',
        width: size.width.toDouble(),
        height: size.height.toDouble(),
        background: PageBackground(
          kind: BackgroundKind.image,
          color: 0x00000000,
          assetId: image.id,
        ),
      );
      return NoteImageDraft._(repository, notebook, store);
    } catch (_) {
      await repository.close();
      store.records.clear();
      rethrow;
    }
  }

  void _checkOpen() {
    if (_closed) throw StateError('本次图片编辑已结束，请重新发起');
  }

  Future<T> _run<T>(Future<T> Function() action) {
    _checkOpen();
    final result = Future<T>.sync(action);
    late final Future<void> settled;
    settled = result
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() => _operations.remove(settled));
    _operations.add(settled);
    return result;
  }

  Future<Uint8List> png(
    NotePage page, {
    required bool Function() active,
  }) => _run(() {
    final source = notebook.pages.single;
    // The editing canvas may change its paper dimensions; relay output still
    // uses the original pixel rectangle, never a rounded import scale.
    final output = page.copyWith(width: source.width, height: source.height);
    return _renderRelayPage(
      repository,
      output,
      scale: 1,
      active: () => !_closed && active(),
    );
  });

  Future<void> saveCopy(
    Notebook snapshot,
    LibraryRepository destination, {
    required int expectedRestoreEpoch,
  }) => _run(() async {
    if (identical(destination, repository)) {
      throw ArgumentError('请选择需要另存的笔记库');
    }
    if (destination.restoreEpoch != expectedRestoreEpoch) {
      throw StateError('资料库已被恢复替换，请重新选择另存位置');
    }
    final archive = await repository.exportNotebookSnapshot(snapshot);
    _checkOpen();
    await destination.importNativeBatch([
      archive,
    ], expectedRestoreEpoch: expectedRestoreEpoch);
  });

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    await Future.wait(_operations.toList());
    await repository.close();
    _store.records.clear();
  }
}

/// Render only the currently selected paper face and fold state. ExportService
/// excludes editor overlays, tracing paper and watermarks.
Future<Uint8List> renderRelayPage(
  LibraryRepository repository,
  NotePage page, {
  required bool Function() active,
}) {
  if (!page.width.isFinite ||
      !page.height.isFinite ||
      page.width <= 0 ||
      page.height <= 0) {
    throw const FormatException('页面尺寸无效，请重新打开笔记后重试');
  }
  var scale = math.min(2.0, math.min(8192 / page.width, 8192 / page.height));
  // Ceil is also used by ExportService. Reserve fractional edge pixels before
  // computing a smaller scale so the output stays within the same budget.
  final pixels = (page.width * scale).ceil() * (page.height * scale).ceil();
  if (pixels > _relayPixelLimit) {
    scale *= math.sqrt((_relayPixelLimit - 32768) / pixels);
  }
  return _renderRelayPage(repository, page, scale: scale, active: active);
}

Future<Uint8List> _renderRelayPage(
  LibraryRepository repository,
  NotePage page, {
  required double scale,
  required bool Function() active,
}) async {
  final media = MediaService(repository);
  try {
    final png = await media.withExportCache(
      (cache) => ExportService(cache).renderImage(
        page,
        ExportOptions(format: ExportFormat.png, scale: scale),
        shouldContinue: active,
      ),
    );
    if (!active()) throw const ThumbnailRenderCancelled();
    _checkPng(png);
    return png;
  } finally {
    media.dispose();
  }
}
