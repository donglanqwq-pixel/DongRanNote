import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../data/library_repository.dart';
import '../data/library_timeline.dart';
import 'app_theme.dart';
import 'menu_motion.dart';
import 'note_busy_overlay.dart';
import 'note_menu.dart' show NoteGlassSurface;

/// Paints the startup surface before opening storage and hands off one library.
class NoteStartup extends StatelessWidget {
  const NoteStartup({
    super.key,
    required this.openRepository,
    required this.builder,
    this.onReady,
  });

  final Future<LibraryRepository> Function() openRepository;
  final Widget Function(LibraryRepository repository) builder;
  final void Function(LibraryRepository repository)? onReady;

  @override
  Widget build(BuildContext context) => MediaQuery.fromView(
    view: View.of(context),
    child: _StartupContent(startup: this),
  );
}

enum _StartupPhase { loading, error, ready }

class _StartupContent extends StatefulWidget {
  const _StartupContent({required this.startup});
  final NoteStartup startup;

  @override
  State<_StartupContent> createState() => _StartupContentState();
}

class _StartupContentState extends State<_StartupContent>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    animationBehavior: AnimationBehavior.preserve,
    vsync: this,
    value: 1,
  );
  late final _opacity = CurvedAnimation(
    parent: _motion,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  _StartupPhase _phase = _StartupPhase.loading;
  Object? _error;
  LibraryRepository? _repository;
  bool _opening = true;
  final _transitioning = ValueNotifier(false);
  bool _handedOff = false;

  @override
  void initState() {
    super.initState();
    unawaited(_openAfterPaint());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final style = noteMenuAnimationStyle(context);
    _motion.duration = style.duration ?? Duration.zero;
    _motion.reverseDuration = style.reverseDuration ?? Duration.zero;
  }

  Future<void> _openAfterPaint() async {
    // The first frame mounts the shared busy surface; the next paints its
    // entrance before even synchronous/microtask-heavy repository work starts.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    LibraryRepository? opened;
    try {
      opened = await widget.startup.openRepository();
      if (!mounted) {
        await opened.close();
        return;
      }
      _repository = opened;
      await _replace(_StartupPhase.ready);
    } catch (error) {
      if (!mounted) return;
      if (opened != null && !_handedOff) {
        _repository = null;
        await opened.close();
        if (!mounted) return;
      }
      _error = error;
      await _replace(_StartupPhase.error);
    } finally {
      _opening = false;
    }
  }

  Future<void> _animate(double target) async {
    try {
      await (target == 0 ? _motion.reverse() : _motion.forward()).orCancel;
    } on TickerCanceled {
      if (mounted) rethrow;
    }
  }

  Future<void> _replace(_StartupPhase phase) async {
    if (!mounted) return;
    _transitioning.value = true;
    await _animate(0);
    if (!mounted) return;
    if (phase == _StartupPhase.ready) {
      widget.startup.onReady?.call(_repository!);
    }
    setState(() => _phase = phase);
    // Commit the replacement at zero opacity. Only one full-screen subtree
    // exists, and neither outgoing nor incoming commands activate mid-motion.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    if (phase == _StartupPhase.ready) {
      markLibraryPhase('startup.library_first_layout');
    }
    await _animate(1);
    if (mounted) _transitioning.value = false;
  }

  Future<void> _retry() async {
    if (_opening || _transitioning.value) return;
    _opening = true;
    await _replace(_StartupPhase.loading);
    if (mounted) await _openAfterPaint();
  }

  Widget _content() {
    if (_phase == _StartupPhase.ready) {
      final content = widget.startup.builder(_repository!);
      _handedOff = true;
      return content;
    }
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildNoteTheme(Brightness.light),
      darkTheme: buildNoteTheme(Brightness.dark),
      home: Scaffold(
        body: _phase == _StartupPhase.loading
            ? const Stack(
                children: [
                  Positioned.fill(
                    child: NoteBusyOverlay(visible: true, label: '正在打开笔记库'),
                  ),
                ],
              )
            : SafeArea(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: NoteGlassSurface(
                      radius: noteCornerRadius,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 440),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Icon(LucideIcons.circleAlert),
                              const SizedBox(height: 16),
                              const Text('本地笔记库无法打开'),
                              const SizedBox(height: 12),
                              SelectableText('$_error'),
                              const SizedBox(height: 20),
                              FilledButton.icon(
                                onPressed: _retry,
                                icon: const Icon(LucideIcons.rotateCw),
                                label: const Text('重试'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: noteSurfaceColor(MediaQuery.platformBrightnessOf(context)),
    // Releasing input after the fade must not build the library a second time.
    child: ValueListenableBuilder<bool>(
      valueListenable: _transitioning,
      child: FadeTransition(opacity: _opacity, child: _content()),
      builder: (_, locked, child) => IgnorePointer(
        ignoring: locked,
        child: ExcludeFocus(
          excluding: locked,
          child: ExcludeSemantics(excluding: locked, child: child),
        ),
      ),
    ),
  );

  @override
  void dispose() {
    if (!_handedOff && _repository != null) {
      unawaited(_repository!.close());
    }
    _transitioning.dispose();
    _opacity.dispose();
    _motion.dispose();
    super.dispose();
  }
}
