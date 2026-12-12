import 'dart:async';
import 'package:flutter/material.dart';
import 'package:localsend_app/assist/assist_page.dart';
import 'package:localsend_app/assist/desktop_assist.dart';
import 'package:localsend_app/assist/invitation_sender.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:refena_flutter/refena_flutter.dart';

Future<void> sendAssistInvitation(BuildContext context, Device device, String link, {required bool screen, bool controlRemote = true}) =>
    deliverAssistInvitation(context.ref, device, link, screen: screen, controlRemote: controlRemote);

void routeGroupInput(Iterable<AssistState?> sessions, String msg) {
  for (final s in sessions) {
    if (s == null || !s.accepted || !s.controlling) continue;
    if (!msg.startsWith('gesture ') && !s.nativeInput) continue;
    if (msg.startsWith('text ') && !s.unicodeText) continue;
    s.sendDirectInput(msg);
  }
}

class GroupAssistPage extends StatefulWidget {
  final List<Device> devices;
  final bool screen;
  final DesktopSession? desktop;
  const GroupAssistPage({super.key, required this.devices, required this.screen, this.desktop});
  @override
  State<GroupAssistPage> createState() => _GroupAssistState();
}

class _GroupAssistState extends State<GroupAssistPage> {
  late final keys = [for (final _ in widget.devices) GlobalKey<AssistState>()];
  int selected = 0;
  late bool group = widget.devices.length > 1;

  void releaseInputs() {
    for (final key in keys) {
      final s = key.currentState;
      unawaited(s?.editor?.close());
      if (s != null && s.accepted && s.nativeInput) s.sendDirectInput('release-input');
    }
  }

  void send(String msg) {
    final targets = group ? keys : [keys[selected]];
    routeGroupInput(targets.map((key) => key.currentState), msg);
  }

  Future<void> invite(Device device, String link) => sendAssistInvitation(context, device, link, screen: widget.screen);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('设备控制')),
    body: Column(
      children: [
        if (widget.devices.length > 1)
          SwitchListTile(
            title: Text(group ? '同步群控' : '单台控制'),
            subtitle: Text(group ? '输入发给所有已同意的设备' : '输入仅发给当前设备'),
            value: group,
            onChanged: (v) {
              releaseInputs();
              setState(() => group = v);
            },
          ),
        if (widget.devices.length > 1)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < widget.devices.length; i++)
                  Padding(
                    padding: const EdgeInsets.all(4),
                    child: ChoiceChip(
                      label: Text(widget.devices[i].alias),
                      selected: selected == i,
                      onSelected: (_) {
                        releaseInputs();
                        setState(() => selected = i);
                      },
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: IndexedStack(
            index: selected,
            children: [
              for (var i = 0; i < widget.devices.length; i++)
                AssistPage(
                  key: keys[i],
                  desktop: widget.desktop,
                  peerIp: widget.devices[i].ip,
                  peerPort: widget.devices[i].port,
                  shareScreen: widget.screen,
                  controlRemote: true,
                  routeInput: send,
                  sendRequest: (link) => invite(widget.devices[i], link),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}
