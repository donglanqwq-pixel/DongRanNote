/// Optional async adapters over the original native store. No Flutter dependency.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show max, Random;
import 'dart:typed_data';

import 'globalsend_native.dart';

part 'runtime_files.dart';
part 'runtime_file_sender.dart';
part 'runtime_applications.dart';
part 'runtime_dispatch.dart';
part 'runtime_sync.dart';
part 'runtime_changes.dart';
part 'runtime_reachability.dart';
part 'runtime_external.dart';
part 'runtime_directory.dart';
part 'runtime_work.dart';
part 'runtime_folders.dart';
part 'runtime_permissions.dart';
part 'runtime_windows_folders.dart';
