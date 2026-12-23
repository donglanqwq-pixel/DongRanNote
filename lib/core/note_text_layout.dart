import 'package:flutter/painting.dart';

import 'models.dart';
import 'text_fonts.dart';

/// Canvas text layout and searchable selection boxes use identical parameters.
/// Interface font scaling does not change the stored paper text geometry.
TextPainter layoutNoteText(NoteObject object, {Color? color}) => TextPainter(
  text: TextSpan(
    text: object.text,
    style: noteTextStyle(
      storedFamily: object.fontFamily,
      fontSize: object.fontSize,
      height: 1.4,
      fontWeight: object.bold ? FontWeight.bold : FontWeight.normal,
      color: color,
    ),
  ),
  textAlign: switch (object.textAlign) {
    'center' => TextAlign.center,
    'right' => TextAlign.right,
    _ => TextAlign.left,
  },
  textDirection: TextDirection.ltr,
)..layout(maxWidth: object.width);
