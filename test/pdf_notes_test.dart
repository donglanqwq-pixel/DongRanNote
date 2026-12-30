import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfcore/pdfcore.dart';
import 'package:lightweight_notes/core/editor_controller.dart';
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/pdf_notes.dart';

const codec = PdfCodec();

PdfArray _numbers(List<int> values) =>
    PdfArray(values: values.map((v) => PdfNumber(value: v)));

Uint8List _fixture({bool highlight = false}) {
  final layer = PdfDictionary(
    values: {
      'Type': PdfName(value: 'OCG'),
      'Name': PdfString.text(text: '笔记'),
    },
  );
  const base = '0 g 10 10 20 10 re f';
  final document = PdfDocument.fromPages(
    pages: [
      PdfPageSource(width: 100, height: 200, content: base.codeUnits),
      PdfPageSource(
        width: 100,
        height: 200,
        content:
            '$base /OC /P BDC q /Span BMC 1 0 0 rg 20 80 60 50 re f EMC Q EMC'
                .codeUnits,
        resources: PdfDictionary(
          values: {
            'Properties': PdfDictionary(values: {'P': layer}),
          },
        ),
      ),
      PdfPageSource(
        width: 100,
        height: 200,
        content: '$base 1 0 0 rg 35 55 20 10 re f'.codeUnits,
      ),
    ],
  );
  return codec.encode(
    document.edited((edit) {
      edit.setPageAnnotations(
        pageIndex: 0,
        annotations: [
          PdfDictionary(
            values: {
              'Subtype': PdfName(value: 'Ink'),
              'C': _numbers([1, 0, 0]),
              'Rect': _numbers([9, 19, 61, 131]),
              'InkList': PdfArray(
                values: [
                  _numbers([10, 20, 60, 130]),
                ],
              ),
            },
          ),
          if (highlight)
            PdfDictionary(values: {'Subtype': PdfName(value: 'Highlight')}),
          for (final type in ['Link', 'Widget', 'Stamp'])
            PdfDictionary(values: {'Subtype': PdfName(value: type)}),
        ],
      );
    }),
  );
}

NotePage _page(int index, {String asset = 'exam'}) => NotePage(
  id: '$asset-$index',
  width: 100,
  height: 200,
  background: PageBackground(
    kind: BackgroundKind.pdf,
    assetId: asset,
    sourcePage: index,
  ),
);

void main() {
  test(
    'a separate Notes form is optional, not an empty layer or the sole drawing',
    () {
      const layered = 'q /Base Do Q q /Notes Do Q';
      final source =
          PdfDocument.fromPages(
            pages: [
              for (final program in [layered, layered, '/Notes Do'])
                PdfPageSource(
                  width: 100,
                  height: 200,
                  content: program.codeUnits,
                ),
            ],
          ).edited((edit) {
            for (var i = 0; i < 3; i++) {
              for (final name in ['Base', 'Notes']) {
                final empty = i == 1 && name == 'Notes';
                edit.setPageResource(
                  pageIndex: i,
                  category: 'XObject',
                  name: name,
                  value: PdfStream(
                    dictionary: PdfDictionary(
                      values: {
                        'Subtype': PdfName(value: 'Form'),
                        'BBox': _numbers([0, 0, 100, 200]),
                      },
                    ),
                    data: (empty ? 'q Q' : '2 3 4 5 re f').codeUnits,
                  ),
                );
              }
            }
          });
      final result = separatePdfNotes(codec.encode(source));
      expect(result.pages, {0});
      final doc = codec.decode(result.clean!);
      final draws = PdfContent.decode(doc.pageContent(doc.pages.first))
          .where((op) => op.operator == 'Do');
      expect((draws.single.operands.single as PdfName).value, 'Base');
    },
  );

  test('removes only named overlays and markups; a red shape is not ink', () {
    final source = _fixture(highlight: true);
    final result = separatePdfNotes(source);
    expect(result.pages, {0, 1});
    final doc = codec.decode(result.clean!);
    final kept = PdfEditor(document: doc).pageAnnotations(pageIndex: 0);
    expect(kept.map((v) => doc.dictionary(v).name('Subtype')), [
      'Link',
      'Widget',
      'Stamp',
    ]);
    expect(
      PdfContent.decode(doc.pageContent(doc.pages[1])).map((op) => op.operator),
      ['g', 're', 'f'],
    );
    expect(
      PdfContent.decode(doc.pageContent(doc.pages[2]))
          .where((op) => op.operator == 'f'),
      hasLength(2),
    );
    expect(separatePdfNotes(result.clean!).clean, isNull);
    expect(extractPdfInk((source, _page(0))), isEmpty);
  });

  test(
    'editable Ink polylines use paper coordinates and the source colour',
    () {
      final ink = extractPdfInk((_fixture(), _page(0))).single;
      expect(ink.type, ObjectType.ink);
      expect(ink.color, 0xffff0000);
      expect(ink.position + ink.points.first.offset, const Offset(10, 180));
      expect(ink.position + ink.points.last.offset, const Offset(60, 70));
    },
  );

  test(
    'only affected pages of one PDF change, with independent ink and undo',
    () {
      final editor = EditorController(
        Notebook(
          id: 'book',
          title: 'study',
          pages: [
            _page(0),
            _page(1),
            _page(2),
            _page(0, asset: 'other'),
          ],
        ),
      );
      addTearDown(editor.dispose);
      final ink = createInkStroke([const InkPoint(12, 8)], const BrushPreset());
      editor.addObject(ink);
      final before = editor.notebook.toJson();
      editor.setPdfNotesHidden(true, wholePdf: true, pages: {0, 1});
      final pages = editor.notebook.pages;
      expect(pages.take(4).map((p) => p.background.pdfNotesHidden), [
        true,
        true,
        false,
        false,
      ]);
      expect(
        NotePage.fromJson(pages.first.toJson()).background.pdfNotesHidden,
        isTrue,
      );
      expect(
        const ExportOptions(includeInk: false).objectsOn(pages.first),
        isEmpty,
      );
      expect(pages.first.objects.single, same(ink));
      editor.undo();
      expect(editor.notebook.pages.map((p) => p.toJson()), before['pages']);
    },
  );

  test(
    'appending handwriting reuses media; editing an image invalidates it',
    () {
      final photo = NoteObject(
        id: 'pic',
        type: ObjectType.image,
        assetId: 'photo',
      );
      final page = _page(0).copyWith(objects: [photo]);
      final visible = page.images;
      final written = page.appendObjects([
        createInkStroke([const InkPoint(1, 2)], const BrushPreset()),
      ]);
      expect(written.images, same(visible));
      expect(written.assetIds, same(page.assetIds));
      final changed = written.copyWith(
        objects: [photo.copyWith(assetId: 'new')],
      );
      expect(changed.images.single.assetId, 'new');
      expect(changed.assetIds, {'exam', 'new'});
    },
  );
}
