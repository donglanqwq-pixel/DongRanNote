import 'package:flutter/services.dart';

Future<ByteData> loadFontFixture(String path) => rootBundle.load(path);
