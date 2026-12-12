import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart' as ffi;
import 'package:flutter/material.dart';
import 'package:jni/jni.dart' as jni;
import 'package:localsend_app/web_helper/service.dart';
import 'package:win32/win32.dart' as win;

typedef IncomingNotice = ({BrowserPeer peer, String preview, bool canOpen});
final incomingNotice = ValueNotifier<IncomingNotice?>(null);
Timer? _dismissTimer;
BrowserPeer? _trayPeer;
int _noticeWindow = 0;
BrowserPeer? takeTrayPeer() {
  final peer = _trayPeer;
  _trayPeer = null;
  if (_noticeWindow != 0) win.PostMessage(_noticeWindow, win.WM_APP + 74, 0, 0);
  _noticeWindow = 0;
  incomingNotice.value = null;
  return peer;
}

void Function(BrowserPeer, BrowserItem)? onAssistNotice;

void notifyIncoming(BrowserPeer peer, BrowserItem item, {bool canOpen = true}) {
  if (Platform.isWindows && canOpen && item.name.startsWith('言易远程协助/1 ')) onAssistNotice?.call(peer, item);
  final body = item.path != null
      ? '[文件] ${item.name}'
      : item.name.startsWith('言易远程协助/1 ')
      ? '发来远程协助请求'
      : item.name;
  final text = body.replaceAll(RegExp(r'\s+'), ' ').trim();
  try {
    final foreground = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (Platform.isWindows) {
      _trayPeer = canOpen ? peer : null;
      if (_windowsNotice(peer.name, text) && !foreground) return;
    }
    if (Platform.isAndroid && !foreground) {
      final cls = jni.JClass.forName('org/localsend/localsend_app/FastTransferApplication');
      final title = peer.name.toJString();
      final message = text.toJString();
      try {
        final posted = cls.staticMethodId('postChatNotification', '(Ljava/lang/String;Ljava/lang/String;)Z').call(cls, jni.jboolean.type, [
          title,
          message,
        ]);
        if (posted) return;
      } finally {
        title.release();
        message.release();
        cls.release();
      }
    }
  } catch (e) {
    debugPrint('System notification unavailable: $e');
  }
  incomingNotice.value = (peer: peer, preview: text, canOpen: canOpen);
  _dismissTimer?.cancel();
  _dismissTimer = Timer(const Duration(seconds: 4), () => incomingNotice.value = null);
}

bool _windowsNotice(String sender, String text) {
  return ffi.using((arena) {
    final cls = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16(allocator: arena);
    final process = arena<Uint32>();
    var hwnd = 0;
    while ((hwnd = win.FindWindowEx(0, hwnd, cls, nullptr)) != 0) {
      win.GetWindowThreadProcessId(hwnd, process);
      if (process.value != pid) continue;
      final info = arena<win.NOTIFYICONDATA>();
      info.ref
        ..cbSize = sizeOf<win.NOTIFYICONDATA>()
        ..hWnd = hwnd
        ..uID = 1
        ..uFlags = win.NIF_INFO
        ..szInfoTitle = _limit(sender, 63)
        ..szInfo = _limit(text, 255)
        ..dwInfoFlags = win.NIIF_INFO;
      final shown = win.Shell_NotifyIcon(win.NIM_MODIFY, info) != 0;
      _noticeWindow = hwnd;
      win.PostMessage(hwnd, win.WM_APP + 73, 0, 0);
      return shown;
    }
    return false;
  });
}

String _limit(String value, int maxUnits) {
  if (value.length <= maxUnits) return value;
  var end = maxUnits - 1;
  if (value.codeUnitAt(end - 1) >= 0xd800 && value.codeUnitAt(end - 1) <= 0xdbff) end--;
  return '${value.substring(0, end)}…';
}

class IncomingNoticeHost extends StatelessWidget {
  final Widget child;
  final ValueChanged<BrowserPeer> open;
  const IncomingNoticeHost({required this.child, required this.open, super.key});
  @override
  Widget build(BuildContext context) => Stack(
    children: [
      child,
      ValueListenableBuilder<IncomingNotice?>(
        valueListenable: incomingNotice,
        builder: (context, notice, _) {
          if (notice == null) return const SizedBox.shrink();
          return SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 440),
                margin: const EdgeInsets.all(10),
                child: Material(
                  elevation: 5,
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    leading: const Icon(Icons.chat_bubble_outline),
                    title: Text(notice.peer.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(notice.preview, maxLines: 2, overflow: TextOverflow.ellipsis),
                    trailing: IconButton(tooltip: '关闭提示', icon: const Icon(Icons.close), onPressed: takeTrayPeer),
                    onTap: !notice.canOpen
                        ? null
                        : () {
                            takeTrayPeer();
                            open(notice.peer);
                          },
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ],
  );
}
