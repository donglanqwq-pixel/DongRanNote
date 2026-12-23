import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';

/// Application transitions retain their specified durations across platforms.
mixin NoteMotionPolicy on SemanticsBinding {
  @override
  bool get disableAnimations => false;
}

class NoteWidgetsBinding extends WidgetsFlutterBinding with NoteMotionPolicy {}
