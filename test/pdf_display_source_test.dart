import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lightweight_notes/data/pdf_display_source.dart';
import 'package:pdfcore/pdfcore.dart';

const _codec = PdfCodec();
const _image = PdfReference(objectNumber: 20);
const _nestedImage = PdfReference(objectNumber: 22);
const _form = PdfReference(objectNumber: 21);
const _mask = PdfReference(objectNumber: 23);
const _stencil = PdfReference(objectNumber: 24);
const _annotation = PdfReference(objectNumber: 25);

PdfDictionary _resources(Map<String, PdfValue> objects) =>
    PdfDictionary(values: {'XObject': PdfDictionary(values: objects)});

PdfStream _bitmap({Map<String, PdfValue> values = const {}}) => PdfStream(
  dictionary: PdfDictionary(
    values: {
      'Type': PdfName(value: 'XObject'),
      'Subtype': PdfName(value: 'Image'),
      'Width': PdfNumber(value: 2),
      'Height': PdfNumber(value: 2),
      'BitsPerComponent': PdfNumber(value: 8),
      'ColorSpace': PdfName(value: 'DeviceGray'),
      ...values,
    },
  ),
  data: [0, 255, 255, 0],
);

PdfDocument _document({bool interpolate = false}) {
  final base = PdfDocument.fromPages(
    pages: [
      PdfPageSource(
        width: 100,
        height: 100,
        content: '/I Do /F Do BT (kept) Tj ET'.codeUnits,
        resources: _resources({
          'I': _image,
          'F': _form,
          // A mask remains a mask even if separately listed as an XObject.
          'M': _mask,
          'S': _stencil,
        }),
      ),
    ],
  );
  return base.copyWith(
    objects: {
      ...base.objects,
      base.pages.single.reference!: base.pages.single.dictionary.copyWith(
        values: {
          'Annots': PdfArray(values: [_annotation]),
        },
      ),
      _image: _bitmap(
        values: {
          'SMask': _mask,
          'Interpolate': PdfBoolean(value: interpolate),
        },
      ),
      _nestedImage: PdfStream(
        dictionary: _bitmap().dictionary.copyWith(
          values: {
            'ColorSpace': PdfName(value: 'DeviceRGB'),
            'Interpolate': PdfBoolean(value: interpolate),
          },
        ),
        data: List.generate(12, (index) => index * 20),
      ),
      _form: PdfStream(
        dictionary: PdfDictionary(
          values: {
            'Subtype': PdfName(value: 'Form'),
            'Resources': _resources({'Nested': _nestedImage, 'Cycle': _form}),
          },
        ),
        data: '/Nested Do'.codeUnits,
      ),
      _mask: _bitmap(),
      _stencil: PdfStream(
        dictionary: PdfDictionary(
          values: {
            'Subtype': PdfName(value: 'Image'),
            'ImageMask': const PdfBoolean(value: true),
            'Width': PdfNumber(value: 2),
            'Height': PdfNumber(value: 2),
            'BitsPerComponent': PdfNumber(value: 1),
          },
        ),
        data: [0, 255],
      ),
      _annotation: PdfDictionary(
        values: {
          'Subtype': PdfName(value: 'Text'),
          'Contents': PdfString.text(text: 'kept annotation'),
        },
      ),
    },
  );
}

PdfStream _stream(PdfDocument document, PdfReference reference) =>
    document.resolve(reference) as PdfStream;

void main() {
  test(
    'smooths page and nested Form images without changing source or masks',
    () {
      final bytes = _codec.encode(_document());
      final original = Uint8List.fromList(bytes);
      final output = smoothPdfImages(bytes);
      expect(output, isNotNull);
      expect(bytes, orderedEquals(original));
      final before = _codec.decode(bytes);
      final after = _codec.decode(output!);
      for (final reference in [_image, _nestedImage]) {
        final image = _stream(after, reference);
        expect((image.dictionary['Interpolate'] as PdfBoolean).value, isTrue);
        expect(image.data, orderedEquals(_stream(before, reference).data));
      }
      for (final reference in [_mask, _stencil]) {
        expect(_stream(after, reference).dictionary['Interpolate'], isNull);
      }
      expect(
        after.pageContent(after.pages.single),
        orderedEquals(before.pageContent(before.pages.single)),
      );
      expect(
        _stream(after, _form).data,
        orderedEquals(_stream(before, _form).data),
      );
      final annotation = after.dictionary(_annotation);
      expect(annotation.name('Subtype'), 'Text');
      expect((annotation['Contents'] as PdfString).text, 'kept annotation');
      expect(smoothPdfImages(output), isNull);
    },
  );

  test('finds images in inherited page resources', () {
    final source = _document();
    final page = source.pages.single;
    final tree = page.dictionary['Parent'] as PdfReference;
    final inherited = source.copyWith(
      objects: {
        ...source.objects,
        page.reference!: page.dictionary.copyWith(remove: {'Resources'}),
        tree: source
            .dictionary(tree)
            .copyWith(values: {'Resources': page.dictionary['Resources']!}),
      },
    );
    final output = smoothPdfImages(_codec.encode(inherited));
    expect(output, isNotNull);
    expect(
      (_stream(_codec.decode(output!), _nestedImage).dictionary['Interpolate']
              as PdfBoolean)
          .value,
      isTrue,
    );
  });

  test('leaves opaque image filters and compressed bytes untouched', () {
    final source = _document();
    final opaque = _bitmap(values: {'Filter': PdfName(value: 'DCTDecode')});
    final bytes = _codec.encode(
      source.copyWith(objects: {...source.objects, _image: opaque}),
    );
    final output = smoothPdfImages(bytes);
    final image = _stream(_codec.decode(output!), _image);
    expect(image.dictionary.name('Filter'), 'DCTDecode');
    expect(image.data, orderedEquals(opaque.data));
  });

  test('returns null for text-only, unchanged, damaged and encrypted PDFs', () {
    final textOnly = PdfDocument.fromPages(
      pages: [
        PdfPageSource(
          width: 100,
          height: 100,
          content: 'BT (text) Tj ET'.codeUnits,
        ),
      ],
    );
    expect(smoothPdfImages(_codec.encode(textOnly)), isNull);
    expect(
      smoothPdfImages(_codec.encode(_document(interpolate: true))),
      isNull,
    );
    expect(
      smoothPdfImages(Uint8List.fromList('%PDF-1.7 damaged'.codeUnits)),
      isNull,
    );
    final encrypted = PdfCodec(
      encryption: const PdfEncryption.aes256(
        userPassword: '',
        ownerPassword: 'test',
      ),
    ).encode(_document());
    expect(smoothPdfImages(encrypted), isNull);
  });
}
