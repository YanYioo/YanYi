import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:localsend_app/assist/host.dart';
import 'package:localsend_app/assist/preview_pacer.dart';
import 'package:localsend_app/assist/rfb_bridge.dart';

class _FragmentedSocket extends Fake implements WebSocket {
  final WebSocket base;
  Future<void> pending = Future.value();
  bool closed = false;
  _FragmentedSocket(this.base);
  @override
  void add(dynamic data) {
    pending = pending.then((_) async {
      final bytes = data as List<int>;
      for (var start = 0; start < bytes.length && !closed; start += 4096) {
        await Future<void>.delayed(const Duration(milliseconds: 3));
        if (!closed) base.add(bytes.sublist(start, (start + 4096).clamp(0, bytes.length)));
      }
    });
  }

  @override
  StreamSubscription<dynamic> listen(void Function(dynamic)? onData, {Function? onError, void Function()? onDone, bool? cancelOnError}) {
    return base
        .expand<dynamic>((data) sync* {
          final bytes = data as List<int>;
          for (var i = 0; i < bytes.length; i += 3) {
            yield bytes.sublist(i, (i + 3).clamp(0, bytes.length));
          }
        })
        .listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
    await pending;
    await base.close(code, reason);
  }
}

void main() {
  test(
    'real noVNC browser receives Windows frames and GKME input reaches a native target',
    () async {
      final hostPath = Platform.environment['YANYI_TEST_HOST']!;
      final fixtures = Directory('${Directory.current.path}/test/fixtures/remote');
      final temp = await Directory.systemTemp.createTemp('yanyi-native-rfb-');
      final log = '${temp.path}/input.log';
      final probeSource = fixtures.uri.resolve('RemoteInputProbe.cs').toFilePath(windows: true);
      final probeExe = temp.uri.resolve('RemoteInputProbe.exe').toFilePath(windows: true);
      expect(File(probeSource).existsSync(), true, reason: probeSource);
      final compiled = await Process.run('${Platform.environment['SystemRoot']}/Microsoft.NET/Framework64/v4.0.30319/csc.exe', [
        '/nologo',
        '/target:winexe',
        '/out:$probeExe',
        '/r:System.Drawing.dll',
        '/r:System.Windows.Forms.dll',
        probeSource,
      ]);
      expect(compiled.exitCode, 0, reason: '${compiled.stdout}\n${compiled.stderr}');
      final target = await Process.start(probeExe, [log]);
      unawaited(target.stdout.drain<void>());
      unawaited(target.stderr.drain<void>());
      final native = AttendedHost(executablePath: hostPath);
      HttpServer? server;
      Process? browser;
      Timer? poll;
      RfbBridge? bridge;
      Uint8List? frame;
      var revision = 0, capturing = false, synthetic = false, avcFailed = false;
      final encoder = PreviewPacer();
      final errors = <Object>[];
      final latencies = <int>[];
      try {
        await native.start(true);
        expect(await native.command('preview 30 960 62'), 'ok');
        final controls = <String>[];
        void send(String msg) {
          controls.add(msg);
          final elapsed = Stopwatch()..start();
          unawaited(
            native.command(msg).then((reply) {
              if (reply != 'ok') errors.add(reply);
              latencies.add(elapsed.elapsedMilliseconds);
            }, onError: (Object e) => errors.add(e)),
          );
        }

        poll = Timer.periodic(const Duration(milliseconds: 34), (_) async {
          if (capturing) return;
          capturing = true;
          try {
            final data = await native.command('frame');
            if (data.isNotEmpty && !synthetic) {
              frame = base64Decode(data);
              revision++;
              bridge?.frameAvailable();
            }
          } catch (e) {
            errors.add(e);
          } finally {
            capturing = false;
          }
        });
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final root = Directory(Platform.environment['YANYI_TEST_WEB_ROOT'] ?? '${Directory.current.path}/assets/gkme');
        server.listen((request) async {
          final path = request.uri.path;
          if (path == '/remote') {
            final ws = await WebSocketTransformer.upgrade(request);
            bridge = RfbBridge(
              Platform.environment['YANYI_TEST_FRAGMENT'] == '1' ? _FragmentedSocket(ws) : ws,
              frame: () => frame,
              revision: () => revision,
              nativeInput: () => true,
              send: send,
              frameNotifications: true,
            );
            return;
          }
          if (path == '/input') {
            final ws = await WebSocketTransformer.upgrade(request);
            ws.add('assist-live');
            ws.add('windows-input');
            ws.listen((msg) async {
              if (msg is String &&
                  (msg.startsWith('key ') || msg.startsWith('text ') || msg.startsWith('mb ') || msg.startsWith('move ') || msg == 'release-input')) {
                send(msg);
              }
              if (msg == 'avc-error') avcFailed = true;
              if (msg is String && msg.startsWith('quality ')) {
                encoder.preference = msg.substring(8);
                expect(await native.command(encoder.command), 'ok');
              }
            });
            return;
          }
          if (path == '/view-options') {
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'screen': !(request.headers.value('referer')?.contains('blind=1') ?? false),
                'split': true,
                'turns': 0,
                'fps': 30,
                'mobile': request.headers.value('referer')?.contains('mobile=1') ?? false,
              }),
            );
          } else if (path == '/probe') {
            request.response.headers.contentType = ContentType.json;
            request.response.write(await File('$log.json').readAsString());
          } else if (path == '/view-stats') {
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'adaptive': true,
                'unicodeText': true,
                'avcFailed': avcFailed,
                'frames': revision,
                'bytes': 0,
                'timeMs': DateTime.now().millisecondsSinceEpoch,
                'inputAckMs': null,
                'preference': encoder.preference,
              }),
            );
          } else if (path == '/probe-presses') {
            request.response.headers.contentType = ContentType.json;
            request.response.write(jsonEncode(controls.where((msg) => msg.startsWith('pointer ') && msg.endsWith(' 1')).toList()));
          } else if (path == '/probe-log') {
            request.response.write(await File(log).exists() ? await File(log).readAsString() : '');
          } else if (path == '/test-pattern') {
            final pattern = img.Image(width: 320, height: 240);
            const colors = [
              [220, 30, 30],
              [30, 210, 30],
              [30, 30, 220],
              [220, 210, 30],
            ];
            for (var y = 0; y < 240; y++) {
              for (var x = 0; x < 320; x++) {
                final c = colors[(y >= 120 ? 2 : 0) + (x >= 160 ? 1 : 0)];
                pattern.setPixelRgb(x, y, c[0], c[1], c[2]);
              }
            }
            synthetic = true;
            frame = Uint8List.fromList(img.encodeJpg(pattern, quality: 90));
            revision++;
            bridge?.frameAvailable();
            request.response.write('ok');
          } else {
            final file = File(
              '${root.path}/${path == '/'
                  ? 'assist-view.html'
                  : path == '/gamepad.html'
                  ? 'index.html'
                  : path.substring(1)}',
            );
            if (!await file.exists()) {
              request.response.statusCode = 404;
            } else {
              final ext = file.path.split('.').last;
              request.response.headers.set(
                'Content-Type',
                {'html': 'text/html;charset=utf-8', 'js': 'application/javascript', 'css': 'text/css', 'png': 'image/png'}[ext] ??
                    'application/octet-stream',
              );
              request.response.add(await file.readAsBytes());
            }
          }
          await request.response.close();
        });
        browser = await Process.start(r'C:\Program Files\Google\Chrome\Application\chrome.exe', [
          '--headless=new',
          '--no-first-run',
          '--disable-gpu',
          '--no-default-browser-check',
          '--remote-debugging-port=0',
          '--window-size=1400,900',
          '--user-data-dir=${temp.path}/chrome',
          'http://127.0.0.1:${server.port}/',
        ]);
        unawaited(browser.stdout.drain<void>());
        unawaited(browser.stderr.drain<void>());
        final result = await Process.run(
          'node',
          ['--experimental-websocket', '${fixtures.path}/remote_rfb_browser_test.mjs'],
          environment: {'YANYI_TEST_SCREENSHOT': '${temp.path}/sidebar.png', 'YANYI_TEST_CHROME_PROFILE': '${temp.path}/chrome'},
        );
        stdout.writeln(result.stdout);
        expect(result.exitCode, 0, reason: result.stderr.toString());
        expect(errors, isEmpty);
        expect(controls.any((s) => s.startsWith('pointer ')), isTrue);
        expect(controls, containsAll(['key 4 1', 'key 4 0']));
        expect(await File(log).readAsString(), contains('down:A'));
        expect(await File(log).readAsString(), contains('up:A'));
        latencies.sort();
        final p95 = latencies[(latencies.length * .95).floor()];
        expect(p95, lessThan(500));
        stdout.writeln(
          'Native input acknowledgements: ${latencies.length}; p95 $p95 ms; fragmented=${Platform.environment['YANYI_TEST_FRAGMENT'] == '1'}',
        );
      } finally {
        poll?.cancel();
        bridge?.close();
        native.close();
        await server?.close(force: true);
        browser?.kill();
        target.kill();
      }
    },
    skip: Platform.environment['YANYI_TEST_HOST'] == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
