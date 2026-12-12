import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart' show FilePicker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/assist/assist_page.dart';
import 'package:localsend_app/assist/connection_page.dart';
import 'package:localsend_app/assist/desktop_assist.dart';
import 'package:localsend_app/assist/host.dart';
import 'package:localsend_app/assist/invitation.dart';
import 'package:localsend_app/assist/trusted_devices.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/web_helper/chat_attachment.dart';
import 'package:localsend_app/web_helper/chat_drop.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_app/web_helper/message_retry.dart';
import 'package:localsend_app/web_helper/service.dart';
import 'package:localsend_app/web_helper/share_recipient.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:localsend_isolates/rust/api/model.dart' as rust;
import 'package:localsend_isolates/util/rust.dart';
import 'package:refena_flutter/refena_flutter.dart';

final _nativeBusy = <String>{};
final _deferredUntilOffline = <String>{};
final _nativeOnline = mailHelper.onlineNativeKeys;
bool _probing = false;
List<Device> _discovered = [];

Timer? _worker;
Future<bool> _isReachable(Ref ref, Device target) async {
  if (target.ip == null) return false;
  final local = ref.read(deviceFullInfoProvider);
  if (local.port <= 0) return false;
  try {
    final result = await ref
        .read(httpProvider)
        .pinnedTo(target.fingerprint)
        .register(
          protocol: target.https ? rust.ProtocolType.https : rust.ProtocolType.http,
          ip: target.ip!,
          port: target.port,
          payload: rust.RegisterDto(
            alias: local.alias,
            version: local.version,
            deviceModel: local.deviceModel,
            deviceType: local.deviceType.toRust(),
            token: local.fingerprint,
            port: local.port,
            protocol: local.https ? rust.ProtocolType.https : rust.ProtocolType.http,
            hasWebInterface: local.download,
          ),
        )
        .timeout(const Duration(seconds: 5));
    return result.body.token == target.fingerprint;
  } catch (_) {
    return false;
  }
}

Future<bool> refreshNativePeer(Ref ref, String key) async {
  final saved = mailHelper.nativeAddresses[key];
  if (saved == null) return false;
  final found = await _refreshPeer(ref, MapEntry(key, saved));
  mailRevision.value++;
  return found;
}

Future<bool> _refreshPeer(Ref ref, MapEntry<String, Map<String, dynamic>> e, {BrowserItem? retryItem}) async {
  if (e.value['ip'] == null) return false;
  final saved = DeviceMapper.fromJson({...e.value, 'channels': []});
  final names = <String>{saved.alias, ...List<String>.from(e.value['aliases'] ?? [])};
  final candidates = [
    for (final d in _discovered.where((d) => d.fingerprint == saved.fingerprint && d.ip != null)) endpoint(d.toJson()),
    endpoint(e.value),
    ...List<Map<String, dynamic>>.from(e.value['routes'] ?? []),
    for (final d in _discovered.where((d) => d.ip != null && names.contains(d.alias) && d.deviceModel == saved.deviceModel && d.https))
      endpoint(d.toJson()),
  ];
  Device? device;
  final tried = <String>{};
  for (final r in candidates) {
    if (!tried.add('${r['ip']}:${r['port']}:${r['https']}') || (saved.https && r['https'] != true)) continue;
    final candidate = saved.copyWith(
      ip: r['ip'],
      port: r['port'],
      https: r['https'],
      channels: [HttpChannel(host: r['ip'], port: r['port'], https: r['https'])],
    );
    if (await _isReachable(ref, candidate)) {
      device = candidate;
      break;
    }
  }
  final peer = mailHelper.peers[e.key]!;
  if (device == null) {
    _nativeOnline.remove(e.key);
    _deferredUntilOffline.remove(e.key);
    return false;
  }
  if (identical(mailHelper.nativeAddresses[e.key], e.value) && (device.ip != saved.ip || device.port != saved.port || device.https != saved.https)) {
    if (rememberDevice(device)) mailHelper.persist();
  }
  _nativeOnline.add(e.key);
  if (retryItem != null) {
    await _deliverNative(ref, device, e.key, peer, retryItem: retryItem);
  } else if (!_deferredUntilOffline.contains(e.key) && peer.items.any((i) => !i.fromBrowser && !i.delivered) && _nativeBusy.add(e.key)) {
    unawaited(_deliverNative(ref, device, e.key, peer));
  }
  return true;
}

Future<void> _checkDevices(Ref ref) async {
  if (_probing || mailHelper.store == null) return;
  _probing = true;
  try {
    final entries = mailHelper.nativeAddresses.entries.toList();
    for (var offset = 0; offset < entries.length; offset += 6) {
      await Future.wait(
        entries.skip(offset).take(6).map((e) async {
          await _refreshPeer(ref, e);
        }),
      );
    }
  } finally {
    _probing = false;
    mailRevision.value++;
  }
}

Future<void> _deliverNative(Ref ref, Device device, String key, BrowserPeer peer, {BrowserItem? retryItem}) async {
  try {
    for (final item in peer.items.where((i) => !i.fromBrowser && !i.delivered && (retryItem == null || identical(i, retryItem))).toList()) {
      if (item.delivered) continue;
      final bytes = item.path == null ? utf8.encode(item.name) : null;
      final file = CrossFile(
        name: bytes == null ? item.name : '消息-${item.id.substring(0, 8)}.txt',
        fileType: FileType.other,
        size: bytes?.length ?? await File(item.path!).length(),
        path: item.path,
        bytes: bytes,
        asset: null,
        thumbnail: null,
        lastModified: null,
        lastAccessed: null,
      );
      final sender = ref.notifier(sendProvider);
      final sid = 'offline-${item.id}';
      try {
        await sender.startSession(
          target: device,
          files: [file],
          background: true,
          queueSessionId: sid,
          onDelivered: () => mailHelper.acknowledge(item),
        );
        if (!item.delivered) {
          final status = ref.read(sendProvider)[sid]?.status;
          if (status == SessionStatus.declined ||
              status == SessionStatus.canceledByReceiver ||
              status == SessionStatus.canceledBySender ||
              status == SessionStatus.tooManyAttempts) {
            _deferredUntilOffline.add(key);
          }
          break;
        }
      } finally {
        if (ref.read(sendProvider).containsKey(sid)) sender.closeSession(sid);
      }
    }
  } catch (e) {
    debugPrint('Offline delivery deferred: $e');
  } finally {
    if (retryItem == null) _nativeBusy.remove(key);
    mailRevision.value++;
  }
}

enum PhoneList { chats, contacts, group }

class BrowserPanel extends StatefulWidget {
  final PhoneList? phoneList;
  final BrowserPeer? selected;
  final Future<void> Function()? onRefresh;
  final List<String> ips;
  final Map<String, String> modelsByIp;
  final void Function(BrowserPeer) open;
  final Iterable<Device> devices;
  const BrowserPanel(this.ips, this.modelsByIp, this.devices, this.open, {this.phoneList, this.onRefresh, this.selected, super.key});
  @override
  State<BrowserPanel> createState() => _BrowserPanelState();
}

class _BrowserPanelState extends State<BrowserPanel> {
  Timer? _timer;
  String? error;
  String query = '';
  @override
  void initState() {
    super.initState();
    unawaited(_start());
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _start() async {
    try {
      await startMail();
      if (!mounted) return;
      _remember();
      final ref = context.ref;
      _worker ??= Timer.periodic(const Duration(seconds: 10), (_) => unawaited(_checkDevices(ref)));
      unawaited(_checkDevices(ref));
      setState(() => error = null);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  void _remember() {
    if (mailHelper.port == null) return;
    var dirty = false;
    final previous = _discovered;
    _discovered = widget.devices.where((d) => d.ip != null && d.fingerprint.isNotEmpty).toList();
    networkName?.preferred = widget.ips;
    for (final d in _discovered) {
      if (previous.any(
        (p) =>
            p.fingerprint == d.fingerprint &&
            p.ip == d.ip &&
            p.port == d.port &&
            p.https == d.https &&
            p.alias == d.alias &&
            p.deviceModel == d.deviceModel,
      )) {
        continue;
      }
      if (rememberDevice(d)) dirty = true;
    }
    if (dirty) {
      mailHelper.persist();
      mailRevision.value++;
    }
  }

  @override
  void didUpdateWidget(covariant BrowserPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final networkChanged = widget.ips.isNotEmpty && widget.ips.join('|') != oldWidget.ips.join('|');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _remember();
      if (networkChanged) {
        context.ref.redux(nearbyDevicesProvider).dispatch(StartMulticastScan());
        unawaited(networkName?.refresh());
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Widget chatEntry(BrowserPeer peer, Widget tile) => ChatAttachmentMenu(
    deleteLabel: identical(peer, mailHelper.group) ? '清空群聊记录' : '删除会话',
    onDelete: () => mailHelper.deleteHistory(peer),
    child: tile,
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: mailRevision,
    builder: (context, _, child) {
      mailHelper.modelsByIp = widget.modelsByIp;
      if (widget.phoneList case final mode?) {
        if (mode == PhoneList.group) return Conversation(mailHelper.group);
        final contacts = mode == PhoneList.contacts;
        final latest = contacts ? null : mailHelper.groupLines().lastOrNull;
        final rows = mailHelper.peers.entries
            .where((e) => contacts ? e.value.name.toLowerCase().contains(query.toLowerCase()) : e.value.visibleItems.isNotEmpty)
            .toList();
        rows.sort(
          (a, b) =>
              contacts ? a.value.name.compareTo(b.value.name) : (b.value.visibleItems.last.time ?? 0).compareTo(a.value.visibleItems.last.time ?? 0),
        );
        final refresh = widget.onRefresh;
        final list = CustomScrollView(
          physics: refresh == null ? null : const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (!contacts)
              SliverToBoxAdapter(
                child: chatEntry(
                  mailHelper.group,
                  ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.groups)),
                    title: Text(mailHelper.group.name),
                    subtitle: Text(
                      latest == null ? '向局域网内的在线设备群发' : '${latest.author}：${latest.item.path == null ? '' : '[文件] '}${latest.item.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => widget.open(mailHelper.group),
                  ),
                ),
              ),
            if (error != null)
              SliverToBoxAdapter(
                child: TextButton(onPressed: _start, child: const Text('连接服务启动失败，点此重试')),
              ),
            if (rows.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                  child: Text(
                    contacts
                        ? (query.isEmpty ? '等待设备连接' : '没有找到联系人')
                        : refresh != null
                        ? '下拉扫描设备，在通讯录中选择联系人开始会话'
                        : '暂无消息，可在通讯录中选择联系人开始会话',
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            else
              SliverList.separated(
                itemCount: rows.length,
                separatorBuilder: (_, _) => const Divider(height: 1, indent: 72),
                itemBuilder: (context, i) {
                  final entry = rows[i];
                  final p = entry.value;
                  final native = entry.key.startsWith('native:');
                  final online = native ? _nativeOnline.contains(entry.key) : p.online;
                  final item = p.visibleItems.lastOrNull;
                  final tile = ListTile(
                    leading: CircleAvatar(child: Icon(native ? Icons.devices : Icons.computer)),
                    title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      contacts ? (online ? '在线' : '离线') : (item?.path == null ? item!.name : '[文件] ${item!.name}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: !contacts && item?.time != null
                        ? Text(TimeOfDay.fromDateTime(DateTime.fromMillisecondsSinceEpoch(item!.time!)).format(context))
                        : null,
                    onTap: () => widget.open(p),
                  );
                  return contacts ? tile : chatEntry(p, tile);
                },
              ),
            if (!contacts && refresh != null) SliverToBoxAdapter(child: BrowserAccess(widget.ips)),
          ],
        );
        return Column(
          children: [
            if (contacts)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  onChanged: (v) => setState(() => query = v.trim()),
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '搜索联系人'),
                ),
              ),
            Expanded(
              child: refresh == null
                  ? list
                  : RefreshIndicator(
                      onRefresh: () async {
                        final ref = context.ref;
                        await refresh();
                        if (mounted) unawaited(_checkDevices(ref));
                      },
                      child: list,
                    ),
            ),
          ],
        );
      }
      if (Theme.of(context).platform == TargetPlatform.windows) {
        final colors = Theme.of(context).colorScheme;
        Widget contact(BrowserPeer peer, IconData icon, String name, {bool? online}) {
          final selected = identical(peer, widget.selected);
          final count = peer.items.where((item) => !item.fromBrowser && !item.delivered).length;
          return chatEntry(
            peer,
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Material(
                color: selected ? colors.primaryContainer : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                child: ListTile(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  leading: Icon(icon, size: 20, color: selected ? colors.onPrimaryContainer : colors.onSurfaceVariant),
                  title: Tooltip(
                    message: name,
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                        color: selected ? colors.onPrimaryContainer : colors.onSurface,
                      ),
                    ),
                  ),
                  subtitle: online == null
                      ? null
                      : Row(
                          children: [
                            Icon(Icons.circle, size: 7, color: online ? const Color(0xff239967) : colors.outline),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                [online ? '在线' : '离线', if (count > 0) '待投递 $count'].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                  onTap: () => widget.open(peer),
                ),
              ),
            ),
          );
        }

        return Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
          child: Column(
            children: [
              contact(mailHelper.group, Icons.groups_outlined, '局域网群聊'),
              if (error != null) TextButton(onPressed: _start, child: const Text('连接服务启动失败，点此重试')),
              for (final key in mailHelper.nativeAddresses.keys)
                if (mailHelper.peers[key] case final peer?)
                  if (peer.listed) contact(peer, Icons.devices_outlined, peer.model, online: _nativeOnline.contains(key)),
              for (final entry in mailHelper.peers.entries)
                if (!entry.key.startsWith('native:') && entry.value.listed)
                  contact(entry.value, Icons.computer, entry.value.name, online: entry.value.online),
              const Divider(height: 12, indent: 4, endIndent: 4),
            ],
          ),
        );
      }
      return Card(
        margin: const EdgeInsets.all(12),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              chatEntry(
                mailHelper.group,
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.groups),
                  title: const Text('局域网群聊'),
                  onTap: () => widget.open(mailHelper.group),
                ),
              ),
              if (error != null) TextButton(onPressed: _start, child: const Text('连接服务启动失败，点此重试')),
              if (mailHelper.peers.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('等待设备连接')),
              if (mailHelper.nativeAddresses.isNotEmpty) ...[
                for (final key in mailHelper.nativeAddresses.keys.where((k) => mailHelper.peers[k]!.listed))
                  chatEntry(
                    mailHelper.peers[key]!,
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.devices),
                      title: Text(mailHelper.peers[key]!.model),
                      subtitle: Text(
                        '${_nativeOnline.contains(key) ? "在线" : "离线"} · 待投递 ${mailHelper.peers[key]!.items.where((i) => !i.fromBrowser && !i.delivered).length}',
                      ),
                      onTap: () => widget.open(mailHelper.peers[key]!),
                    ),
                  ),
              ],
              for (final peer in mailHelper.peers.entries.where((e) => !e.key.startsWith('native:') && e.value.listed).map((e) => e.value))
                chatEntry(
                  peer,
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.computer),
                    title: Text(peer.name),
                    subtitle: Text(peer.online ? '在线' : '离线'),
                    onTap: () => widget.open(peer),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

Future<void> acceptTrustedAssist(BuildContext context, BrowserPeer sender, BrowserItem item) async {
  if (!Platform.isWindows || AttendedHost.desktopBusy || !item.fromBrowser || item.path != null) return;
  final parts = item.name.split(' ');
  if (parts.length != 3 || parts[0] != '言易远程协助/1' || !{'screen', 'blind'}.contains(parts[1])) return;
  try {
    final invite = parseAssistInvite(parts.last);
    final pin = invite.pathSegments.first;
    final key = mailHelper.peers.keys.where((key) => key.toLowerCase() == 'native:$pin').firstOrNull;
    if (key == null) return;
    final screen = parts[1] == 'screen';
    if (!identical(mailHelper.peers[key], sender) ||
        !sender.items.contains(item) ||
        DateTime.now().millisecondsSinceEpoch - (item.time ?? 0) >= 120000 ||
        !await AssistTrust.allows(pin, screen) ||
        !context.mounted ||
        DesktopAssistHost.busy(context) ||
        _openingTrusted ||
        AttendedHost.desktopBusy) {
      return;
    }
    _openingTrusted = true;
    try {
      await DesktopAssistHost.present(
        context,
        '远程协助 · ${sender.name}',
        (_, session) => AssistPage(
          desktop: session,
          requestInvite: parts.last,
          peerIp: mailHelper.nativeAddresses[key]?['ip'] as String?,
          shareScreen: screen,
          controlRemote: false,
          trustedRequest: true,
        ),
      );
    } finally {
      _openingTrusted = false;
    }
  } on FormatException {
    return;
  }
}

bool _openingTrusted = false;

class Conversation extends StatefulWidget {
  final BrowserPeer peer;
  const Conversation(this.peer, {super.key});
  @override
  State<Conversation> createState() => _ConversationState();
}

class _ConversationState extends State<Conversation> {
  final input = TextEditingController();
  final handledInvitations = <String>{};
  static const requestPrefix = '言易远程协助/1 ';

  Future<void> requestAssist() async {
    final entry = mailHelper.peers.entries.where((e) => identical(e.value, widget.peer)).firstOrNull;
    await openAssistConnection(context, initialPeerKey: entry?.key);
  }

  Widget requestCard(BrowserItem item) {
    final fields = item.name.substring(requestPrefix.length).split(' ');
    if (fields.length != 2 || !{'screen', 'blind', 'offer-screen', 'offer-blind'}.contains(fields.first)) return const Text('无效的协助请求');
    String? chatIp;
    final String entryName;
    try {
      final uri = parseAssistInvite(fields.last);
      final entry = mailHelper.peers.entries.where((e) => e.key.toLowerCase() == 'native:${uri.pathSegments.first}').firstOrNull;
      final sender = entry?.value;
      if (sender == null || !sender.items.contains(item) || (!identical(widget.peer, mailHelper.group) && !identical(widget.peer, sender))) {
        return const Text('无法验证协助请求的来源');
      }
      entryName = sender.name;
      chatIp = mailHelper.nativeAddresses[entry!.key]?['ip'] as String?;
    } on FormatException {
      return const Text('无效的协助请求');
    }
    final controlRemote = fields.first.startsWith('offer-');
    final screen = fields.first.endsWith('screen');
    final expired = DateTime.now().millisecondsSinceEpoch - (item.time ?? 0) >= 120000;
    final handled = handledInvitations.contains(fields.last);
    return TextButton.icon(
      icon: const Icon(Icons.screen_share_outlined),
      label: Text(
        handled
            ? '已确认协助'
            : expired
            ? '协助请求已过期'
            : controlRemote
            ? '同意协助对方'
            : (screen ? '同意对方看屏并操作' : '同意对方仅操作'),
      ),
      onPressed: expired || handled
          ? null
          : () async {
              if (DesktopAssistHost.busy(context, notify: true)) return;
              bool remember = false;
              if (Platform.isWindows && !controlRemote && await AssistTrust.persistent()) {
                if (!mounted) return;
                final consent = await showDialog<bool>(
                  context: context,
                  builder: (dialog) => AlertDialog(
                    title: Text('允许 $entryName 连接'),
                    content: Text(screen ? '此设备将能查看并操作本机屏幕。' : '此设备将能操作本机。'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
                      TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('仅本次')),
                      FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('同意并记住设备')),
                    ],
                  ),
                );
                if (consent == null) return;
                remember = consent;
              }
              if (!mounted || DesktopAssistHost.busy(context, notify: true) || !handledInvitations.add(fields.last)) return;
              setState(() {});
              await DesktopAssistHost.present(
                context,
                '远程协助 · $entryName',
                (_, session) => AssistPage(
                  desktop: session,
                  rememberDevice: remember,
                  requestInvite: fields.last,
                  shareScreen: screen,
                  peerIp: chatIp,
                  controlRemote: controlRemote,
                ),
              );
            },
    );
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    try {
      final result = await FilePicker.pickFiles(allowMultiple: true);
      if (result == null) return;
      for (final file in result.files) {
        if (file.path == null || !await File(file.path!).exists()) throw const FileSystemException('无法读取文件');
        await mailHelper.queueFile(widget.peer, file.name, file.path!);
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('文件选择失败：$e')));
    } finally {
      mailRevision.value++;
    }
  }

  void send() {
    final value = input.text.trim();
    if (value.isEmpty) return;
    try {
      mailHelper.append(widget.peer, BrowserItem(value, null, false));
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存待发送消息失败：$e')));
      return;
    }
    input.clear();
    mailRevision.value++;
  }

  Future<void> retryMessage(BrowserItem message) async {
    final targets = pendingRetries(mailHelper, widget.peer, message);
    var busy = false;
    try {
      for (final target in targets) {
        if (target.value.delivered) continue;
        final saved = mailHelper.nativeAddresses[target.key];
        if (saved == null) continue; // Web recipients pull the existing queue when they reconnect.
        if (!_nativeBusy.add(target.key)) {
          busy = true;
          continue;
        }
        try {
          _deferredUntilOffline.remove(target.key);
          await _refreshPeer(context.ref, MapEntry(target.key, saved), retryItem: target.value);
        } finally {
          _nativeBusy.remove(target.key);
          mailRevision.value++;
        }
      }
      if (!mounted) return;
      final remaining = pendingRetries(mailHelper, widget.peer, message);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            remaining.isEmpty
                ? '已送达'
                : busy
                ? '正在发送，请稍候'
                : '尚未送达，已保留消息；对方上线后会继续投递',
          ),
        ),
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('重发失败，消息已保留，可再次重试')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final desktop = theme.platform == TargetPlatform.windows;
    final colors = theme.colorScheme;
    final group = identical(widget.peer, mailHelper.group);
    final scale = MediaQuery.textScalerOf(context);
    return ChatDropArea(
      peer: widget.peer,
      onQueued: (peer) {
        if (!mounted) return;
        final entry = mailHelper.peers.entries.where((e) => identical(e.value, peer) && e.key.startsWith('native:')).firstOrNull;
        if (entry != null) unawaited(refreshNativePeer(context.ref, entry.key));
      },
      child: Scaffold(
        backgroundColor: Platform.isAndroid && !theme.isOled ? colors.surfaceContainerLow : null,
        appBar: AppBar(
          toolbarHeight: desktop
              ? (group ? 14 + scale.scale(29) * 1.45 : 44 + (scale.scale(16) - 16).clamp(0, 32))
              : group
              ? (16 + scale.scale(31) * 1.4).clamp(56, 160).toDouble()
              : null,
          shape: desktop ? Border(bottom: BorderSide(color: colors.outlineVariant.withValues(alpha: .65))) : null,
          actions: [TextButton.icon(onPressed: requestAssist, icon: const Icon(Icons.screen_share_outlined), label: const Text('协助'))],
          title: group
              ? ValueListenableBuilder<int>(
                  valueListenable: mailRevision,
                  builder: (context, _, child) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.peer.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      Text(
                        '群发给当前在线的 ${mailHelper.groupMembers.length} 台设备',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ],
                  ),
                )
              : Text(widget.peer.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: ValueListenableBuilder<int>(
                  valueListenable: mailRevision,
                  builder: (context, _, child) {
                    final lines = identical(widget.peer, mailHelper.group) ? mailHelper.groupLines() : null;
                    final messages = lines == null ? widget.peer.visibleItems.toList() : null;
                    final length = lines?.length ?? messages!.length;
                    if (length == 0 && lines != null) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            '局域网收发的文字和文件会显示在这里',
                            textAlign: TextAlign.center,
                            style: desktop ? theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant) : null,
                          ),
                        ),
                      );
                    }
                    final mobile = Theme.of(context).platform == TargetPlatform.android;
                    final list = ListView.builder(
                      shrinkWrap: mobile,
                      padding: desktop ? const EdgeInsets.symmetric(horizontal: 10, vertical: 6) : null,
                      reverse: true,
                      itemCount: length,
                      itemBuilder: (context, i) {
                        final line = lines?[length - 1 - i];
                        final item = line?.item ?? messages![length - 1 - i];
                        final date = item.time == null ? null : DateTime.fromMillisecondsSinceEpoch(item.time!);
                        final timestamp = date == null
                            ? ''
                            : [
                                if (!desktop || !DateUtils.isSameDay(date, DateTime.now())) MaterialLocalizations.of(context).formatShortDate(date),
                                TimeOfDay.fromDateTime(date).format(context),
                              ].join(' ');
                        final receipt = item.fromBrowser
                            ? ''
                            : line != null && item.groupId != null
                            ? '已接收 ${line.received}/${line.recipients}'
                            : item.delivered
                            ? '已接收'
                            : '待投递';
                        final meta = [if (line != null) line.author, if (timestamp.isNotEmpty) timestamp, if (receipt.isNotEmpty) receipt];
                        final bubble = item.fromBrowser ? colors.surfaceContainer : colors.primaryContainer;
                        final ink = item.fromBrowser ? colors.onSurface : colors.onPrimaryContainer;
                        return Align(
                          alignment: item.fromBrowser ? Alignment.centerLeft : Alignment.centerRight,
                          child: ChatAttachmentMenu(
                            path: item.path,
                            allowFileDeletion: Platform.isWindows || (Platform.isAndroid && item.fromBrowser),
                            onForward: () => forwardChatMessage(Navigator.of(context), item),
                            copyText: item.path == null ? item.name : null,
                            onDelete: () => mailHelper.deleteHistory(widget.peer, message: item),
                            child: Card(
                              elevation: desktop || Platform.isAndroid ? 0 : null,
                              margin: desktop ? const EdgeInsets.symmetric(vertical: 3, horizontal: 2) : null,
                              color: desktop
                                  ? bubble
                                  : Platform.isAndroid
                                  ? item.fromBrowser
                                        ? (theme.isOled ? colors.surfaceContainer : colors.surface)
                                        : Theme.of(context).brightness == Brightness.dark
                                        ? const Color(0xff285536)
                                        : const Color(0xffb5ed91)
                                  : null,
                              shape: desktop
                                  ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))
                                  : Platform.isAndroid
                                  ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))
                                  : null,
                              child: Padding(
                                padding: desktop ? const EdgeInsets.symmetric(horizontal: 12, vertical: 7) : const EdgeInsets.all(12),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: desktop
                                      ? (item.fromBrowser ? CrossAxisAlignment.start : CrossAxisAlignment.end)
                                      : CrossAxisAlignment.center,
                                  children: [
                                    if (!desktop) ...[
                                      if (line != null) Text(line.author, style: theme.textTheme.labelMedium),
                                      if (timestamp.isNotEmpty) Text(timestamp, style: theme.textTheme.labelSmall),
                                      if (receipt.isNotEmpty) Text(receipt, style: theme.textTheme.labelSmall),
                                    ],
                                    if (!item.fromBrowser &&
                                        (line != null && item.groupId != null ? line.received < line.recipients : !item.delivered))
                                      MessageRetryButton(key: ValueKey('retry-${item.groupId ?? item.id}'), onRetry: () => retryMessage(item)),
                                    item.path == null
                                        ? (item.fromBrowser && item.name.startsWith(requestPrefix)
                                              ? requestCard(item)
                                              : Text(item.name, style: desktop ? TextStyle(color: ink) : null))
                                        : TextButton.icon(
                                            icon: const Icon(Icons.insert_drive_file),
                                            label: Text(item.name, maxLines: 3, overflow: TextOverflow.ellipsis),
                                            onPressed: () => openChatAttachment(context, item.path!),
                                          ),
                                    if (desktop && meta.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 3),
                                        child: Text(meta.join(' · '), style: theme.textTheme.labelSmall?.copyWith(color: ink.withValues(alpha: .78))),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    );
                    return mobile ? Align(alignment: Alignment.topCenter, child: list) : list;
                  },
                ),
              ),
              Padding(
                padding: desktop ? const EdgeInsets.fromLTRB(6, 6, 10, 9) : const EdgeInsets.all(8),
                child: Row(
                  children: [
                    IconButton(tooltip: '发送文件', onPressed: pick, icon: const Icon(Icons.attach_file)),
                    Expanded(
                      child: TextField(
                        controller: input,
                        maxLength: 4000,
                        decoration: const InputDecoration(hintText: '输入消息', counterText: ''),
                        onSubmitted: (_) => send(),
                      ),
                    ),
                    if (desktop) ...[
                      const SizedBox(width: 8),
                      IconButton.filled(tooltip: '发送', onPressed: send, icon: const Icon(Icons.arrow_upward_rounded, size: 20)),
                    ] else
                      IconButton(tooltip: '发送', onPressed: send, icon: const Icon(Icons.arrow_upward)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ConversationHome extends StatelessWidget {
  const ConversationHome({super.key});
  @override
  Widget build(BuildContext context) => Conversation(mailHelper.group);
}

class BrowserAccess extends StatelessWidget {
  final List<String> ips;
  const BrowserAccess(this.ips, {super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: mailRevision,
    builder: (context, _, child) {
      final links = ips
          .where((ip) => InternetAddress.tryParse(ip)?.type == InternetAddressType.IPv4 && !ip.startsWith('127.'))
          .map((ip) => 'http://$ip:${mailHelper.port}/#${mailHelper.invite}');
      return ExpansionTile(
        title: Theme.of(context).platform == TargetPlatform.windows
            ? const Tooltip(
                message: '网页链接接收',
                child: Text('网页接收', maxLines: 1, overflow: TextOverflow.ellipsis),
              )
            : const Text('网页链接接收'),
        leading: const Icon(Icons.link),
        children: [
          if (links.isEmpty || mailHelper.port == null)
            const Text('正在等待局域网连接…')
          else
            for (final link in [if (networkName?.active == true) 'http://${networkName!.host}:${mailHelper.port}/#${mailHelper.invite}', ...links])
              ListTile(
                subtitle: Text(link.contains('.local:') ? '固定局域网链接' : '当前网络地址'),
                title: SelectableText(link),
                trailing: IconButton(
                  tooltip: '复制链接',
                  icon: const Icon(Icons.copy),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: link));
                    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('链接已复制')));
                  },
                ),
              ),
        ],
      );
    },
  );
}
