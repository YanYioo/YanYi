import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:jni/jni.dart' as jni;

class AttendedHost {
  final String? executablePath;
  final void Function(Uint8List)? videoFrame;
  final bool remembered;
  final Future<void> Function(bool)? changeMode;
  final void Function()? onStopped;
  AttendedHost({this.executablePath, this.videoFrame, this.remembered = false, this.changeMode, this.onStopped});
  Process? _process;
  ServerSocket? _listener;
  Socket? _channel;
  StreamIterator<String>? _lines;
  Future<void> _pending = Future.value();
  bool _closed = false;
  static AttendedHost? _desktopHost;
  static bool get desktopBusy => _desktopHost != null;

  static String android(String value) {
    final cls = jni.JClass.forName('org/localsend/localsend_app/AttendedInput');
    final arg = value.toJString();
    try {
      final result = cls.staticMethodId('command', '(Ljava/lang/String;)Ljava/lang/String;').call(cls, jni.JString.type, [arg]);
      return result.toDartString(releaseOriginal: true);
    } finally {
      arg.release();
      cls.release();
    }
  }

  static Future<void> awaitAccessibility(bool Function() cancelled) async {
    if (android('status') == 'ready') return;
    if (android('open-settings') == 'ok') {
      for (int i = 0; i < 240 && !cancelled(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (android('status') == 'ready') return;
      }
    }
    throw StateError('请在系统无障碍设置中启用「言易远程协助」，然后返回。');
  }

  Future<void> start(bool screen) async {
    final mode = screen ? 'screen' : 'blind';
    if (Platform.isAndroid) {
      await awaitAccessibility(() => _closed);
      if (_closed) throw StateError('会话已结束');
      final response = android(mode);
      if (response != 'ok') throw StateError(response == 'requiresAndroid11' ? '手机共享画面需要 Android 11 或以上版本' : '请在系统无障碍设置中启用「言易远程协助」');
      for (var i = 0; i < 1200 && !_closed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        if (_closed) break;
        final status = android('status');
        if (status == 'active') return;
        if (i >= 20 && status != 'awaitingConsent') break;
      }
      throw StateError('共享未启动，请解锁设备并确认系统录屏授权。');
    }
    if (_desktopHost != null) throw StateError('本机已有远程协助会话');
    _desktopHost = this;
    final executable = executablePath ?? File(Platform.resolvedExecutable).parent.uri.resolve('AttendedHost.exe').toFilePath();
    try {
      final listener = _listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final token = base64UrlEncode(List.generate(32, (_) => Random.secure().nextInt(256)));
      final process = _process = await Process.start(
        executable,
        [mode, '${listener.port}', token],
        environment: {'YANYI_CONNECTION': changeMode == null ? 'once' : (remembered ? 'remember' : 'ask')},
      );
      if (_closed) {
        process.kill();
        throw StateError('会话已结束');
      }
      unawaited(_readVideo(process.stdout));
      unawaited(_readSessionEvents(process));
      unawaited(
        process.exitCode.then((_) {
          if (!_closed) onStopped?.call();
        }),
      );
      final channel = _channel = await listener.first.timeout(const Duration(seconds: 30));
      await listener.close();
      channel.setOption(SocketOption.tcpNoDelay, true);
      if (_closed) throw StateError('会话已结束');
      _lines = StreamIterator(channel.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()));
      if (!await _lines!.moveNext().timeout(const Duration(seconds: 5)) ||
          _lines!.current != token ||
          !await _lines!.moveNext().timeout(const Duration(seconds: 30)) ||
          _lines!.current != 'ready') {
        throw StateError('协助服务启动失败，请重试');
      }
    } catch (_) {
      close();
      rethrow;
    }
  }

  Future<void> _readSessionEvents(Process process) async {
    try {
      await for (final event in process.stderr.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter())) {
        if (_closed || changeMode == null || (event != 'remember' && event != 'forget')) continue;
        await changeMode!(event == 'remember');
        if (!_closed) process.stdin.writeln('saved');
      }
    } catch (_) {
      if (!_closed) onStopped?.call();
    }
  }

  Future<void> _readVideo(Stream<List<int>> stream) async {
    final header = ByteData(4);
    var used = 0, offset = 0;
    Uint8List? payload;
    try {
      await for (final bytes in stream) {
        var pos = 0;
        while (pos < bytes.length && !_closed) {
          if (payload == null) {
            while (used < 4 && pos < bytes.length) {
              header.setUint8(used++, bytes[pos++]);
            }
            if (used < 4) continue;
            final size = header.getUint32(0);
            used = offset = 0;
            if (size > 3000000) throw const FormatException('Video size');
            if (size == 0) {
              videoFrame?.call(Uint8List(0));
              continue;
            }
            payload = Uint8List(size);
          }
          final count = min(payload.length - offset, bytes.length - pos);
          payload.setRange(offset, offset + count, bytes, pos);
          pos += count;
          offset += count;
          if (offset == payload.length) {
            videoFrame?.call(payload);
            payload = null;
          }
        }
      }
    } catch (_) {
      if (!_closed) videoFrame?.call(Uint8List(0));
    }
  }

  Future<String> command(String cmd) {
    final next = _pending.then((_) => _command(cmd));
    _pending = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<String> _command(String cmd) async {
    if (_closed) throw StateError('会话已结束');
    if (Platform.isAndroid) return android(cmd);
    _channel!.write('$cmd\n');
    await _channel!.flush();
    final phase = cmd.split(' ').first;
    if (!await _lines!.moveNext().timeout(const Duration(seconds: 5), onTimeout: () => throw StateError('输入服务响应超时：$phase'))) {
      throw StateError('输入服务已退出：$phase');
    }
    return _lines!.current;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    if (identical(_desktopHost, this)) _desktopHost = null;
    unawaited(_listener?.close());
    _channel?.destroy();
    unawaited(_lines?.cancel());
    if (Platform.isAndroid) {
      android('end');
    }
    final child = _process;
    if (child != null) {
      unawaited(child.stdin.close().catchError((Object _) {}));
      unawaited(
        child.exitCode.timeout(
          const Duration(seconds: 2),
          onTimeout: () {
            child.kill();
            return -1;
          },
        ),
      );
    }
  }
}
