import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

final _contact = RegExp(r'^contact [0-8] (?:10000|[0-9]{1,4}) (?:10000|[0-9]{1,4}) [01]$');
bool validTouchInput(String input) => input == 'touch-back' || input == 'touch-reset' || _contact.hasMatch(input);

/// Adapts an already consented YanYi session to noVNC on the local WebView.
/// The listener and its unpredictable URL are owned by GkmeEditor, never LAN exposed.
class RfbBridge {
  final WebSocket socket;
  final Uint8List? Function() frame;
  final int Function() revision;
  final (int, int)? Function()? videoSize;
  final bool Function() nativeInput;
  final bool Function()? touchInput;
  int _touchMask = 0;
  final _touchClock = Stopwatch()..start();
  int _lastMove = -100, _lastWheel = -200;
  (int, int)? _contactPosition;
  final void Function(String) send;
  final List<int> _buffer = [];
  final Set<int> _keys = {};
  int _phase = 0, _width = 1, _height = 1, _revision = -1;
  bool _requested = false, _tight = false, _resize = false, _closed = false;
  List<int>? _down;
  Timer? _timer;

  RfbBridge(
    this.socket, {
    required this.frame,
    required this.revision,
    required this.nativeInput,
    this.touchInput,
    required this.send,
    bool frameNotifications = false,
    this.videoSize,
  }) {
    socket.add(ascii.encode('RFB 003.008\n'));
    socket.listen(_receive, onDone: close, onError: (Object _) => close());
    if (!frameNotifications) _timer = Timer.periodic(const Duration(milliseconds: 8), (_) => _paint());
  }

  void _receive(dynamic data) {
    if (_closed) return;
    if (data is! List<int> || _buffer.length + data.length > 1048576) {
      close();
      return;
    }
    _buffer.addAll(data);
    try {
      while (_consume()) {}
    } catch (_) {
      close();
    }
  }

  int _u16(int i) => (_buffer[i] << 8) | _buffer[i + 1];
  int _u32(int i) => (_buffer[i] << 24) | (_buffer[i + 1] << 16) | (_buffer[i + 2] << 8) | _buffer[i + 3];
  void _drop(int count) => _buffer.removeRange(0, count);
  bool _consume() {
    if (_phase == 0) {
      if (_buffer.length < 12) return false;
      if (ascii.decode(_buffer.sublist(0, 12)) != 'RFB 003.008\n') throw const FormatException('RFB version');
      _drop(12);
      _phase = 1;
      socket.add([1, 1]);
      return true;
    }
    if (_phase == 1) {
      if (_buffer.isEmpty) return false;
      if (_buffer[0] != 1) throw const FormatException('RFB security');
      _drop(1);
      _phase = 2;
      socket.add([0, 0, 0, 0]);
      return true;
    }
    if (_phase == 2) {
      if (_buffer.isEmpty) return false;
      _drop(1);
      _phase = 3;
      final size = videoSize?.call() ?? jpegSize(frame());
      if (size != null) {
        _width = size.$1;
        _height = size.$2;
      }
      final name = utf8.encode('YanYi');
      final out = ByteData(24 + name.length)
        ..setUint16(0, _width)
        ..setUint16(2, _height)
        ..setUint8(4, 32)
        ..setUint8(5, 24)
        ..setUint8(7, 1)
        ..setUint16(8, 255)
        ..setUint16(10, 255)
        ..setUint16(12, 255)
        ..setUint8(14, 16)
        ..setUint8(15, 8)
        ..setUint32(20, name.length);
      out.buffer.asUint8List().setRange(24, 24 + name.length, name);
      socket.add(out.buffer.asUint8List());
      return true;
    }
    if (_buffer.isEmpty) return false;
    switch (_buffer[0]) {
      case 0:
        if (_buffer.length < 20) return false;
        _drop(20);
      case 2:
        if (_buffer.length < 4) return false;
        final count = _u16(2);
        if (count > 512) throw const FormatException('RFB encodings');
        if (_buffer.length < 4 + count * 4) return false;
        final encodings = [for (var i = 0; i < count; i++) _u32(4 + 4 * i)];
        _tight = encodings.contains(7);
        _resize = encodings.contains(0xffffff21);
        if (!_tight) throw const FormatException('Tight JPEG required');
        _drop(4 + count * 4);
      case 3:
        if (_buffer.length < 10) return false;
        if (_buffer[1] == 0) _revision = -1;
        _requested = true;
        _drop(10);
        _paint();
      case 4:
        if (_buffer.length < 8) return false;
        final key = keysymToHid(_u32(4)), down = _buffer[1] != 0;
        if (key != null && nativeInput() && (down ? _keys.add(key) : _keys.remove(key))) send('key $key ${down ? 1 : 0}');
        _drop(8);
      case 5:
        if (_buffer.length < 6) return false;
        final x = (_u16(2).clamp(0, _width - 1) * 10000 / (_width > 1 ? _width - 1 : 1)).round();
        final y = (_u16(4).clamp(0, _height - 1) * 10000 / (_height > 1 ? _height - 1 : 1)).round();
        final mask = _buffer[1];
        if (nativeInput()) {
          send('pointer $x $y ${mask & 127}');
        } else if (touchInput?.call() == true && _down == null) {
          _touch(x, y, mask);
        } else if (mask & 1 != 0) {
          _down ??= [x, y];
        } else if (_down != null) {
          send('gesture ${_down![0]} ${_down![1]} $x $y');
          _down = null;
        }
        _drop(6);
      case 6:
        if (_buffer.length < 8) return false;
        final count = _u32(4);
        if (count > 65536) throw const FormatException('Clipboard disabled');
        if (_buffer.length < 8 + count) return false;
        _drop(8 + count);
      default:
        throw const FormatException('Unsupported RFB message');
    }
    return true;
  }

  void _touch(int x, int y, int mask) {
    final now = _touchClock.elapsedMilliseconds;
    if (mask & 1 != 0) {
      if (_contactPosition == null || (_contactPosition != (x, y) && now - _lastMove >= 12)) {
        send('contact 0 $x $y 1');
        _contactPosition = (x, y);
        _lastMove = now;
      }
    } else if (_contactPosition != null) {
      send('contact 0 $x $y 0');
      _contactPosition = null;
    } else if (mask & 4 != 0 && _touchMask & 4 == 0) {
      send('touch-back');
    } else if (mask & 24 != 0 && now - _lastWheel >= 120) {
      final center = y.clamp(1600, 8400);
      final delta = mask & 8 != 0 ? 1400 : -1400;
      send('gesture $x ${center - delta} $x ${center + delta}');
      _lastWheel = now;
    }
    _touchMask = mask;
  }

  void _paint() {
    if (_closed || _phase != 3 || !_tight || !_requested || revision() == _revision) return;
    final video = videoSize?.call();
    if (video != null) {
      if (_resize && (video.$1 != _width || video.$2 != _height)) {
        _width = video.$1;
        _height = video.$2;
        socket.add(Uint8List.fromList([0, 0, 0, 1, ..._rectangle(-223)]));
        _requested = false;
      }
      return;
    }
    final jpeg = frame(), size = jpegSize(jpeg);
    if (jpeg == null || size == null || jpeg.length >= 4194304) return;
    final changed = size.$1 != _width || size.$2 != _height;
    if (changed && !_resize) return;
    _width = size.$1;
    _height = size.$2;
    final out = BytesBuilder(copy: false)..add([0, 0, 0, changed ? 2 : 1]);
    if (changed) out.add(_rectangle(-223));
    out.add(_rectangle(7));
    out.addByte(0x90);
    var length = jpeg.length;
    out.addByte((length & 127) | (length > 127 ? 128 : 0));
    length >>= 7;
    if (length > 0) {
      out.addByte((length & 127) | (length > 127 ? 128 : 0));
      length >>= 7;
      if (length > 0) out.addByte(length);
    }
    out.add(jpeg);
    socket.add(out.takeBytes());
    _revision = revision();
    _requested = false;
  }

  void frameAvailable() => _paint();

  Uint8List _rectangle(int encoding) =>
      (ByteData(12)
            ..setUint16(4, _width)
            ..setUint16(6, _height)
            ..setInt32(8, encoding))
          .buffer
          .asUint8List();

  void close() {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    if (_contactPosition case (final x, final y)) send('contact 0 $x $y 0');
    _down = null;
    if (nativeInput()) send('release-input');
    unawaited(socket.close());
  }
}

(int, int)? jpegSize(Uint8List? data) {
  if (data == null || data.length < 4 || data[0] != 255 || data[1] != 216) return null;
  var p = 2;
  while (p + 4 <= data.length) {
    if (data[p++] != 255) return null;
    while (p < data.length && data[p] == 255) {
      p++;
    }
    if (p + 3 > data.length) return null;
    final marker = data[p++];
    if (marker == 0xda || marker == 0xd9) return null;
    final length = (data[p] << 8) | data[p + 1];
    if (length < 2 || p + length > data.length) return null;
    if ([0xc0, 0xc1, 0xc2].contains(marker) && length >= 8) {
      final height = (data[p + 3] << 8) | data[p + 4], width = (data[p + 5] << 8) | data[p + 6];
      return width > 0 && height > 0 && width <= 8192 && height <= 8192 ? (width, height) : null;
    }
    p += length;
  }
  return null;
}

int? keysymToHid(int key) {
  if (key >= 65 && key <= 90) return key - 65 + 4;
  if (key >= 97 && key <= 122) return key - 97 + 4;
  if (key >= 49 && key <= 57) return key - 49 + 30;
  if (key >= 0xffbe && key <= 0xffc9) return key - 0xffbe + 58;
  return const {
    48: 39,
    0xff0d: 40,
    0xff1b: 41,
    0xff08: 42,
    0xff09: 43,
    32: 44,
    33: 30,
    64: 31,
    35: 32,
    36: 33,
    37: 34,
    94: 35,
    38: 36,
    42: 37,
    40: 38,
    41: 39,
    95: 45,
    43: 46,
    123: 47,
    125: 48,
    124: 49,
    58: 51,
    34: 52,
    126: 53,
    60: 54,
    62: 55,
    63: 56,
    45: 45,
    61: 46,
    91: 47,
    93: 48,
    92: 49,
    59: 51,
    39: 52,
    96: 53,
    44: 54,
    46: 55,
    47: 56,
    0xffe5: 57,
    0xff63: 73,
    0xff50: 74,
    0xff55: 75,
    0xffff: 76,
    0xff57: 77,
    0xff56: 78,
    0xff53: 79,
    0xff51: 80,
    0xff54: 81,
    0xff52: 82,
    0xffe3: 224,
    0xffe1: 225,
    0xffe9: 226,
    0xffeb: 227,
    0xffe4: 228,
    0xffe2: 229,
    0xffea: 230,
    0xffec: 231,
  }[key];
}
