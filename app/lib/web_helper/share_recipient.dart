import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_app/web_helper/service.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:share_handler/share_handler.dart';

/// Each incoming share owns its own draft so another intent cannot change the
/// attachments or recipient of the picker that is already on screen.
Future<void> _pickers = Future.value();

Future<void> receiveAndroidShare(NavigatorState navigator, SharedMedia payload) async {
  final draft = <BrowserItem>[];
  // Prepare immediately, including when another recipient picker is visible.
  // Capture errors here so a queued picker never has an unhandled future.
  Future<String?> prepare() async {
    try {
      await startMail();
      final message = payload.content;
      final relay = RegExp(r'^yanyi-local-share:([0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12})$').firstMatch(message ?? '');
      if (relay != null) {
        final base = await getApplicationSupportDirectory();
        final dir = Directory(path.join(base.path, 'yanyi-incoming', relay.group(1)!));
        final manifest = File(path.join(dir.path, 'share.json'));
        if (await manifest.exists()) {
          try {
            final data = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
            final text = data['text'] as String;
            if (text.trim().isNotEmpty) draft.add(BrowserItem(text, null, false));
            final names = (data['files'] as List).cast<String>();
            for (var i = 0; i < names.length; i++) {
              draft.add(await mailHelper.stageFile(names[i], path.join(dir.path, '$i')));
            }
            return draft.isEmpty ? '没有收到可转发的文字或附件。' : null;
          } finally {
            await dir.delete(recursive: true);
          }
        }
        return '分享内容已失效，请从来源应用重新分享。';
      }
      if (message != null && message.trim().isNotEmpty) {
        draft.add(BrowserItem(message, null, false));
      }
      final cache = await (await getTemporaryDirectory()).resolveSymbolicLinks();
      for (final attachment in payload.attachments?.whereType<SharedAttachment>() ?? <SharedAttachment>[]) {
        final file = File(attachment.path);
        final source = await file.resolveSymbolicLinks();
        if (!path.isWithin(cache, source) && !path.isWithin('/storage', source) && !path.isWithin('/mnt/media_rw', source)) {
          throw const FileSystemException('无法读取外部分享的附件，请从来源应用重新分享');
        }
        draft.add(await mailHelper.stageFile(path.basename(attachment.path), source));
      }
      return draft.isEmpty ? '没有收到可转发的文字或附件。' : null;
    } catch (e) {
      return '读取分享内容失败：$e';
    }
  }

  await _chooseRecipient(navigator, draft, prepare());
}

Future<void> forwardChatMessage(NavigatorState navigator, BrowserItem message) async {
  final draft = <BrowserItem>[];
  Future<String?> prepare() async {
    try {
      if (message.path == null) {
        draft.add(BrowserItem(message.name, null, false));
      } else {
        draft.add(await mailHelper.stageFile(message.name, message.path!));
      }
      return null;
    } catch (e) {
      return '无法转发：文件已移动、删除或无法读取。\n$e';
    }
  }

  await _chooseRecipient(navigator, draft, prepare(), serialize: false);
}

Future<void> _chooseRecipient(NavigatorState navigator, List<BrowserItem> draft, Future<String?> ready, {bool serialize = true}) async {
  final previous = serialize ? _pickers : Future<void>.value();
  final finished = Completer<void>();
  if (serialize) _pickers = finished.future;
  var accepted = false;
  try {
    await previous;
    final error = await ready;
    if (!navigator.mounted) return;
    await navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => _RecipientPicker(
          draft: draft,
          error: error,
          onChoose: (peer) {
            mailHelper.appendBatch(peer, draft);
            accepted = true;
          },
        ),
      ),
    );
  } finally {
    try {
      await ready;
      if (!accepted) {
        for (final item in draft) {
          if (item.path != null) {
            final file = File(item.path!);
            if (await file.exists()) await file.delete();
          }
        }
      }
    } finally {
      finished.complete();
    }
  }
}

class _RecipientPicker extends StatefulWidget {
  final List<BrowserItem> draft;
  final String? error;
  final ValueChanged<BrowserPeer> onChoose;
  const _RecipientPicker({required this.draft, required this.error, required this.onChoose});
  @override
  State<_RecipientPicker> createState() => _RecipientPickerState();
}

class _RecipientPickerState extends State<_RecipientPicker> {
  String query = '';
  bool sent = false;
  void choose(BrowserPeer peer) {
    if (sent) return;
    try {
      widget.onChoose(peer);
      sent = true;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已加入与 ${peer.name} 的对话')));
      Navigator.pop(context);
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('加入投递队列失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final files = widget.draft.where((item) => item.path != null);
    final message = widget.draft.where((item) => item.path == null).firstOrNull?.name;
    return Scaffold(
      appBar: AppBar(title: const Text('转发给联系人')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: widget.error != null
              ? Center(child: Text(widget.error!))
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (message != null) Text(message, maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (files.isNotEmpty)
                      Text(
                        files.length == 1 ? files.first.name : '${files.first.name} 等 ${files.length} 个附件',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    const SizedBox(height: 12),
                    TextField(
                      decoration: const InputDecoration(labelText: '搜索联系人'),
                      onChanged: (value) => setState(() => query = value.trim().toLowerCase()),
                    ),
                    Expanded(
                      child: ValueListenableBuilder<int>(
                        valueListenable: mailRevision,
                        builder: (context, _, child) {
                          final people = mailHelper.peers.values.where((p) => p.name.toLowerCase().contains(query)).toList();
                          if (people.isEmpty) return Center(child: Text(query.isEmpty ? '还没有联系人。请让对方打开言易，或用电脑打开网页助手链接。' : '未找到匹配的联系人'));
                          return ListView.builder(
                            itemCount: people.length,
                            itemBuilder: (context, i) {
                              final peer = people[i];
                              return ListTile(leading: const Icon(Icons.person_outline), title: Text(peer.name), onTap: () => choose(peer));
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
