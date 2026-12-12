import 'package:flutter/material.dart';
import 'package:localsend_app/web_helper/service.dart';

/// Keep the original queue entries, including the original group recipients.
List<MapEntry<String, BrowserItem>> pendingRetries(BrowserHelper helper, BrowserPeer peer, BrowserItem message) => [
  for (final entry in helper.peers.entries)
    if (identical(peer, helper.group) || identical(peer, entry.value))
      for (final item in entry.value.items)
        if (!item.fromBrowser &&
            !item.delivered &&
            (identical(peer, helper.group) && message.groupId != null ? item.groupId == message.groupId : identical(item, message)))
          MapEntry(entry.key, item),
];

class MessageRetryButton extends StatefulWidget {
  final Future<void> Function() onRetry;
  const MessageRetryButton({super.key, required this.onRetry});

  @override
  State<MessageRetryButton> createState() => _MessageRetryButtonState();
}

class _MessageRetryButtonState extends State<MessageRetryButton> {
  bool busy = false;

  Future<void> retry() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await widget.onRetry();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: busy ? '正在重发' : '重新发送',
    onPressed: busy ? null : retry,
    style: IconButton.styleFrom(shape: const CircleBorder()),
    icon: busy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh_rounded),
  );
}
