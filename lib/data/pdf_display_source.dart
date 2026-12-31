import 'dart:typed_data';

import 'package:pdfcore/pdfcore.dart';

/// Builds an optional reading-only copy with interpolated bitmap XObjects.
/// Keep the original bytes for attachments, export and annotation editing.
Uint8List? smoothPdfImages(Uint8List bytes) {
  const codec = PdfCodec(limits: PdfLimits(maxPages: 2000));
  try {
    final document = codec.decode(bytes);
    if (document.security != null || document.trailer['Encrypt'] != null) {
      return null;
    }

    final images = <PdfReference, PdfStream>{};
    final masks = <PdfStream>{};
    final visited = <PdfStream>{};

    PdfValue? resolve(PdfValue? value) =>
        value == null ? null : document.resolve(value);

    void resources(PdfValue? value, int depth) {
      if (depth > document.limits.maxDepth) {
        throw const FormatException('Excessive PDF Form nesting.');
      }
      final dictionary = resolve(value);
      if (dictionary == null || dictionary is PdfNull) return;
      if (dictionary is! PdfDictionary) {
        throw const FormatException('Invalid PDF resources.');
      }
      final objects = resolve(dictionary['XObject']);
      if (objects == null || objects is PdfNull) return;
      if (objects is! PdfDictionary) {
        throw const FormatException('Invalid PDF XObjects.');
      }
      for (final entry in objects.values.values) {
        final stream = resolve(entry);
        if (stream is! PdfStream || !visited.add(stream)) continue;
        final attributes = stream.dictionary;
        if (attributes.name('Subtype') == 'Form') {
          resources(attributes['Resources'], depth + 1);
        } else if (attributes.name('Subtype') == 'Image') {
          // Streams must be indirect. Retain the actual stream reference even
          // when a resource uses an extra level of reference indirection.
          var reference = entry;
          while (reference is PdfReference) {
            final target = document.objects[reference];
            if (identical(target, stream)) {
              images[reference] = stream;
              break;
            }
            if (target == null) break;
            reference = target;
          }
          for (final key in const ['Mask', 'SMask']) {
            final mask = resolve(attributes[key]);
            if (mask is PdfStream) masks.add(mask);
          }
        }
      }
    }

    for (final page in document.pages) {
      resources(page.inherited['Resources'], 0);
    }

    Map<PdfReference, PdfValue>? changed;
    for (final entry in images.entries) {
      final image = entry.value;
      final dictionary = image.dictionary;
      if (masks.contains(image)) continue;
      final mask = resolve(dictionary['ImageMask']);
      if (mask is PdfBoolean && mask.value) continue;
      if (mask != null && mask is! PdfNull && mask is! PdfBoolean) {
        throw const FormatException('Invalid PDF image mask flag.');
      }
      final colorSpace = resolve(dictionary['ColorSpace']);
      if (colorSpace is! PdfName && colorSpace is! PdfArray) continue;
      final interpolate = resolve(dictionary['Interpolate']);
      if (interpolate is PdfBoolean && interpolate.value) continue;
      if (interpolate != null &&
          interpolate is! PdfNull &&
          interpolate is! PdfBoolean) {
        throw const FormatException('Invalid PDF interpolation flag.');
      }
      changed ??= Map.of(document.objects);
      changed[entry.key] = PdfStream(
        dictionary: dictionary.copyWith(
          values: {'Interpolate': const PdfBoolean(value: true)},
        ),
        // Preserve filters and their encoded payload; never decode an image.
        data: image.data,
      );
    }
    return changed == null
        ? null
        : codec.encode(document.copyWith(objects: changed));
  } on FormatException {
    return null;
  }
}
