import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdfrx/pdfrx.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:lightweight_notes/data/pdf_import.dart';

Future<Uint8List> fixture({bool outline = true}) async {
  final doc = pdf.PdfDocument();
  final a = pdf.PdfPage(doc);
  final b = pdf.PdfPage(doc);
  if (outline) {
    final parent = pdf.PdfOutline(doc, title: 'Chapter one', dest: a);
    parent.add(pdf.PdfOutline(doc, title: 'Nested section', dest: b));
    doc.outline.add(parent);
  }
  return doc.save();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Directory('build/test_pdf_cache').create(recursive: true);
    Pdfrx.cacheDirectoryPath = Directory('build/test_pdf_cache').absolute.path;
    for (final path in [
      'build/native_assets/linux/libpdfium.so',
      'build/native_assets/macos/libpdfium.dylib',
      'build/native_assets/windows/pdfium.dll',
    ]) {
      if (File(path).existsSync()) {
        Pdfrx.pdfiumModulePath = File(path).absolute.path;
        break;
      }
    }
  });
  test(
    'real nested PDF outline maps one-based pages; legacy no-outline import',
    () async {
      final repo = await LibraryRepository.open(store: MemoryKeyValueStore());
      final media = MediaService(repo);
      addTearDown(media.dispose);
      addTearDown(repo.close);
      final bytes = await fixture();
      final file = File(
        'artifacts/reports/verification/search-chapters/outline-fixture.pdf',
      );
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes);
      final imported = await media.importPdfDocument(bytes, 'outline.pdf');
      expect(imported.pages, hasLength(2));
      expect(imported.outlineWarning, isNull);
      expect(imported.chapters.single.title, 'Chapter one');
      expect(imported.chapters.single.pageId, imported.pages[0].id);
      expect(imported.chapters.single.children.single.title, 'Nested section');
      expect(
        imported.chapters.single.children.single.pageId,
        imported.pages[1].id,
      );
      final plain = await fixture(outline: false);
      expect(await media.importPdf(plain, 'plain.pdf'), hasLength(2));
      expect(
        (await media.importPdfDocument(plain, 'plain.pdf')).chapters,
        isEmpty,
      );
    },
  );
  test('existing PDF recovers in place after reorder; manual clearing survives reopen', () async {
    final store = MemoryKeyValueStore();
    final repo = await LibraryRepository.open(store: store);
    final media = MediaService(repo);
    addTearDown(media.dispose);
    final pages = await media.importPdf(await fixture(), 'earlier.pdf');
    final original = Notebook(
      id: 'legacy',
      title: '解析',
      pages: pages.reversed.toList(),
    );
    await repo.saveNotebook(original);
    final editor = EditorController(original);
    final chapters = await media.recoverPdfChapters(editor.notebook);
    expect(editor.recoverPdfChapters(original, chapters), isTrue);
    expect(editor.notebook.chapters.first.pageId, pages.first.id);
    expect(
      editor.notebook.chapters.first.children.single.pageId,
      pages.last.id,
    );
    expect(editor.notebook.pages, orderedEquals(original.pages));
    await repo.saveNotebook(editor.notebook);
    editor.deleteChapter(chapters.single.id);
    editor.deleteChapter(chapters.single.children.single.id);
    await repo.saveNotebook(editor.notebook);
    final reopened = await LibraryRepository.open(store: store);
    final cleared = await reopened.loadNotebook(original.id);
    expect(cleared.chaptersCleared, isTrue);
    expect(await media.recoverPdfChapters(cleared), isEmpty);
    await reopened.close();
    await repo.close();
  });
  test('invalid nodes promote children and oversized depth keeps pages', () {
    final pages = [NotePage(id: 'p')];
    const good = PdfOutlineNode(
      title: 'Good',
      dest: PdfDest(1, PdfDestCommand.fit, null),
      children: [],
    );
    PdfOutlineNode node(String title, PdfDest? dest) =>
        PdfOutlineNode(title: title, dest: dest, children: [good]);
    final mapped = mapPdfOutline(pages, [
      node('Group', null),
      node(' ', const PdfDest(1, PdfDestCommand.fit, null)),
      node('Bad', const PdfDest(9, PdfDestCommand.fit, null)),
    ]);
    expect(mapped.chapters.map((c) => c.title), ['Good', 'Good', 'Good']);
    expect(mapped.outlineWarning, isNotNull);
    var deep = good;
    for (var i = 0; i < 70; i++) {
      deep = PdfOutlineNode(
        title: 'Level',
        dest: const PdfDest(1, PdfDestCommand.fit, null),
        children: [deep],
      );
    }
    final bounded = mapPdfOutline(pages, [deep]);
    expect(bounded.pages.single.id, 'p');
    expect(bounded.outlineWarning, isNotNull);
  });
  test('page import and mixed drop append chapters in single undo', () {
    for (final drop in [false, true]) {
      final editor = EditorController(
        Notebook(
          id: 'n',
          title: 'N',
          pages: [NotePage(id: 'old')],
        ),
      );
      final pages = [NotePage(id: 'new')];
      final chapters = [NoteChapter(id: 'c', title: 'Imported', pageId: 'new')];
      if (drop) {
        editor.insertDroppedContent(
          [NoteObject(id: 'text', type: ObjectType.text)],
          pages,
          chapters: chapters,
        );
      } else {
        editor.insertPages(pages, chapters: chapters);
      }
      expect(editor.notebook.chapters.single.id, 'c');
      expect(editor.undoCount, 1);
      editor.undo();
      expect(editor.notebook.pages.single.id, 'old');
      expect(editor.notebook.chapters, isEmpty);
      expect(editor.page.objects, isEmpty);
      editor.redo();
      expect(editor.notebook.chapters.single.pageId, 'new');
      editor.dispose();
    }
  });
}
