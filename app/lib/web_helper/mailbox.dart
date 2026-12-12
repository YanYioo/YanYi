import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:localsend_app/util/native/directories.dart';
import 'package:localsend_app/web_helper/incoming_notice.dart';
import 'package:localsend_app/web_helper/network_name.dart';
import 'package:localsend_app/web_helper/service.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:path_provider/path_provider.dart';

final mailRevision = ValueNotifier<int>(0);
final mailHelper = BrowserHelper(
  () async {
    final downloads = Directory('${await getDefaultDestinationDirectory()}/言易接收');
    try {
      await downloads.create(recursive: true);
      return downloads;
    } on FileSystemException {
      return Directory('${(await getApplicationDocumentsDirectory()).path}/言易接收');
    }
  },
  () => mailRevision.value++,
  onIncoming: notifyIncoming,
);
Future<void>? _mailStartup;
NetworkName? networkName;

Map<String, dynamic> endpoint(Map<String, dynamic> d) => {
  'ip': d['ip'],
  'port': d['port'],
  'https': d['https'],
};

bool rememberDevice(Device d) {
  final key = 'native:${d.fingerprint}';
  final old = mailHelper.nativeAddresses[key];
  final peer = mailHelper.peers.putIfAbsent(key, () => BrowserPeer(d.alias, ''));
  final record = d.toJson();
  if (d.ip == null && old != null) record.addAll(endpoint(old));
  final names = <String>{d.alias, if (old?['alias'] is String) old!['alias'], ...List<String>.from(old?['aliases'] ?? [])}.take(8).toList();
  final routes = <Map<String, dynamic>>[];
  for (final r in [record, ?old, ...List<Map<String, dynamic>>.from(old?['routes'] ?? [])]) {
    if (r['ip'] != null && !routes.any((v) => v['ip'] == r['ip'] && v['port'] == r['port'] && v['https'] == r['https'])) routes.add(endpoint(r));
  }
  record['aliases'] = names;
  record['routes'] = routes.take(6).toList();
  if (old != null && jsonEncode(old) == jsonEncode(record) && peer.model == d.alias) return false;
  peer.model = d.alias;
  mailHelper.nativeAddresses[key] = record;
  return true;
}

Future<void> startMail() async {
  try {
    await (_mailStartup ??= () async {
      final exe = File(Platform.resolvedExecutable).parent;
      final portable = Platform.isWindows && File('${exe.path}/settings.json').existsSync();
      final dir = portable
          ? Directory('${exe.path}/yanyi-standalone-mail')
          : Directory('${(await getApplicationSupportDirectory()).path}/yanyi-standalone-mail');
      await mailHelper.start(storage: dir);
      final hash = sha256.convert(utf8.encode('host|${mailHelper.invite}')).toString();
      final name = networkName = NetworkName('yanyi-${hash.substring(0, 16)}.local', () {
        mailHelper.stableHost = networkName?.active == true ? networkName!.host : null;
        mailRevision.value++;
      });
      unawaited(name.refresh());
      Timer.periodic(const Duration(seconds: 8), (_) => unawaited(name.refresh()));
    }());
  } catch (_) {
    _mailStartup = null;
    rethrow;
  }
}

Future<void> recordSent(Device device, String name, String? path, String id) async {
  if (device.fingerprint.isEmpty) return;
  try {
    await startMail();
    rememberDevice(device);
    final peer = mailHelper.peers['native:${device.fingerprint}']!;
    mailHelper.append(peer, BrowserItem(name, path, false, id: id, delivered: true));
  } catch (e) {
    debugPrint('Could not record sent item: $e');
  }
}

Future<void> recordIncoming(Device device, String name, String? path, String id) async {
  try {
    await startMail();
    if (device.fingerprint.isEmpty) {
      final item = BrowserItem(name, path, true, id: id, delivered: true);
      if (mailHelper.rememberAnonymous(device.alias, item)) notifyIncoming(BrowserPeer(device.alias, ''), item, canOpen: false);
      return;
    }
    final key = 'native:${device.fingerprint}';
    final peer = mailHelper.peers.putIfAbsent(key, () => BrowserPeer(device.alias, ''));
    if (rememberDevice(device)) mailHelper.persist();
    if (peer.items.any((i) => i.fromBrowser && i.id == id)) return;
    if (path != null && RegExp(r'^消息-[A-Za-z0-9_-]{8}\.txt$').hasMatch(name)) {
      final f = File(path);
      if (await f.exists() && await f.length() <= 16384) {
        name = await f.readAsString();
        path = null;
      }
    }
    mailHelper.append(peer, BrowserItem(name, path, true, id: id, delivered: true));
  } catch (e) {
    debugPrint('Could not record received item: $e');
  }
}
