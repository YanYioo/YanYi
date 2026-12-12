import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/services.dart';
import 'package:jni/jni.dart' as jni;
import 'package:localsend_app/assist/rfb_bridge.dart';

class GkmeEditor {
  static GkmeEditor? _active;
  static Future<void> _switching = Future.value();
  Future<void> _shutdown = Future.value();
  HttpServer? _server;
  WebSocket? _input;
  Process? _window;
  bool _closed = false;
  bool _nativeInput = false;
  bool _touchInput = false;
  void enableTouchInput() {
    _touchInput = true;
    _input?.add('touch-v1');
  }

  RfbBridge? _viewer;
  bool get viewerConnected => _input?.readyState == WebSocket.open;
  bool get isOpen => !_closed && _server != null;
  void frameAvailable() => _viewer?.frameAvailable();
  String? _disconnected;
  jni.JClass? _codec;
  jni.JString? _videoToken;
  bool feedVideo(Uint8List packet) {
    final cls = _codec, token = _videoToken;
    if (_closed || cls == null || token == null) return false;
    final bytes = jni.JByteArray.of(packet);
    try {
      return cls.staticMethodId('offer', '(Ljava/lang/String;[B)Z').call(cls, jni.jboolean.type, [token, bytes]);
    } finally {
      bytes.release();
    }
  }

  void stopVideo() {
    final cls = _codec, token = _videoToken;
    if (cls != null && token != null) cls.staticMethodId('reset', '(Ljava/lang/String;)V').call(cls, jni.jvoid.type, [token]);
  }

  void disconnect(String reason) {
    if (_closed) return;
    stopVideo();
    _disconnected = reason;
    _viewer?.close();
    if (viewerConnected) _input?.add('assist-ended $reason');
  }

  void enableNativeInput() {
    _nativeInput = true;
    _input?.add('windows-input');
  }

  Future<void> open(
    void Function(String) send,
    Uint8List? Function() frame,
    bool nativeInput, {
    required bool live,
    bool touchInput = false,
    Map<String, Object>? presentation,
    void Function(int)? previewMode,
    void Function(String)? previewPreference,
    Map<String, Object?> Function()? previewStats,
    void Function(bool)? previewVisibility,
    int Function()? frameRevision,
    void Function()? videoRetry,
    void Function(bool)? videoDemand,
    void Function()? videoError,
    (int, int)? Function()? videoSize,
    String? windowsExecutable,
  }) async {
    _nativeInput = nativeInput;
    _touchInput = touchInput;
    final random = Random.secure();
    final token = base64UrlEncode(List.generate(24, (_) => random.nextInt(256)));
    if (live && presentation?['screen'] == true && Platform.isAndroid) {
      _codec = jni.JClass.forName('org/localsend/localsend_app/AvcSurface');
      _videoToken = token.toJString();
    }
    final preparation = _switching.then((_) async {
      if (_closed) return;
      await _active?.close();
      _active = this;
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 39276);
      if (_closed) await _server!.close(force: true);
    });
    _switching = preparation.then<void>((_) {}, onError: (Object _) {});
    await preparation;
    if (_closed) return;
    final server = _server!;
    final origin = 'http://127.0.0.1:${server.port}';
    final assets = (await AssetManifest.loadFromAssetBundle(rootBundle)).listAssets().toSet();
    if (_closed) return;
    server.listen((request) async {
      final parts = request.uri.pathSegments;
      final res = request.response;
      try {
        if (_closed ||
            request.headers.value('host') != '127.0.0.1:${server.port}' ||
            request.method != 'GET' ||
            parts.length < 2 ||
            parts.first != token) {
          res.statusCode = 404;
        } else {
          final requested = parts.skip(1).join('/');
          final path = presentation == null
              ? requested
              : switch (requested) {
                  'index.html' => 'assist-view.html',
                  'gamepad.html' => 'index.html',
                  _ => requested,
                };
          if (path == 'remote' &&
              live &&
              presentation?['screen'] == true &&
              _disconnected == null &&
              request.headers.value('origin') == origin &&
              WebSocketTransformer.isUpgradeRequest(request)) {
            final ws = await WebSocketTransformer.upgrade(request);
            if (_closed) {
              await ws.close();
              return;
            }
            _viewer?.close();
            _viewer = RfbBridge(
              ws,
              frame: frame,
              revision: frameRevision ?? () => 0,
              nativeInput: () => _nativeInput,
              touchInput: () => _touchInput,
              send: send,
              frameNotifications: true,
              videoSize: videoSize,
            );
            return;
          }
          if (path == 'input' && request.headers.value('origin') == origin && WebSocketTransformer.isUpgradeRequest(request)) {
            final ws = await WebSocketTransformer.upgrade(request);
            if (_closed) {
              await ws.close();
              return;
            }
            if (_touchInput && _input != null) send('touch-reset');
            unawaited(_input?.close());
            _input = ws;
            ws.add(live ? 'assist-live' : 'assist-edit');
            if (_disconnected != null) ws.add('assist-ended $_disconnected');
            if (_nativeInput) ws.add('windows-input');
            if (_touchInput) ws.add('touch-v1');
            ws.listen(
              (msg) {
                if (_closed ||
                    _disconnected != null ||
                    !identical(ws, _input) ||
                    msg is! String ||
                    (msg.length > 48 && !(msg.startsWith('text ') && msg.length <= 2740))) {
                  return;
                }
                if (_codec != null && msg == 'avc-retry') {
                  videoRetry?.call();
                  return;
                }
                if (_codec != null && msg == 'avc-error') {
                  videoError?.call();
                  return;
                }
                if (_codec != null && (msg == 'avc-view 1' || msg == 'avc-view 0')) {
                  videoDemand?.call(msg.endsWith('1'));
                  return;
                }
                if (live && const {'quality responsive', 'quality balanced', 'quality detailed', 'quality uhd'}.contains(msg)) {
                  previewPreference?.call(msg.substring(8));
                  return;
                }
                if (live && msg.startsWith('preview-mode ')) {
                  final value = int.tryParse(msg.substring(13));
                  if ([0, 30, 60, 120].contains(value)) previewMode?.call(value!);
                  return;
                }
                if (live && (msg == 'preview-visible 0' || msg == 'preview-visible 1')) {
                  previewVisibility?.call(msg.endsWith('1'));
                  return;
                }
                if (live && _touchInput && validTouchInput(msg)) {
                  send(msg);
                  return;
                }
                if (_nativeInput && validNativeInput(msg)) {
                  send(msg);
                  return;
                }
                if (live && presentation?['screen'] == true && RegExp(r'^gesture(?: (?:10000|[0-9]{1,4})){4}$').hasMatch(msg)) {
                  send(msg);
                  return;
                }
                final m = RegExp(r'^tap (10000|[0-9]{1,4}) (10000|[0-9]{1,4})$').firstMatch(msg);
                if (m != null) send('gesture ${m[1]} ${m[2]} ${m[1]} ${m[2]}');
              },
              onError: (Object _) {},
              onDone: () {
                if (identical(ws, _input) && !_closed) {
                  videoDemand?.call(false);
                  previewVisibility?.call(true);
                }
                if (_nativeInput && identical(ws, _input)) send('release-input');
                if (_touchInput && identical(ws, _input)) send('touch-reset');
              },
            );
            return;
          }
          res.headers.set('Cache-Control', 'no-store');
          res.headers.set('Referrer-Policy', 'no-referrer');
          res.headers.set('X-Frame-Options', requested == 'gamepad.html' && presentation != null ? 'SAMEORIGIN' : 'DENY');
          if (path == 'view-options' && presentation != null) {
            res.headers.contentType = ContentType.json;
            res.write(jsonEncode(presentation));
          } else if (path == 'view-stats' && live && _disconnected == null && previewStats != null) {
            res.headers.contentType = ContentType.json;
            res.write(jsonEncode(previewStats()));
          } else if (path == 'frame') {
            final data = frame();
            final revision = frameRevision?.call();
            if (data == null) {
              res.statusCode = 404;
            } else if (revision != null && request.headers.value('If-None-Match') == '"$revision"') {
              res.statusCode = 304;
            } else {
              if (revision != null) res.headers.set('ETag', '"$revision"');
              res.headers.contentType = ContentType('image', 'jpeg');
              res.add(data);
            }
          } else if (assets.contains('assets/gkme/$path')) {
            final type =
                {
                  'js': 'application/javascript',
                  'html': 'text/html',
                  'css': 'text/css',
                  'png': 'image/png',
                  'ico': 'image/x-icon',
                  'webmanifest': 'application/manifest+json',
                }[path.split('.').last] ??
                'text/plain';
            res.headers.set('Content-Type', type);
            final data = await rootBundle.load('assets/gkme/$path');
            res.add(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
          } else {
            res.statusCode = 404;
          }
        }
        await res.close();
      } catch (_) {
        try {
          await res.close();
        } catch (_) {}
      }
    });
    final url = '$origin/$token/index.html';
    if (Platform.isAndroid) {
      final cls = jni.JClass.forName('org/localsend/localsend_app/FastTransferApplication');
      final arg = url.toJString();
      try {
        cls.staticMethodId('openGkmeEditor', '(Ljava/lang/String;)V').call(cls, jni.jvoid.type, [arg]);
      } finally {
        arg.release();
        cls.release();
      }
    } else {
      final exe = windowsExecutable ?? File(Platform.resolvedExecutable).parent.uri.resolve('GkmeEditor.exe').toFilePath();
      final window = await Process.start(exe, [url]);
      if (_closed) {
        window.kill();
        return;
      }
      _window = window;
      final result = await window.exitCode;
      if (!_closed) {
        unawaited(close());
        if (result != 0) throw StateError('WebView2');
      }
    }
  }

  Future<void> close() {
    if (_closed) return _shutdown;
    stopVideo();
    _codec?.release();
    _videoToken?.release();
    _codec = null;
    _videoToken = null;
    _closed = true;
    _viewer?.close();
    unawaited(_input?.close());
    _shutdown = _server?.close(force: true).then<void>((_) {}) ?? Future.value();
    _window?.kill();
    return _shutdown;
  }
}

bool validNativeInput(String value) {
  if (value.startsWith('text ')) {
    if (value.length > 2740) return false;
    try {
      final text = utf8.decode(base64.decode(value.substring(5)));
      return text.isNotEmpty && text.length <= 512 && !RegExp(r'[\x00-\x1f\x7f]').hasMatch(text);
    } on FormatException {
      return false;
    }
  }
  if (value == 'release-input') return true;
  final pointer = RegExp(r'^pointer (10000|[0-9]{1,4}) (10000|[0-9]{1,4}) ([0-9]{1,3})$').firstMatch(value);
  if (pointer != null) return int.parse(pointer[3]!) <= 127;
  return RegExp(r'^(?:key [0-9]{1,3} [01]|mb [0-4] [01]|move(?: -?[0-9]{1,4}){4})$').hasMatch(value);
}
