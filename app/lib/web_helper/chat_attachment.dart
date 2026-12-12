import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:jni/jni.dart' as jni;
import 'package:localsend_app/util/native/channel/android_channel.dart' as android;
import 'package:localsend_app/util/native/open_folder.dart';
import 'package:localsend_app/web_helper/received_folder.dart';
import 'package:open_file/open_file.dart';
import 'package:path/path.dart' as paths;

Future<void> deleteAttachmentFile(String path) async {
  if (Platform.isAndroid && path.startsWith('content://')) {
    final cls = jni.JClass.forName('org/localsend/localsend_app/FastTransferApplication');
    final uri = path.toJString();
    try {
      final removed = cls.staticMethodId('deleteReceivedDocument', '(Ljava/lang/String;)Z').call(cls, jni.jboolean.type, [uri]);
      if (!removed) throw FileSystemException('文件不存在或缺少删除权限', path);
    } finally {
      uri.release();
      cls.release();
    }
    return;
  }
  if (!paths.isAbsolute(path) || await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.file) {
    throw FileSystemException('未找到可删除的文件', path);
  }
  await File(path).delete();
}

Future<void> openChatAttachment(BuildContext context, String path, {bool folder = false}) async {
  try {
    if (path.startsWith('content://') && Platform.isAndroid) {
      final uri = Uri.parse(path);
      if (!folder) {
        await android.openContentUri(uri: path);
        return;
      }
      final segments = uri.pathSegments;
      final tree = segments.indexOf('tree');
      final doc = segments.indexOf('document');
      if (tree >= 0 && tree + 1 < segments.length) {
        final base = segments.take(tree + 2).toList();
        final id = doc >= 0 && doc + 1 < segments.length ? segments[doc + 1] : '';
        if (uri.authority == 'com.android.externalstorage.documents' && id.contains('/')) {
          base.addAll(['document', id.substring(0, id.lastIndexOf('/'))]);
        }
        await android.openContentUri(uri: uri.replace(pathSegments: base).toString());
        return;
      }
      throw const FileSystemException('此文件提供方未提供所在文件夹');
    }
    if (folder) {
      final parent = File(path).parent;
      if (!await parent.exists()) throw const FileSystemException('文件夹已移动或删除');
      if (Platform.isAndroid && context.mounted) {
        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ReceivedFolder(parent)));
      } else if (!Platform.isAndroid) {
        await openFolder(folderPath: parent.path, fileName: paths.basename(path));
      }
    } else {
      final result = await OpenFile.open(path);
      if (result.type != ResultType.done) throw FileSystemException(result.message);
    }
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('打开失败：$e')));
  }
}

class ChatAttachmentMenu extends StatelessWidget {
  bool _mobile(BuildContext context) => {TargetPlatform.android, TargetPlatform.iOS}.contains(Theme.of(context).platform);

  final String? path;
  final Widget child;
  final VoidCallback? onDelete;
  final VoidCallback? onForward;
  final String deleteLabel;
  final String? copyText;
  final bool allowFileDeletion;
  const ChatAttachmentMenu({
    this.path,
    required this.child,
    this.onDelete,
    this.onForward,
    this.deleteLabel = '删除消息',
    this.copyText,
    this.allowFileDeletion = false,
    super.key,
  });

  Future<void> _show(BuildContext context, Offset pos) async {
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final anchor = overlay.globalToLocal(pos);
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(anchor & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        if (path != null) const PopupMenuItem(value: 'open', child: Text('直接打开')),
        if (path != null) const PopupMenuItem(value: 'folder', child: Text('打开所在文件夹')),
        if (copyText != null) const PopupMenuItem(value: 'copy', child: Text('复制文字')),
        if (onForward != null) const PopupMenuItem(value: 'forward', child: Text('转发')),
        if (_mobile(context) && (path != null || copyText != null)) const PopupMenuItem(value: 'share', child: Text('转发到其他应用')),
        if (onDelete != null) PopupMenuItem(value: 'delete', child: Text(deleteLabel)),
        if (allowFileDeletion && path != null) const PopupMenuItem(value: 'purge', child: Text('彻底删除')),
      ],
    );
    if (choice == null || !context.mounted) return;
    if (choice == 'forward') {
      onForward?.call();
    } else if (choice == 'share') {
      try {
        if (Theme.of(context).platform == TargetPlatform.iOS) {
          await const MethodChannel(
            'ios-delegate-channel',
          ).invokeMethod<void>('shareChatMessage', path == null ? {'text': copyText} : {'path': path});
        } else {
          await android.shareChatMessage(path: path, text: copyText);
        }
      } on PlatformException catch (error) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? '无法打开系统分享面板')));
        }
      }
    } else if (choice == 'copy') {
      await Clipboard.setData(ClipboardData(text: copyText!));
    } else if (choice == 'delete' || choice == 'purge') {
      final purge = choice == 'purge';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(purge ? '彻底删除文件？' : deleteLabel),
          content: SingleChildScrollView(child: Text(purge ? '此操作将永久删除以下文件，无法撤销。\n\n$path' : '删除本机会话中的记录？已保存的文件将保留。')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(purge ? '彻底删除' : '删除')),
          ],
        ),
      );
      if (confirmed == true && context.mounted) {
        try {
          if (purge) await deleteAttachmentFile(path!);
          onDelete?.call();
        } catch (e) {
          if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：$e')));
        }
      }
    } else {
      await openChatAttachment(context, path!, folder: choice == 'folder');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (path == null && copyText == null && onDelete == null && onForward == null) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: _mobile(context) ? (e) => _show(context, e.globalPosition) : null,
      onSecondaryTapUp: {TargetPlatform.android, TargetPlatform.windows}.contains(Theme.of(context).platform)
          ? (e) => _show(context, e.globalPosition)
          : null,
      child: child,
    );
  }
}
