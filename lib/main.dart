import 'package:flutter/foundation.dart';

import 'core/text_fonts.dart';

import 'package:material_ui/material_ui.dart';

import 'data/library_repository.dart';
import 'data/library_timeline.dart';
import 'platform/idle_library_maintenance.dart';
import 'platform/note_sync_host.dart';
import 'platform/window_lifecycle.dart';
import 'platform/third_party_licenses.dart';
import 'ui/app_theme.dart';
import 'ui/library_screen.dart';
import 'ui/note_image_relay.dart';
import 'ui/note_startup.dart';
import 'ui/note_binding.dart';
import 'ui/note_windows.dart';
import 'ui/note_screenshot.dart';

Future<void> main() async {
  markLibraryPhase('startup.enter');
  final binding = NoteWidgetsBinding();
  registerThirdPartyLicenses();
  if (kIsWeb) {
    try {
      await loadWebNoteFonts();
    } catch (error) {
      debugPrint('Web interface font loading failed: $error');
      // The HTML startup screen has system fonts and remains usable here.
      showStartupLoadingFailure('界面字体加载失败。本地笔记仍然保留。');
      return;
    }
  }
  runApp(
    NoteStartup(
      openRepository: () => LibraryRepository.openCatalog(),
      onReady: (repository) {
        markLibraryPhase('startup.library_handoff');
      },
      builder: (repository) => NoteSyncHost(
        repository: repository,
        child: IdleLibraryMaintenance(
          repository: repository,
          child: NoteWindows.supported
              ? NoteWindows(
                  editorApp: (editor) =>
                      NotesApp(repository: repository, home: editor),
                  child: NotesApp(repository: repository),
                )
              : NotesApp(repository: repository),
        ),
      ),
    ),
  );
  // appRunner.runApp resolves before an asynchronous Dart main has painted.
  // Keep the HTML surface until Flutter has actually rasterized its first frame.
  await binding.waitUntilFirstFrameRasterized;
  markLibraryPhase('startup.first_flutter_frame');
  removeStartupLoading();
}

class NotesApp extends StatelessWidget {
  const NotesApp({super.key, required this.repository, this.home});
  final Widget? home;
  final LibraryRepository repository;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: repository.preferences,
    builder: (context, _) => MaterialApp(
      debugShowCheckedModeBanner: false,
      title: '冬冉Note · 手写笔记',
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      themeMode: switch (repository.settings['theme']) {
        'dark' => ThemeMode.dark,
        'light' => ThemeMode.light,
        _ => ThemeMode.system,
      },
      theme: buildNoteTheme(
        Brightness.light,
        seed: repository.settings['themeColor'],
      ),
      darkTheme: buildNoteTheme(
        Brightness.dark,
        seed: repository.settings['themeColor'],
      ),
      themeAnimationDuration: const Duration(milliseconds: 220),
      themeAnimationCurve: Curves.easeOutCubic,
      builder: (context, child) {
        final brightness = Theme.of(context).brightness;
        synchronizeWindowTheme(brightness == Brightness.dark);
        return noteStatusBar(brightness, NoteScreenshotHost(child: child!));
      },
      home:
          home ??
          NoteImageRelayInbox(
            repository: repository,
            child: LibraryScreen(repository: repository),
          ),
    ),
  );
}
