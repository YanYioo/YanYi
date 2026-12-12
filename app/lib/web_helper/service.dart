import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:archive/archive_io.dart';
import 'package:localsend_app/web_helper/page.dart';
import 'package:path/path.dart' as paths;
import 'package:uri_content/uri_content.dart';

String _secret() => base64Url.encode(List.generate(24, (_) => Random.secure().nextInt(256))).replaceAll('=', '');

Future<void> _archiveFolder(String source, String target) => Isolate.run(() async {
  final encoder = ZipFileEncoder()..create(target, level: ZipFileEncoder.store);
  try {
    final directory = Directory(source);
    encoder.addArchiveFile(ArchiveFile.directory('${paths.basename(source)}/'));
    await encoder.addDirectory(directory, includeDirName: true, followLinks: false, level: ZipFileEncoder.store);
  } finally {
    await encoder.close();
  }
});

class BrowserItem {
  final String id;
  bool delivered;
  bool hidden = false;
  bool hiddenInGroup = false;
  final String name;
  final String? path;
  final bool fromBrowser;
  final int? time;
  final String? groupId;
  BrowserItem(this.name, this.path, this.fromBrowser, {String? id, this.delivered = false, this.groupId})
    : id = id ?? _secret(),
      time = DateTime.now().millisecondsSinceEpoch;
  BrowserItem._restore(this.name, this.path, this.fromBrowser, this.id, this.delivered, this.time, this.groupId);
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'path': path,
    'in': fromBrowser,
    if (groupId != null) 'group': groupId,
    'delivered': delivered,
    if (hidden) 'hidden': true,
    if (hiddenInGroup) 'hiddenInGroup': true,
    if (time != null) 'time': time,
  };
  factory BrowserItem.restore(Map<String, dynamic> m) =>
      BrowserItem._restore(m['name'], m['path'], m['in'], m['id'], m['delivered'] ?? false, m['time'], m['group'])
        ..hidden = m['hidden'] == true
        ..hiddenInGroup = m['hiddenInGroup'] == true;
}

class BrowserPeer {
  final String session = _secret();
  final String suffix;
  String model;
  DateTime seen = DateTime.now();
  final items = <BrowserItem>[];
  Iterable<BrowserItem> get visibleItems => items.where((item) => !item.hidden);
  bool deletedConversation = false;
  bool get listed => !deletedConversation || visibleItems.isNotEmpty;
  BrowserPeer(this.model, this.suffix);
  String get name => suffix.isEmpty ? model : '$model · $suffix';
  bool get online => DateTime.now().difference(seen).inSeconds < 40;
}

class GroupLine {
  final BrowserItem item;
  final String author;
  final int ordinal;
  int recipients = 1;
  int received;
  GroupLine(this.item, this.author, this.ordinal) : received = item.delivered ? 1 : 0;
}

class BrowserHelper {
  final group = BrowserPeer('局域网群聊', '');
  final onlineNativeKeys = <String>{};
  List<BrowserPeer> get groupMembers => [
    for (final e in peers.entries)
      if (e.key.startsWith('native:') ? onlineNativeKeys.contains(e.key) : e.value.online) e.value,
  ];

  final anonymousReceipts = <({String sender, BrowserItem item})>[];

  bool rememberAnonymous(String sender, BrowserItem item) {
    if (anonymousReceipts.any((r) => r.sender == sender && r.item.id == item.id)) return false;
    anonymousReceipts.add((sender: sender, item: item));
    try {
      persist();
    } catch (_) {
      anonymousReceipts.removeLast();
      rethrow;
    }
    changed();
    return true;
  }

  List<GroupLine> groupLines() {
    final lines = <GroupLine>[];
    final broadcasts = <String, GroupLine>{};
    for (final peer in peers.values) {
      for (final item in peer.items) {
        if (item.hiddenInGroup) continue;
        final id = item.fromBrowser ? null : item.groupId;
        final previous = broadcasts[id];
        if (previous != null) {
          previous.recipients++;
          if (item.delivered) previous.received++;
          continue;
        }
        final author = item.fromBrowser ? peer.name : (id == null ? '我 → ${peer.name}' : '我 · 群发');
        final line = GroupLine(item, author, lines.length);
        if (id != null) broadcasts[id] = line;
        lines.add(line);
      }
    }
    for (final r in anonymousReceipts) {
      if (r.item.hiddenInGroup) continue;
      lines.add(GroupLine(r.item, r.sender, lines.length));
    }
    lines.sort((a, b) {
      final time = (a.item.time ?? 0).compareTo(b.item.time ?? 0);
      return time == 0 ? a.ordinal.compareTo(b.ordinal) : time;
    });
    return lines;
  }

  void deleteHistory(BrowserPeer peer, {BrowserItem? message}) {
    final inGroup = identical(peer, group);
    final candidates = inGroup ? peers.values.expand((p) => p.items).followedBy(anonymousReceipts.map((r) => r.item)) : peer.items;
    final affected = candidates
        .where(
          (item) =>
              !(inGroup ? item.hiddenInGroup : item.hidden) &&
              (message == null || identical(item, message) || (inGroup && message.groupId != null && item.groupId == message.groupId)),
        )
        .toList();
    final wasDeleted = peer.deletedConversation;
    if (!inGroup && message == null) peer.deletedConversation = true;
    for (final item in affected) {
      if (inGroup) {
        item.hiddenInGroup = true;
      } else {
        item.hidden = true;
      }
    }
    try {
      persist();
    } catch (_) {
      peer.deletedConversation = wasDeleted;
      for (final item in affected) {
        if (inGroup) {
          item.hiddenInGroup = false;
        } else {
          item.hidden = false;
        }
      }
      rethrow;
    }
    changed();
  }

  List<BrowserPeer>? _targets(BrowserPeer peer) {
    if (!identical(peer, group)) return null;
    final members = groupMembers;
    if (members.isEmpty) throw StateError('暂无在线设备，请先扫描或等待设备上线');
    return members;
  }

  void _broadcast(List<BrowserItem> items, List<BrowserPeer> recipients) {
    final starts = {for (final p in recipients) p: p.items.length};
    try {
      for (final p in recipients) {
        for (final item in items) {
          p.items.add(BrowserItem._restore(item.name, item.path, false, _secret(), false, item.time, item.id));
        }
      }
      persist();
    } catch (_) {
      for (final e in starts.entries) {
        e.key.items.removeRange(e.value, e.key.items.length);
      }
      rethrow;
    }
    changed();
  }

  final Future<Directory> Function() destination;
  final void Function() changed;
  String invite = _secret();
  final peers = <String, BrowserPeer>{};
  final _sessions = <String, BrowserPeer>{};
  Map<String, String> modelsByIp = {};
  String? stableHost;
  final _moves = <String, ({String key, DateTime expires})>{};
  HttpServer? _server;
  int? get port => _server?.port;
  final void Function(BrowserPeer, BrowserItem)? onIncoming;
  BrowserHelper(this.destination, this.changed, {this.onIncoming});

  Directory? store;
  int preferredPort = 53319;
  final nativeAddresses = <String, Map<String, dynamic>>{};
  final _uploads = <String>{};
  void persist() {
    final dir = store;
    if (dir == null) return;
    final snapshot = {
      'invite': invite,
      'port': preferredPort,
      'native': nativeAddresses,
      'anonymous': [
        for (final r in anonymousReceipts) {'sender': r.sender, 'item': r.item.toJson()},
      ],
      'peers': {
        for (final e in peers.entries)
          e.key: {
            'model': e.value.model,
            'suffix': e.value.suffix,
            if (e.value.deletedConversation) 'deleted': true,
            'items': e.value.items.map((i) => i.toJson()).toList(),
          },
      },
    };
    File('${dir.path}/mail.tmp').writeAsStringSync(jsonEncode(snapshot), flush: true);
    File('${dir.path}/mail.tmp').renameSync('${dir.path}/mail.json');
  }

  void append(BrowserPeer peer, BrowserItem item) {
    if (peer.items.any((old) => old.id == item.id && old.fromBrowser == item.fromBrowser)) return;
    appendBatch(peer, [item]);
  }

  void appendBatch(BrowserPeer peer, List<BrowserItem> items, {List<BrowserPeer>? recipients}) {
    if (identical(peer, group)) {
      _broadcast(items, recipients ?? _targets(peer)!);
      return;
    }
    final start = peer.items.length;
    peer.items.addAll(items);
    try {
      persist();
    } catch (_) {
      peer.items.removeRange(start, peer.items.length);
      rethrow;
    }
    changed();
    for (final item in items.where((i) => i.fromBrowser)) {
      onIncoming?.call(peer, item);
    }
  }

  Future<BrowserItem> stageFile(String name, String path) async {
    final dir = Directory('${store!.path}/outgoing');
    await dir.create(recursive: true);
    final safeName = _label(name).replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_');
    final copied = File('${dir.path}/${_secret()}-$safeName');
    try {
      if (Platform.isAndroid && path.startsWith('content://')) {
        final sink = copied.openWrite();
        try {
          await sink.addStream(UriContent().getContentStream(Uri.parse(path)));
        } finally {
          await sink.close();
        }
      } else {
        await File(path).copy(copied.path);
      }
      return BrowserItem(name, copied.path, false);
    } catch (_) {
      if (await copied.exists()) await copied.delete();
      rethrow;
    }
  }

  Future<void> queueFile(BrowserPeer peer, String name, String path) async {
    final recipients = _targets(peer);
    final item = await stageFile(name, path);
    try {
      appendBatch(peer, [item], recipients: recipients);
    } catch (_) {
      await File(item.path!).delete();
      rethrow;
    }
  }

  Future<void> queueDrop(BrowserPeer peer, List<String> sources) async {
    final recipients = _targets(peer);
    final staged = <BrowserItem>[];
    final outgoing = Directory(paths.join(store!.path, 'outgoing'));
    await outgoing.create(recursive: true);
    final queueDir = await outgoing.resolveSymbolicLinks();
    try {
      for (final source in sources) {
        final type = await FileSystemEntity.type(source, followLinks: false);
        if (type == FileSystemEntityType.file) {
          staged.add(await stageFile(paths.basename(source), source));
        } else if (type == FileSystemEntityType.directory) {
          final directory = await Directory(source).resolveSymbolicLinks();
          if (paths.equals(directory, queueDir) || paths.isWithin(directory, queueDir)) {
            throw const FileSystemException('所选目录包含快传的发送缓存，请选择其子文件夹');
          }
          final file = File(paths.join(queueDir, '${_secret()}.zip'));
          staged.add(BrowserItem('${paths.basename(source)}.zip', file.path, false));
          await _archiveFolder(directory, file.path);
        } else {
          throw FileSystemException('无法读取拖入的文件或文件夹', source);
        }
      }
      if (staged.isNotEmpty) appendBatch(peer, staged, recipients: recipients);
    } catch (_) {
      for (final item in staged) {
        final file = File(item.path!);
        if (await file.exists()) await file.delete();
      }
      rethrow;
    }
  }

  void acknowledge(BrowserItem item) {
    if (item.delivered) return;
    item.delivered = true;
    try {
      persist();
    } catch (_) {
      item.delivered = false;
      rethrow;
    }
    changed();
  }

  Future<void> start({Directory? storage}) async {
    store = storage;
    if (storage != null) {
      await storage.create(recursive: true);
      final saved = File('${storage.path}/mail.json');
      if (await saved.exists()) {
        final m = jsonDecode(await saved.readAsString());
        invite = m['invite'];
        for (final r in (m['anonymous'] as List? ?? [])) {
          anonymousReceipts.add((sender: r['sender'] as String, item: BrowserItem.restore(r['item'])));
        }
        preferredPort = m['port'] ?? 53319;
        for (final e in (m['native'] as Map).entries) {
          nativeAddresses[e.key] = Map<String, dynamic>.from(e.value);
        }
        for (final e in (m['peers'] as Map).entries) {
          final p = BrowserPeer(e.value['model'], e.value['suffix'])..seen = DateTime.fromMillisecondsSinceEpoch(0);
          p.deletedConversation = e.value['deleted'] == true;
          p.items.addAll((e.value['items'] as List).map((i) => BrowserItem.restore(i)));
          peers[e.key] = p;
        }
      } else {
        persist();
      }
    }
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, preferredPort);
    } on SocketException {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    }
    preferredPort = _server!.port;
    persist();
    _server!.listen(_handle);
    changed();
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    res.headers.set('Cache-Control', 'no-store');
    res.headers.set('Referrer-Policy', 'no-referrer');
    res.headers.set('X-Content-Type-Options', 'nosniff');
    res.headers.set('X-Frame-Options', 'DENY');
    try {
      final path = req.uri.path;
      if (req.method == 'GET' && path == '/') {
        res.headers.contentType = ContentType.html;
        res.write(browserPage);
        return;
      }
      final origin = req.headers.value('origin');
      if (origin != null && origin != 'http://${req.headers.value('host') ?? ''}') {
        res.statusCode = 403;
        return;
      }
      if (req.method == 'POST' && path == '/resume' && req.headers.value('x-invite') == invite) {
        final ticket = _moves.remove(req.headers.value('x-ticket'));
        if (ticket == null || !ticket.expires.isAfter(DateTime.now())) {
          res.statusCode = 403;
          return;
        }
        final peer = peers[ticket.key]!;
        res.write(jsonEncode({'key': ticket.key, 'model': peer.model}));
        return;
      }
      if (req.method == 'POST' && path == '/join') {
        final key = req.headers.value('x-browser') ?? '';
        if (req.headers.value('x-invite') != invite || !RegExp(r'^[a-f0-9]{48}$').hasMatch(key)) {
          res.statusCode = 403;
          return;
        }
        final supplied = req.uri.queryParameters['name'];
        final advertised = modelsByIp[req.connectionInfo?.remoteAddress.address];
        final model = _label(req.uri.queryParameters['auto'] == '1' && advertised != null ? advertised : supplied);
        final peer = peers.putIfAbsent(
          key,
          () => BrowserPeer(
            model,
            peers.values.any((p) => p.suffix == key.substring(0, 6).toUpperCase())
                ? '${key.substring(0, 6).toUpperCase()}-${peers.length + 1}'
                : key.substring(0, 6).toUpperCase(),
          ),
        );
        final saveName = peer.model != model || !_sessions.containsKey(peer.session);
        peer.model = model;
        if (saveName) persist();
        peer.seen = DateTime.now();
        _sessions[peer.session] = peer;
        res.cookies.add(
          Cookie('yy_session', peer.session)
            ..httpOnly = true
            ..sameSite = SameSite.strict
            ..path = '/',
        );
        changed();
        res.write(jsonEncode(peer.name));
        return;
      }
      final peer = _sessions[req.cookies.where((c) => c.name == 'yy_session').firstOrNull?.value];
      if (peer == null) {
        res.statusCode = 403;
        return;
      }
      if (req.method == 'POST' && path == '/move' && req.headers.value('x-yanyi') == '1' && stableHost != null) {
        _moves.removeWhere((k, v) => !v.expires.isAfter(DateTime.now()) || peers[v.key] == peer);
        final token = _secret();
        _moves[token] = (key: peers.entries.firstWhere((e) => identical(e.value, peer)).key, expires: DateTime.now().add(const Duration(minutes: 2)));
        res.write(jsonEncode('http://$stableHost:$port/#$invite~$token'));
        return;
      }
      final wasOffline = !peer.online;
      peer.seen = DateTime.now();
      if (wasOffline) changed();
      final op = req.headers.value('x-operation');
      if (op != null && !RegExp(r'^[0-9a-f]{48}$').hasMatch(op)) {
        res.statusCode = 400;
        return;
      }
      if (op != null && (path == '/upload' || path == '/text') && peer.items.any((i) => i.fromBrowser && i.id == op)) {
        return;
      }
      if (req.method == 'POST' && path == '/ack' && req.headers.value('x-yanyi') == '1') {
        final ids = (req.uri.queryParameters['ids'] ?? '').split(',').toSet();
        for (final i in peer.items.where((i) => !i.fromBrowser && ids.contains(i.id))) {
          acknowledge(i);
        }
      } else if (req.method == 'GET' && path == '/items') {
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode({
            'name': peer.name,
            'stableHost': stableHost,
            'items': peer.items
                .map(
                  (i) => {
                    'id': i.id,
                    'name': i.name,
                    'file': i.path != null,
                    'mine': i.fromBrowser,
                    if (i.time != null) 'time': i.time,
                    'delivered': i.delivered,
                  },
                )
                .toList(),
          }),
        );
      } else if (req.method == 'POST' && path == '/text' && req.headers.value('x-yanyi') == '1') {
        final data = <int>[];
        await for (final chunk in req) {
          if (data.length + chunk.length > 16384) {
            res.statusCode = 413;
            return;
          }
          data.addAll(chunk);
        }
        final value = utf8.decode(data).trim();
        if (value.isEmpty) {
          res.statusCode = 400;
          return;
        }
        append(peer, BrowserItem(value, null, true, id: op));
      } else if (req.method == 'POST' && path == '/upload' && req.headers.value('x-yanyi') == '1') {
        final dir = await destination();
        await dir.create(recursive: true);
        final base = _label(req.uri.queryParameters['name']).replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_');
        final file = File('${dir.path}/${_secret().substring(0, 10)}-$base');
        final uploadKey = '${peer.session}/${op ?? _secret()}';
        if (!_uploads.add(uploadKey)) {
          res.statusCode = 409;
          return;
        }
        try {
          await req.cast<List<int>>().pipe(file.openWrite());
          append(peer, BrowserItem(base, file.path, true, id: op));
        } catch (_) {
          if (await file.exists()) await file.delete();
          rethrow;
        } finally {
          _uploads.remove(uploadKey);
        }
      } else if (req.method == 'GET' && path == '/file') {
        final item = peer.items.where((i) => i.id == req.uri.queryParameters['id'] && i.path != null).firstOrNull;
        if (item == null) {
          res.statusCode = 404;
          return;
        }
        final file = File(item.path!);
        if (!await file.exists()) {
          res.statusCode = 404;
          return;
        }
        res.headers.contentType = ContentType.binary;
        res.headers.set('Content-Disposition', "attachment; filename*=UTF-8''${Uri.encodeComponent(item.name)}");
        res.contentLength = await file.length();
        await res.addStream(file.openRead());
      } else {
        res.statusCode = 404;
      }
    } catch (_) {
      try {
        res.statusCode = 500;
      } catch (_) {}
    } finally {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  String _label(String? value) {
    final s = (value ?? '').replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
    return s.isEmpty ? '电脑' : String.fromCharCodes(s.runes.take(100));
  }
}
