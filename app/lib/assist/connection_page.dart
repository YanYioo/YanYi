import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:localsend_app/assist/assist_page.dart';
import 'package:localsend_app/assist/desktop_assist.dart';
import 'package:localsend_app/assist/group_page.dart';
import 'package:localsend_app/assist/native_gamepad.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:refena_flutter/refena_flutter.dart';

class AssistConnectionChoice {
  final bool controlRemote, screen;
  final List<Device> devices;
  const AssistConnectionChoice(this.controlRemote, this.screen, this.devices);
}

Future<void> openAssistConnection(BuildContext context, {String? initialPeerKey, bool controlRemote = true}) async {
  if (DesktopAssistHost.busy(context, notify: true)) return;
  final choice = await Navigator.of(context).push<AssistConnectionChoice>(
    MaterialPageRoute(
      builder: (_) => AssistConnectionPage(initialPeerKey: initialPeerKey, controlRemote: controlRemote),
    ),
  );
  if (!context.mounted || choice == null) return;
  await startAssistChoice(context, choice);
}

Future<void> startAssistChoice(BuildContext context, AssistConnectionChoice choice) async {
  final group = choice.controlRemote && choice.devices.length > 1;
  final label = group ? '设备控制 · ${choice.devices.length} 台' : '远程协助 · ${choice.devices.single.alias}';
  await DesktopAssistHost.present(context, label, (routeContext, session) {
    if (group) return GroupAssistPage(devices: choice.devices, screen: choice.screen, desktop: session);
    final device = choice.devices.single;
    return AssistPage(
      desktop: session,
      peerIp: device.ip,
      peerPort: device.port,
      controlRemote: choice.controlRemote,
      shareScreen: choice.screen,
      sendRequest: (link) => sendAssistInvitation(routeContext, device, link, screen: choice.screen, controlRemote: choice.controlRemote),
    );
  });
}

/// GKME-style connection settings, backed by YanYi's authenticated online peers.
/// Selecting a device never starts a session until the user presses Connect.
class AssistConnectionPage extends StatefulWidget {
  final String? initialPeerKey;
  final bool controlRemote;
  final bool embedded;
  const AssistConnectionPage({super.key, this.initialPeerKey, this.controlRemote = true, this.embedded = false});
  @override
  State<AssistConnectionPage> createState() => _ConnectionState();
}

class _ConnectionState extends State<AssistConnectionPage> {
  late bool controlRemote = widget.controlRemote;
  bool screen = true;
  final devicePages = PageController();
  int devicePage = 0;
  @override
  void dispose() {
    devicePages.dispose();
    super.dispose();
  }

  final chosen = <String>{};
  List<MapEntry<String, Map<String, dynamic>>> get online => mailHelper.nativeAddresses.entries
      .where((e) => mailHelper.onlineNativeKeys.contains(e.key) && e.value['https'] == true && e.value['ip'] != null)
      .toList();

  @override
  void initState() {
    super.initState();
    if (widget.initialPeerKey != null) chosen.add(widget.initialPeerKey!);
    if (chosen.isEmpty && online.length == 1) chosen.add(online.single.key);
  }

  void chooseRole(bool next) => setState(() {
    controlRemote = next;
    if (!next && chosen.length > 1) {
      final first = chosen.first;
      chosen
        ..clear()
        ..add(first);
    }
  });

  void connect() {
    final selected = online.where((e) => chosen.contains(e.key)).toList();
    if (selected.isEmpty) return;
    final devices = selected.map((e) {
      final d = DeviceMapper.fromJson({...e.value, 'channels': []});
      return d.copyWith(
        channels: [HttpChannel(host: d.ip!, port: d.port, https: true)],
      );
    }).toList();
    final choice = AssistConnectionChoice(controlRemote, screen, devices);
    if (widget.embedded) {
      unawaited(startAssistChoice(context, choice));
    } else {
      Navigator.of(context).pop(choice);
    }
  }

  Widget card(String title, List<Widget> children) => Container(
    padding: EdgeInsets.all(Platform.isWindows ? 12 : 16),
    decoration: BoxDecoration(color: const Color(0xff292929), borderRadius: BorderRadius.circular(10)),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: 12),
        ...children,
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Theme(
    data: ThemeData.dark(useMaterial3: true).copyWith(
      visualDensity: Platform.isWindows ? VisualDensity.compact : VisualDensity.standard,
      scaffoldBackgroundColor: Theme.of(context).isOled ? Colors.black : const Color(0xff1d1d1d),
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff849388), brightness: Brightness.dark),
    ),
    child: Builder(
      builder: (context) => Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !Platform.isAndroid && !widget.embedded,
          toolbarHeight: Platform.isWindows ? 48 : null,
          title: const Text('远程协助'),
          actions: [if (Platform.isAndroid || Platform.isWindows) const NativeGamepadButton()],
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        ),
        body: SafeArea(
          bottom: !widget.embedded,
          child: ValueListenableBuilder<int>(
            valueListenable: mailRevision,
            builder: (context, _, child) {
              final peers = online;
              final count = peers.where((e) => chosen.contains(e.key)).length;
              final settings = card('连接设置', [
                const Text('连接方式', style: TextStyle(color: Colors.white70)),
                const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.lan_outlined), title: Text('局域网直连')),
                const Divider(),
                const Text('协助方向', style: TextStyle(color: Colors.white70)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(label: const Text('控制对方'), selected: controlRemote, onSelected: (_) => chooseRole(true)),
                    ChoiceChip(label: const Text('受对方控制'), selected: !controlRemote, onSelected: (_) => chooseRole(false)),
                  ],
                ),
                const SizedBox(height: 12),
                Text(controlRemote ? '对方同意后显示画面，右侧可打开 GKME' : '同意后共享本机；连接状态与停止按钮保留在言易', style: const TextStyle(color: Colors.white60, fontSize: 13)),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('共享屏幕画面'),
                  subtitle: Text(screen ? '看屏并操作' : '仅操作，不传屏'),
                  value: screen,
                  onChanged: (v) => setState(() => screen = v),
                ),
              ]);
              final devices = card(Platform.isAndroid ? '所有设备' : '言易在线设备', [
                if (peers.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Text('等待设备上线\n请在另一台设备打开言易', style: TextStyle(color: Colors.white60, height: 1.8)),
                  ),
                for (final entry in peers)
                  CheckboxListTile(
                    key: ValueKey(entry.key),
                    contentPadding: Platform.isAndroid ? const EdgeInsets.symmetric(horizontal: 10, vertical: 6) : EdgeInsets.zero,
                    secondary: Platform.isAndroid ? const Icon(Icons.devices_outlined, color: Colors.tealAccent) : null,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    tileColor: Platform.isAndroid && chosen.contains(entry.key) ? const Color(0xff203d39) : null,
                    title: Text(mailHelper.peers[entry.key]?.name ?? entry.key),
                    subtitle: Text(Platform.isAndroid ? '在线 · ${entry.value['ip']}' : entry.value['ip'].toString()),
                    value: chosen.contains(entry.key),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        if (!controlRemote) chosen.clear();
                        chosen.add(entry.key);
                      } else {
                        chosen.remove(entry.key);
                      }
                    }),
                  ),
                if (Platform.isAndroid)
                  for (final entry in mailHelper.nativeAddresses.entries.where((e) => !peers.any((p) => p.key == e.key)))
                    ListTile(
                      enabled: false,
                      leading: const Icon(Icons.devices_outlined),
                      title: Text(mailHelper.peers[entry.key]?.name ?? entry.key),
                      subtitle: const Text('离线'),
                    ),
                TextButton.icon(
                  onPressed: () => context.ref.redux(nearbyDevicesProvider).dispatch(StartMulticastScan()),
                  icon: const Icon(Icons.refresh),
                  label: const Text('刷新设备'),
                ),
              ]);
              return LayoutBuilder(
                builder: (context, size) => Column(
                  children: [
                    Expanded(
                      child: Platform.isAndroid
                          ? Row(
                              children: [
                                SizedBox(
                                  width: 72,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onVerticalDragEnd: (e) {
                                      final speed = e.primaryVelocity ?? 0;
                                      if (speed.abs() > 40) {
                                        unawaited(
                                          devicePages.animateToPage(
                                            speed < 0 ? 1 : 0,
                                            duration: const Duration(milliseconds: 220),
                                            curve: Curves.easeOut,
                                          ),
                                        );
                                      }
                                    },
                                    child: Column(
                                      children: [
                                        for (var i = 0; i < 2; i++)
                                          TextButton(
                                            onPressed: () =>
                                                devicePages.animateToPage(i, duration: const Duration(milliseconds: 220), curve: Curves.easeOut),
                                            child: Column(
                                              children: [
                                                Icon(i == 0 ? Icons.devices : Icons.tune, color: i == devicePage ? Colors.tealAccent : Colors.grey),
                                                Text(i == 0 ? '设备' : '设置'),
                                              ],
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                                const VerticalDivider(width: 1),
                                Expanded(
                                  child: PageView(
                                    controller: devicePages,
                                    scrollDirection: Axis.vertical,
                                    onPageChanged: (i) => setState(() => devicePage = i),
                                    children: [
                                      for (final page in [devices, settings])
                                        ListView(padding: const EdgeInsets.fromLTRB(8, 6, 8, 4), children: [page]),
                                    ],
                                  ),
                                ),
                              ],
                            )
                          : SingleChildScrollView(
                              padding: EdgeInsets.all(Platform.isWindows ? 10 : 16),
                              child: size.maxWidth >= 700
                                  ? Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Expanded(child: settings),
                                        SizedBox(width: Platform.isWindows ? 10 : 16),
                                        Expanded(child: devices),
                                      ],
                                    )
                                  : Column(children: [settings, const SizedBox(height: 16), devices]),
                            ),
                    ),
                    Padding(
                      padding: Platform.isAndroid
                          ? const EdgeInsets.fromLTRB(12, 2, 12, 2)
                          : Platform.isWindows
                          ? const EdgeInsets.fromLTRB(12, 4, 12, 10)
                          : const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(count == 0 ? '请选择在线设备' : '已选择 $count 台 · 对方同意后连接', style: const TextStyle(color: Colors.white70)),
                          ),
                          FilledButton.icon(onPressed: count > 0 ? connect : null, icon: const Icon(Icons.link), label: const Text('连接')),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
}
