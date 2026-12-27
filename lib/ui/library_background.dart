import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/encoded_image_size.dart';
import '../data/image_import.dart';
import '../data/library_repository.dart';
import 'common.dart';
import 'note_menu.dart';
import 'menu_motion.dart';
import 'setting_choice.dart';

const _maximumBytes = 16 * 1024 * 1024;
const _maximumPixels = 64000000;
const _maximumDecodeEdge = 2048;
const _bundledBackground = 'assets/branding/winter-window.jpg';
// A cover crop aligned at the oil lamp's normalized x keeps it at 2/3
// even when a portrait viewport loses the sides of the artwork.

/// The same adaptive backdrop for the library and its settings page.
class LibraryGlassSurface extends StatelessWidget {
  const LibraryGlassSurface({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => NoteGlassSurface(
    radius: 0,
    borderColor: Colors.transparent,
    backgroundBlurSigma: 0,
    reveal: 1,
    child: child,
  );
}

void _checkBytes(Uint8List bytes) {
  if (bytes.isEmpty || bytes.length > _maximumBytes) {
    throw const FormatException('背景图片上限为 16 MiB');
  }
}

void _checkSize(EncodedImageSize size) {
  if (size.width * size.height > _maximumPixels) {
    throw const FormatException('背景图片上限为 6400 万像素');
  }
}

({int width, int height}) _decodeSize(
  EncodedImageSize source,
  Size viewport,
  double dpr,
) {
  final cover = math.max(
    viewport.width * dpr / source.width,
    viewport.height * dpr / source.height,
  );
  final scale = math.min(
    1.0,
    math.min(cover, _maximumDecodeEdge / math.max(source.width, source.height)),
  );
  return (
    width: math.max(1, (source.width * scale).floor()),
    height: math.max(1, (source.height * scale).floor()),
  );
}

class _BackgroundImage {
  const _BackgroundImage(this.bytes, this.size, this.identity);
  final Uint8List bytes;
  final EncodedImageSize size;
  final Object identity;
}

/// Animated source files contribute only their first frame to the library.
class _StillImage extends ImageProvider<_StillImage> {
  const _StillImage(this.bytes, this.width, this.height);
  final Uint8List bytes;
  final int width, height;

  @override
  Future<_StillImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _StillImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(_firstFrame());

  Future<ImageInfo> _firstFrame() async {
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: width,
      targetHeight: height,
      allowUpscaling: false,
    );
    try {
      final frame = await codec.getNextFrame();
      return ImageInfo(image: frame.image);
    } finally {
      codec.dispose();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _StillImage &&
      identical(bytes, other.bytes) &&
      width == other.width &&
      height == other.height;

  @override
  int get hashCode => Object.hash(bytes, width, height);
}

class _WeightedBackground {
  const _WeightedBackground(this.image, this.weight);
  final _BackgroundImage? image;
  final double weight;
}

/// Retain the currently visible mixture when another image arrives mid-fade.
class _BackgroundTransition extends StatefulWidget {
  const _BackgroundTransition({
    super.key,
    required this.image,
    required this.blurWallpaper,
  });
  final _BackgroundImage? image;
  final bool blurWallpaper;

  @override
  State<_BackgroundTransition> createState() => _BackgroundTransitionState();
}

class _BackgroundTransitionState extends State<_BackgroundTransition>
    with SingleTickerProviderStateMixin {
  late final _blurFilter = ui.ImageFilter.blur(
    sigmaX: 10,
    sigmaY: 10,
    tileMode: ui.TileMode.clamp,
  );
  late final _motion = AnimationController(
    vsync: this,
    animationBehavior: AnimationBehavior.preserve,
    duration: const Duration(milliseconds: 220),
    value: 1,
  )..addStatusListener(_statusChanged);
  late _BackgroundImage? _target = widget.image;
  late Map<Object?, _WeightedBackground> _from = {
    _target?.identity: _WeightedBackground(_target, 1),
  };

  Map<Object?, _WeightedBackground> _weights() {
    final t = _motion.value;
    final result = <Object?, _WeightedBackground>{
      for (final entry in _from.entries)
        entry.key: _WeightedBackground(
          entry.value.image,
          entry.value.weight * (1 - t),
        ),
    };
    final key = _target?.identity;
    result[key] = _WeightedBackground(_target, (result[key]?.weight ?? 0) + t);
    return result;
  }

  void _statusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _from = {_target?.identity: _WeightedBackground(_target, 1)};
    }
  }

  @override
  void didUpdateWidget(_BackgroundTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image?.identity == widget.image?.identity) return;
    _from = _weights();
    _target = widget.image;
    _motion.forward(from: 0);
  }

  Widget _surface(_BackgroundImage? image, Color base, MediaQueryData media) {
    if (image == null) return ColoredBox(color: base);
    final target = _decodeSize(image.size, media.size, media.devicePixelRatio);
    return ColoredBox(
      color: base,
      child: Image(
        image: _StillImage(image.bytes, target.width, target.height),
        fit: BoxFit.cover,
        alignment: Alignment.topCenter,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => const SizedBox.expand(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final base = Theme.of(context).scaffoldBackgroundColor;
    return AnimatedBuilder(
      animation: _motion,
      builder: (context, _) {
        final weights = _weights();
        final targetKey = _target?.identity;
        // A zero-weight target stays laid out so the precached image can attach
        // its stream before the first visible animation frame.
        weights.putIfAbsent(targetKey, () => _WeightedBackground(_target, 0));
        var cumulative = 0.0;
        // Every surface includes its base, and the first positive weight has
        // alpha 1. An opaque base therefore needs no extra backing planes.
        // Translucent themes retain their original source-over composition.
        final opaqueBase = base.a == 1;
        final children = <Widget>[if (!opaqueBase) ColoredBox(color: base)];
        for (final entry in weights.entries) {
          final weight = entry.value.weight;
          final isTarget = entry.key == targetKey;
          if (weight <= 0 && !isTarget) continue;
          cumulative += weight;
          final alpha = weight <= 0 ? 0.0 : weight / cumulative;
          children.add(
            KeyedSubtree(
              key: entry.key == null
                  ? const ValueKey('no-background')
                  : ObjectKey(entry.key),
              child: Opacity(
                opacity: alpha.clamp(0.0, 1.0),
                child: KeyedSubtree(
                  key: isTarget
                      ? const ValueKey('library-background-current')
                      : null,
                  child: _surface(entry.value.image, base, media),
                ),
              ),
            ),
          );
        }
        return ImageFiltered(
          enabled:
              widget.blurWallpaper &&
              (!opaqueBase ||
                  weights.values.any(
                    (entry) => entry.image != null && entry.weight > 0,
                  )),
          imageFilter: _blurFilter,
          child: Stack(fit: StackFit.expand, children: children),
        );
      },
    );
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }
}

/// Editor chrome only; paper and exports keep their own backgrounds.
class EditorWindowBackground extends StatelessWidget {
  const EditorWindowBackground({
    super.key,
    required this.repository,
    required this.child,
  });
  final LibraryRepository repository;
  final Widget child;

  @override
  Widget build(BuildContext context) => LibraryBackground(
    repository: repository,
    editorWindow: true,
    child: child,
  );
}

/// A non-interactive, bounded raster beneath the complete library foreground.
class LibraryBackground extends StatefulWidget {
  const LibraryBackground({
    super.key,
    required this.repository,
    required this.child,
    this.blurWallpaper = false,
    this.editorWindow = false,
  });
  final LibraryRepository repository;
  final Widget child;
  final bool blurWallpaper;
  final bool editorWindow;
  String get settingKey => editorWindow
      ? editorWindowBackgroundSettingKey
      : libraryBackgroundSettingKey;

  @override
  State<LibraryBackground> createState() => _LibraryBackgroundState();
}

typedef _WallpaperKey = (String?, bool, int);

class _LibraryBackgroundState extends State<LibraryBackground> {
  // Library and settings are separate routes. Share the live library image
  // so Flutter can reuse its decoded frame instead of fading in a second copy.
  static final _libraryImage =
      Expando<(_WallpaperKey, WeakReference<_BackgroundImage>)>();
  _WallpaperKey? _requested;
  int _generation = 0;
  _BackgroundImage? _image;

  @override
  void initState() {
    super.initState();
    widget.repository.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(LibraryBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository ||
        oldWidget.editorWindow != widget.editorWindow) {
      oldWidget.repository.removeListener(_sync);
      widget.repository.addListener(_sync);
      _requested = null;
      _sync();
    }
  }

  void _sync() {
    final repo = widget.repository;
    final key = (
      repo.settings[widget.settingKey] as String?,
      !widget.editorWindow && !repo.settings.containsKey(widget.settingKey),
      repo.restoreEpoch,
    );
    if (_requested == key) return;
    _requested = key;
    final generation = ++_generation;
    if (key.$1 == null && !key.$2) {
      if (!widget.editorWindow) _libraryImage[repo] = null;
      if (_image != null) setState(() => _image = null);
      return;
    }
    final cached = widget.editorWindow ? null : _libraryImage[repo];
    if (cached != null && cached.$1 == key) {
      final image = cached.$2.target;
      if (image != null) {
        setState(() => _image = image);
        return;
      }
    }
    unawaited(_load(repo, key.$1, generation));
  }

  Future<void> _load(LibraryRepository repo, String? id, int generation) async {
    try {
      final Uint8List? original;
      if (id == null) {
        final bundled = await rootBundle.load(_bundledBackground);
        original = Uint8List.sublistView(bundled);
      } else {
        final asset = repo.assets[id];
        if (asset == null || asset.size > _maximumBytes) return;
        original = await repo.readAsset(id);
      }
      if (original == null || !mounted || generation != _generation) return;
      _checkBytes(original);
      final bytes = await imageDecodeBytes(original);
      if (!mounted || generation != _generation) return;
      _checkBytes(bytes);
      final size = await encodedImageSize(bytes);
      _checkSize(size);
      if (!mounted || generation != _generation) return;
      final media = MediaQuery.of(context);
      final target = _decodeSize(size, media.size, media.devicePixelRatio);
      final provider = _StillImage(bytes, target.width, target.height);
      Object? failure;
      await precacheImage(
        provider,
        context,
        onError: (error, _) => failure = error,
      );
      if (!mounted || generation != _generation || failure != null) return;
      final image = _BackgroundImage(bytes, size, Object());
      if (!widget.editorWindow) {
        _libraryImage[repo] = (_requested!, WeakReference(image));
      }
      setState(() => _image = image);
    } catch (_) {
      // Keep the previous raster and the library usable; settings can reselect.
    }
  }

  @override
  Widget build(BuildContext context) {
    final wallpaper = _BackgroundTransition(
      key: const ValueKey('library-background-transition'),
      image: _image,
      blurWallpaper: widget.blurWallpaper,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        if (Theme.of(context).scaffoldBackgroundColor.a != 1)
          ColoredBox(color: Theme.of(context).scaffoldBackgroundColor),
        Positioned.fill(
          child: IgnorePointer(
            child: ExcludeSemantics(child: RepaintBoundary(child: wallpaper)),
          ),
        ),
        widget.child,
      ],
    );
  }

  @override
  void dispose() {
    ++_generation;
    widget.repository.removeListener(_sync);
    super.dispose();
  }
}

enum _BackgroundAction { choose, reset, remove }

class EditorWindowBackgroundSetting extends StatelessWidget {
  const EditorWindowBackgroundSetting({
    super.key,
    required this.repository,
    this.enabled = true,
    this.onBusyChanged,
  });
  final LibraryRepository repository;
  final bool enabled;
  final ValueChanged<bool>? onBusyChanged;

  @override
  Widget build(BuildContext context) => LibraryBackgroundSetting(
    repository: repository,
    enabled: enabled,
    onBusyChanged: onBusyChanged,
    editorWindow: true,
  );
}

class LibraryBackgroundSetting extends StatefulWidget {
  const LibraryBackgroundSetting({
    super.key,
    required this.repository,
    this.enabled = true,
    this.onBusyChanged,
    this.editorWindow = false,
  });
  final LibraryRepository repository;
  final bool enabled;
  final bool editorWindow;
  String get settingKey => editorWindow
      ? editorWindowBackgroundSettingKey
      : libraryBackgroundSettingKey;
  final ValueChanged<bool>? onBusyChanged;

  @override
  State<LibraryBackgroundSetting> createState() =>
      _LibraryBackgroundSettingState();
}

class _LibraryBackgroundSettingState extends State<LibraryBackgroundSetting> {
  bool _busy = false;

  Future<void> _perform(_BackgroundAction action) async {
    if (_busy || !widget.enabled) return;
    final repo = widget.repository;
    final epoch = repo.restoreEpoch;
    setState(() => _busy = true);
    widget.onBusyChanged?.call(true);
    try {
      if (action != _BackgroundAction.choose) {
        if (widget.editorWindow) {
          await repo.setEditorWindowBackground(
            null,
            expectedRestoreEpoch: epoch,
          );
        } else {
          await repo.setLibraryBackground(
            null,
            expectedRestoreEpoch: epoch,
            useBundledDefault: action == _BackgroundAction.reset,
          );
        }
        return;
      }
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
        allowMultiple: false,
      );
      if (!mounted ||
          result == null ||
          result.files.isEmpty ||
          repo.restoreEpoch != epoch) {
        return;
      }
      final file = result.files.single;
      final original = file.bytes;
      if (original == null) throw const FormatException('无法读取所选图片');
      _checkBytes(original);
      final prepared = await prepareImageImport(original, file.name);
      if (!mounted || repo.restoreEpoch != epoch) return;
      _checkBytes(prepared.bytes);
      final bytes = await imageDecodeBytes(prepared.bytes);
      final size = await encodedImageSize(bytes);
      _checkSize(size);
      final target = _decodeSize(size, const Size.square(2048), 1);
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: target.width,
        targetHeight: target.height,
        allowUpscaling: false,
      );
      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }
      if (!mounted || repo.restoreEpoch != epoch) return;
      final save = widget.editorWindow
          ? repo.setEditorWindowBackground
          : repo.setLibraryBackground;
      await save(
        prepared.bytes,
        filename: prepared.filename,
        mimeType: _mimeType(prepared.filename),
        expectedRestoreEpoch: epoch,
      );
    } catch (error) {
      if (mounted && repo.restoreEpoch == epoch) {
        showNotice(context, '背景图片未更改：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        widget.onBusyChanged?.call(false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.repository,
    builder: (context, _) {
      final selected = widget.repository.settings[widget.settingKey] != null;
      final bundled =
          !widget.editorWindow &&
          !widget.repository.settings.containsKey(widget.settingKey);
      final enabled = widget.enabled && !_busy;
      return Row(
        children: [
          Expanded(
            child: IgnorePointer(
              ignoring: !enabled,
              child: ExcludeFocus(
                excluding: !enabled,
                child: ExcludeSemantics(
                  excluding: !enabled,
                  child: SettingChoice<_BackgroundAction>(
                    isChoice: false,
                    label: widget.editorWindow ? '笔记窗口背景' : '笔记库背景',
                    valueLabel: bundled
                        ? '冬日窗边'
                        : selected
                        ? '自定义'
                        : '关闭',
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: _BackgroundAction.choose,
                        enabled: enabled,
                        child: ListTile(
                          leading: const Icon(LucideIcons.imagePlus),
                          title: Text(selected ? '更换图片' : '选择图片'),
                          contentPadding: EdgeInsets.zero,
                        ),
                      ),
                      if (!bundled && !widget.editorWindow)
                        const PopupMenuItem(
                          value: _BackgroundAction.reset,
                          child: ListTile(
                            leading: Icon(LucideIcons.rotateCcw),
                            title: Text('恢复默认背景'),
                            contentPadding: EdgeInsets.zero,
                          ),
                        ),
                      if (selected || bundled)
                        PopupMenuItem(
                          value: _BackgroundAction.remove,
                          enabled: enabled,
                          textStyle: noteDestructiveTextStyle,
                          child: const ListTile(
                            leading: Icon(LucideIcons.trash2),
                            title: Text('移除背景'),
                            contentPadding: EdgeInsets.zero,
                          ),
                        ),
                    ],
                    onSelected: _perform,
                  ),
                ),
              ),
            ),
          ),
          NotePresence(
            visible: _busy,
            axis: Axis.horizontal,
            duration: const Duration(milliseconds: 180),
            reverseDuration: const Duration(milliseconds: 120),
            child: const Padding(
              key: ValueKey('library-background-progress'),
              padding: EdgeInsets.only(right: 16),
              child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
        ],
      );
    },
  );
}

String _mimeType(String filename) =>
    switch (filename.toLowerCase().split('.').last) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      'heic' => 'image/heic',
      'heif' => 'image/heif',
      _ => 'application/octet-stream',
    };
