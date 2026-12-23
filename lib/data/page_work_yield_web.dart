import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'idle_page_scope.dart';

final _background = web.SchedulerPostTaskOptions(priority: 'background');
final _resume = (() {}).toJS;

/// Post a new browser task without chaining zero-delay timers, whose minimum
/// delay accumulates across slices. Each caller owns and closes its ports.
Future<void> yieldPageWork() {
  if (inIdlePageWork) {
    final scheduler = web.window.getProperty<web.Scheduler?>('scheduler'.toJS);
    if (scheduler != null) {
      return scheduler.postTask(_resume, _background).toDart.then<void>((_) {});
    }
  }
  final done = Completer<void>();
  final channel = web.MessageChannel();
  channel.port1.onmessage = ((web.MessageEvent _) {
    channel.port1.close();
    channel.port2.close();
    done.complete();
  }).toJS;
  channel.port2.postMessage(null);
  return done.future;
}
