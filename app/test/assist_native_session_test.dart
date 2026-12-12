import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/assist/host.dart';

void main() {
  test(
    'real Windows helper survives streamed preview and input for 20 seconds',
    () async {
      final path = Platform.environment['YANYI_TEST_HOST'];
      if (path == null) return;
      final host = AttendedHost(executablePath: path);
      try {
        await host.start(true);
        expect(await host.command('preview 30 960 62'), 'ok');
        final clock = Stopwatch()..start();
        var frames = 0;
        while (clock.elapsed.inSeconds < 20) {
          final data = await host.command('frame');
          if (data.isNotEmpty) {
            final bytes = base64Decode(data);
            expect(bytes.take(2), [255, 216]);
            frames++;
          }
          expect(await host.command('release-input'), 'ok');
          await Future<void>.delayed(const Duration(milliseconds: 34));
        }
        expect(frames, greaterThan(10));
      } finally {
        host.close();
      }
    },
    skip: Platform.environment['YANYI_TEST_HOST'] == null,
    timeout: const Timeout(Duration(seconds: 40)),
  );
}
