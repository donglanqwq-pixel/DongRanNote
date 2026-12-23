import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class DropTestChannel {
  DropTestChannel(this.binding) {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      if (call.method == 'enable') {
        receiver = (call.arguments as Map)['receiver'] as int;
        documents = (call.arguments as Map)['documents'] == true;
        pdf = (call.arguments as Map)['pdf'] == true;
      }
      return null;
    });
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _channel,
        null,
      ),
    );
  }

  final TestWidgetsFlutterBinding binding;
  static const _channel = MethodChannel('lightweight_notes/drop');
  int? receiver;
  bool documents = false;
  bool pdf = false;

  Future<Object?> call(String method, Object? args, {int? from}) async {
    Object? result;
    const codec = StandardMethodCodec();
    final arguments = <String, Object?>{
      'receiver': from ?? receiver,
      if (args is Map) ...Map<String, Object?>.from(args),
      if (args is List) 'items': args,
      if (args is String) 'message': args,
    };
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      _channel.name,
      codec.encodeMethodCall(MethodCall(method, arguments)),
      (data) => result = codec.decodeEnvelope(data!),
    );
    return result;
  }
}
