import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/ui/note_file_share.dart';
import 'package:share_plus/share_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

class _SharePlatform extends SharePlatform {
  ShareParams? params;
  Object? error;
  ShareResult result = const ShareResult('', ShareResultStatus.success);

  @override
  Future<ShareResult> share(ShareParams params) async {
    this.params = params;
    if (error != null) throw error!;
    return result;
  }
}

void main() {
  for (final extension in ['md', 'markdown']) {
    testWidgets('shares $extension as a Markdown file with original bytes', (
      tester,
    ) async {
      final platform = _SharePlatform();
      late BuildContext context;
      await tester.pumpWidget(
        Builder(
          builder: (value) {
            context = value;
            return const SizedBox.expand();
          },
        ),
      );
      final bytes = Uint8List.fromList([35, 32, 77, 68, 10]);
      final name = '课程.$extension';
      await shareNoteFile(
        context,
        bytes: bytes,
        filename: name,
        mimeType: 'text/markdown',
        shareClient: SharePlus.custom(platform),
      );
      expect(platform.params!.fileNameOverrides, [name]);
      expect(platform.params!.files!.single.mimeType, 'text/markdown');
      expect(await platform.params!.files!.single.readAsBytes(), bytes);
    });
  }

  testWidgets('share origin follows the painted bounds during a transform', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final platform = _SharePlatform();
    late BuildContext context;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: [
            Positioned(
              left: 100,
              top: 160,
              width: 120,
              height: 40,
              child: Transform.rotate(
                angle: math.pi / 2,
                child: Transform.scale(
                  scale: .5,
                  child: Builder(
                    builder: (value) {
                      context = value;
                      return const SizedBox.expand();
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    await shareNoteFile(
      context,
      bytes: Uint8List(1),
      filename: 'note.pdf',
      mimeType: 'application/pdf',
      shareClient: SharePlus.custom(platform),
    );
    final source = platform.params!.sharePositionOrigin!;
    expect(source.left, closeTo(150, 1e-6));
    expect(source.top, closeTo(150, 1e-6));
    expect(source.width, closeTo(20, 1e-6));
    expect(source.height, closeTo(60, 1e-6));
  });

  for (final source in const [
    Rect.fromLTWH(-20, 40, 100, 60),
    Rect.fromLTWH(350, 760, 100, 60),
    Rect.fromLTWH(-150, 40, 100, 60),
    Rect.fromLTWH(410, 40, 100, 60),
  ]) {
    testWidgets('clips the live button to the logical viewport: $source', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final platform = _SharePlatform();
      late BuildContext context;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fromRect(
                rect: source,
                child: Builder(
                  builder: (value) {
                    context = value;
                    return const SizedBox.expand();
                  },
                ),
              ),
            ],
          ),
        ),
      );
      final expected = source.intersect(const Rect.fromLTWH(0, 0, 400, 800));
      final sharing = shareNoteFile(
        context,
        bytes: Uint8List(1),
        filename: 'note.dlnote',
        mimeType: 'application/octet-stream',
        shareClient: SharePlus.custom(platform),
      );
      if (expected.isEmpty) {
        await expectLater(sharing, throwsStateError);
        expect(platform.params, isNull);
      } else {
        await sharing;
        expect(platform.params!.sharePositionOrigin, expected);
      }
    });
  }

  for (final status in ShareResultStatus.values) {
    testWidgets('shares in-memory bytes and preserves ${status.name}', (
      tester,
    ) async {
      final platform = _SharePlatform()..result = ShareResult('', status);
      late BuildContext context;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 120,
              height: 80,
              child: Builder(
                builder: (value) {
                  context = value;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      final bytes = Uint8List.fromList([1, 2, 3]);
      final result = await shareNoteFile(
        context,
        bytes: bytes,
        filename: '当前笔记.dlnote',
        mimeType: 'application/octet-stream',
        shareClient: SharePlus.custom(platform),
      );
      expect(result!.status, status);
      final params = platform.params!;
      expect(params.title, '当前笔记.dlnote');
      expect(params.fileNameOverrides, ['当前笔记.dlnote']);
      expect(params.files!.single.mimeType, 'application/octet-stream');
      expect(await params.files!.single.readAsBytes(), bytes);
      expect(
        params.sharePositionOrigin,
        const Rect.fromLTWH(340, 260, 120, 80),
      );
      expect(params.downloadFallbackEnabled, isTrue);
    });
  }

  testWidgets('disposed contexts never invoke the platform', (tester) async {
    final platform = _SharePlatform();
    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (value) {
          context = value;
          return const SizedBox();
        },
      ),
    );
    await tester.pumpWidget(const SizedBox());
    expect(
      await shareNoteFile(
        context,
        bytes: Uint8List(1),
        filename: 'note.dlnote',
        mimeType: 'application/octet-stream',
        shareClient: SharePlus.custom(platform),
      ),
      isNull,
    );
    expect(platform.params, isNull);
  });

  testWidgets('invalid anchor and platform errors propagate', (tester) async {
    final platform = _SharePlatform();
    late BuildContext context;
    Future<ShareResult?> share() => shareNoteFile(
      context,
      bytes: Uint8List(1),
      filename: 'note.dlnote',
      mimeType: 'application/octet-stream',
      shareClient: SharePlus.custom(platform),
    );
    await tester.pumpWidget(
      Center(
        child: SizedBox.shrink(
          child: Builder(
            builder: (value) {
              context = value;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    await expectLater(share(), throwsStateError);
    expect(platform.params, isNull);
    await tester.pumpWidget(
      Builder(
        builder: (value) {
          context = value;
          return const SizedBox.expand();
        },
      ),
    );
    platform.error = StateError('share failed');
    await expectLater(share(), throwsStateError);
    expect(platform.params, isNotNull);
  });
}
