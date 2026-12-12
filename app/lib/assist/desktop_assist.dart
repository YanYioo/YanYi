import 'dart:async';

import 'package:flutter/material.dart';

typedef AssistBuilder = Widget Function(BuildContext context, DesktopSession? session);

/// The desktop session is a sibling of the app navigator. Opening a chat,
/// popping its route or changing tabs must not own the lifetime of the link.
class DesktopSession {
  final _DesktopAssistHostState _host;
  final AssistBuilder builder;
  final done = Completer<void>();
  final String label;
  String status = '';
  bool get expanded => _host.current == this && _host.expanded;
  DesktopSession._(this._host, this.label, this.builder);

  void report(String next) {
    if (_host.current == this && status != next) _host.updateStatus(this, next);
  }

  void finish(String reason) {
    if (_host.current == this) _host.stop(reason);
  }
}

class DesktopAssistHost extends StatefulWidget {
  final Widget child;
  const DesktopAssistHost({super.key, required this.child});

  static bool busy(BuildContext context, {bool notify = false}) {
    final active = context.findAncestorStateOfType<_DesktopAssistHostState>()?.current != null;
    if (active && notify) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('已有远程协助，可在上方查看或结束。')));
    }
    return active;
  }

  static Future<void> present(BuildContext context, String label, AssistBuilder builder) async {
    final host = context.findAncestorStateOfType<_DesktopAssistHostState>();
    if (host == null) {
      await Navigator.of(context).push<void>(MaterialPageRoute(builder: (route) => builder(route, null)));
      return;
    }
    if (busy(context, notify: true)) return;
    await host.start(label, builder);
  }

  @override
  State<DesktopAssistHost> createState() => _DesktopAssistHostState();
}

class _DesktopAssistHostState extends State<DesktopAssistHost> {
  DesktopSession? current;
  bool expanded = false;

  Future<void> start(String label, AssistBuilder builder) {
    final session = DesktopSession._(this, label, builder);
    setState(() {
      current = session;
      expanded = false;
    });
    return session.done.future;
  }

  void updateStatus(DesktopSession session, String value) {
    setState(() => session.status = value);
  }

  void stop([String? reason]) {
    final session = current;
    if (session == null) return;
    setState(() {
      current = null;
      expanded = false;
    });
    session.done.complete();
    if (reason != null && reason.isNotEmpty) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(SnackBar(content: Text(reason)));
    }
  }

  @override
  void dispose() {
    current?.done.complete();
    current = null;
    super.dispose();
  }

  Widget bar(DesktopSession session) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = [session.label, if (session.status.isNotEmpty) session.status].join(' · ');
    return Material(
      color: colors.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.only(left: 12, right: 5),
        child: Row(
          children: [
            Icon(Icons.screen_share_outlined, size: 18, color: colors.onSecondaryContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Tooltip(
                message: text,
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: colors.onSecondaryContainer),
                ),
              ),
            ),
            TextButton(onPressed: () => setState(() => expanded = !expanded), child: Text(expanded ? '收起' : '查看')),
            TextButton(
              onPressed: stop,
              child: Text('结束协助', style: TextStyle(color: colors.error)),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = current;
    return Overlay.wrap(
      child: Column(
        children: [
          session == null ? const SizedBox.shrink() : bar(session),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ExcludeFocus(excluding: expanded, child: widget.child),
                if (session != null)
                  Offstage(
                    key: ObjectKey(session),
                    offstage: !expanded,
                    child: ExcludeFocus(
                      excluding: !expanded,
                      child: TickerMode(
                        enabled: expanded,
                        child: ScaffoldMessenger(
                          child: Builder(builder: (context) => session.builder(context, session)),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
