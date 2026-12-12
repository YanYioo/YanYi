import 'dart:convert';

import 'package:localsend_app/assist/invitation.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:uuid/uuid.dart';

Future<void> deliverAssistInvitation(Ref ref, Device device, String link, {required bool screen, bool controlRemote = true}) async {
  final invitation = parseAssistInvite(link);
  final mode = '${controlRemote ? "" : "offer-"}${screen ? "screen" : "blind"}';
  final bytes = utf8.encode('言易远程协助/1 $mode $link');
  final sessionId = 'assist-${const Uuid().v4()}';
  final sender = ref.notifier(sendProvider);
  var delivered = false;
  try {
    await sender.startSession(
      target: device,
      background: true,
      queueSessionId: sessionId,
      files: [
        CrossFile(
          name: '消息-${invitation.pathSegments.last.substring(0, 8)}.txt',
          fileType: FileType.text,
          size: bytes.length,
          bytes: bytes,
          path: null,
          asset: null,
          thumbnail: null,
          lastModified: null,
          lastAccessed: null,
        ),
      ],
      onDelivered: () => delivered = true,
    );
    if (delivered) return;
    final session = ref.read(sendProvider)[sessionId];
    final reason = switch (session?.status) {
      SessionStatus.recipientBusy => '对方正在接收其他内容，请稍后重试',
      SessionStatus.declined => '对方拒绝了请求',
      SessionStatus.canceledByReceiver => '对方取消了接收',
      SessionStatus.canceledBySender => '发送已取消',
      SessionStatus.tooManyAttempts => '请求过于频繁，请稍后重试',
      _ => session?.errorMessage ?? session?.files.values.map((file) => file.errorMessage).whereType<String>().firstOrNull ?? '没有收到对方的接收确认，请重新连接设备',
    };
    throw FormatException('协助请求未送达：$reason');
  } finally {
    if (ref.read(sendProvider).containsKey(sessionId)) sender.closeSession(sessionId);
  }
}
