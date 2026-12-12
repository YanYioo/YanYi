import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/assist/host.dart';

void main() {
  final helper = Platform.environment['YANYI_TEST_AVC_HOST'];
  test('hardware stream starts with parameter sets, obeys credits, stops and returns to JPEG', () async {
    final packets = <Uint8List>[];
    final host = AttendedHost(executablePath: helper, videoFrame: packets.add);
    Future<void> waitFrames(int count) async {
      final deadline = Stopwatch()..start();
      while (packets.length < count && deadline.elapsed.inSeconds < 6) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(packets.length, count);
    }

    try {
      await host.start(true);
      expect(await host.command('preview 30 960 62'), 'ok');
      expect(await host.command('avc-start'), 'ok');
      await waitFrames(2);
      final first = packets.first;
      expect(ascii.decode(first.sublist(0, 4)), 'YAV1');
      final dimensions = ByteData.sublistView(first);
      expect(dimensions.getUint16(4), inInclusiveRange(2, 960));
      expect(dimensions.getUint16(6), inInclusiveRange(2, 960));
      final offset = 9 + first[8];
      expect(utf8.decode(first.sublist(9, offset)), isNotEmpty);
      final nals = <int>{};
      for (var i = offset; i + 3 < first.length; i++) {
        if (first[i] == 0 && first[i + 1] == 0 && first[i + 2] == 1) nals.add(first[i + 3] & 31);
      }
      expect(nals, containsAll([7, 8, 5]));
      await Future<void>.delayed(const Duration(milliseconds: 180));
      expect(packets.length, 2);
      for (var count = 3; count <= 16; count++) {
        final rate = const [30, 60, 120, 30][count % 4];
        expect(await host.command('preview $rate 960 62'), 'ok');
        expect(await host.command('avc-credit'), 'ok');
        expect(await host.command('ping'), 'ok');
        await waitFrames(count);
        expect(packets.last.take(8), first.take(8), reason: 'A rate change must preserve the frame size and stream header');
      }
      expect(await host.command('avc-stop'), 'ok');
      final stopped = packets.length;
      for (var i = 0; i < 10; i++) {
        final jpeg = await host.command('frame');
        if (jpeg.isNotEmpty) {
          expect(base64Decode(jpeg).take(2), [255, 216]);
          expect(packets.length, stopped);
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      fail('JPEG did not resume');
    } finally {
      host.close();
    }
  }, skip: helper == null);

  test('encoder initialization failure keeps the attended control session alive', () async {
    final temp = await Directory.systemTemp.createTemp('yanyi-no-encoder-');
    final isolated = await File(helper!).copy(temp.uri.resolve('AttendedHost.exe').toFilePath());
    final result = Completer<Uint8List>();
    final host = AttendedHost(executablePath: isolated.path, videoFrame: result.complete);
    try {
      await host.start(true);
      await host.command('avc-start');
      expect(await result.future.timeout(const Duration(seconds: 5)), isEmpty);
      expect(await host.command('ping'), 'ok');
    } finally {
      host.close();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      await temp.delete(recursive: true);
    }
  }, skip: helper == null);
}
