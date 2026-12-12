import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/web_helper/chat_drop.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_app/web_helper/service.dart';
import 'package:path/path.dart' as path;

void main() {
  testWidgets('Windows drop sends file and directory only to the visible recipient', (tester) async {
    final root = Directory.systemTemp.createTempSync('yanyi-chat-drop-');
    addTearDown(() => root.deleteSync(recursive: true));
    addTearDown(() {
      mailHelper.peers.clear();
      mailHelper.store = null;
    });
    final store = Directory(path.join(root.path, 'mail'))..createSync();
    mailHelper.store = store;
    final peer = mailHelper.peers['peer'] = BrowserPeer('联系人甲', '');
    final other = mailHelper.peers['other'] = BrowserPeer('联系人乙', '');
    final file = File(path.join(root.path, '普通文件.txt'))..writeAsStringSync('hello');
    final dir = Directory(path.join(root.path, '资料'))..createSync();
    Directory(path.join(dir.path, '空目录')).createSync();
    final nested = Directory(path.join(dir.path, '二级'))..createSync();
    File(path.join(nested.path, '清单.txt')).writeAsStringSync('nested');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              Expanded(
                child: ChatDropArea(peer: other, child: const Text('other')),
              ),
              Expanded(
                child: ChatDropArea(peer: peer, child: const Text('target')),
              ),
            ],
          ),
        ),
      ),
    );
    final codec = const StandardMethodCodec();
    final pos = tester.getCenter(find.byType(ChatDropArea).last) * tester.view.devicePixelRatio;
    Future<void> event(String method, Object args) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage('desktop_drop', codec.encodeMethodCall(MethodCall(method, args)), (_) {});
    }

    await event('entered', [pos.dx, pos.dy]);
    await tester.pump();
    expect(find.text('松开发送给 联系人甲'), findsOneWidget);
    await tester.runAsync(() async {
      await event('performOperation', [file.path, dir.path]);
      for (var i = 0; i < 100 && peer.items.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await tester.pump();
    expect(peer.items.map((i) => i.name), ['普通文件.txt', '资料.zip']);
    expect(other.items, isEmpty);
    final zip = ZipDecoder().decodeBytes(File(peer.items.last.path!).readAsBytesSync());
    expect(utf8.decode(zip.findFile('资料/二级/清单.txt')!.content), 'nested');
    expect(zip.files.any((e) => e.name.startsWith('资料/空目录') && !e.isFile), isTrue);
    expect(File(peer.items.first.path!).readAsStringSync(), 'hello');
    final saved = jsonDecode(File(path.join(store.path, 'mail.json')).readAsStringSync());
    expect(saved['peers']['peer']['items'].length, 2);
    expect(saved['peers']['other']['items'], isEmpty);
    final outgoing = Directory(path.join(store.path, 'outgoing'));
    await tester.runAsync(() async {
      await expectLater(mailHelper.queueDrop(peer, [file.path, path.join(root.path, 'missing')]), throwsA(isA<FileSystemException>()));
    });
    expect(outgoing.listSync().length, 2);
    expect(peer.items.length, 2);
    await tester.pumpWidget(const SizedBox());
  }, skip: !Platform.isWindows);
}
