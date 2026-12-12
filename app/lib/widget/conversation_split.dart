import 'dart:async';
import 'package:flutter/material.dart';
import 'package:localsend_app/provider/persistence_provider.dart';

class ConversationSplit extends StatefulWidget {
  final Widget devices;
  final Widget chat;
  final PersistenceService? preferences;
  const ConversationSplit({super.key, required this.devices, required this.chat, this.preferences});
  @override
  State<ConversationSplit> createState() => _ConversationSplitState();
}

class _ConversationSplitState extends State<ConversationSplit> {
  static const defaultFraction = 242 / (884 - 58);
  late double fraction = widget.preferences?.getConversationSplitFraction() ?? defaultFraction;
  double dragOrigin = 0;
  void saveFraction() {
    unawaited(widget.preferences?.setConversationSplitFraction(fraction));
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final maxWidth = (c.maxWidth - 310).clamp(210.0, 420.0);
      final width = (c.maxWidth * fraction).clamp(210.0, maxWidth);
      final desktop = Theme.of(context).platform == TargetPlatform.windows;
      final scale = desktop ? 1.0 : (width / 300).clamp(.70, 1.0);
      void resize(double delta) => setState(() => fraction = (width + delta).clamp(210.0, maxWidth) / c.maxWidth);
      return Row(
        children: [
          SizedBox(
            width: width,
            child: desktop
                ? ColoredBox(color: Theme.of(context).colorScheme.surfaceContainerLow, child: widget.devices)
                : FittedBox(
                    alignment: Alignment.topLeft,
                    fit: BoxFit.fill,
                    child: SizedBox(width: width / scale, height: c.maxHeight / scale, child: widget.devices),
                  ),
          ),
          Semantics(
            label: '联系人栏宽度',
            onIncrease: () {
              resize(16);
              saveFraction();
            },
            onDecrease: () {
              resize(-16);
              saveFraction();
            },
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (details) => dragOrigin = details.globalPosition.dx - width,
                onHorizontalDragUpdate: (details) => resize(details.globalPosition.dx - dragOrigin - width),
                onHorizontalDragEnd: (_) => saveFraction(),
                onDoubleTap: () {
                  setState(() => fraction = defaultFraction);
                  saveFraction();
                },
                child: const SizedBox(width: 8, child: VerticalDivider(width: 1, thickness: 1)),
              ),
            ),
          ),
          Expanded(child: widget.chat),
        ],
      );
    },
  );
}
