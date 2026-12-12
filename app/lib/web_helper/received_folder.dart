import 'dart:io';

import 'package:flutter/material.dart';
import 'package:localsend_app/util/native/channel/android_channel.dart' as android;
import 'package:open_file/open_file.dart';

class ReceivedFolder extends StatelessWidget {
  final Directory folder;
  const ReceivedFolder(this.folder);
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('接收文件夹')),
    body: Column(
      children: [
        Padding(padding: const EdgeInsets.all(12), child: SelectableText(folder.path)),
        Expanded(
          child: FutureBuilder<List<FileSystemEntity>>(
            future: folder.list(followLinks: false).toList(),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Center(
                  child: TextButton(
                    onPressed: () async {
                      await android.pickDirectoryPathAndroid();
                    },
                    child: const Text('在系统文件管理器中浏览'),
                  ),
                );
              }
              if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
              final entries = snapshot.data!..sort((a, b) => a.path.compareTo(b.path));
              if (entries.isEmpty) return const Center(child: Text('文件夹为空'));
              return ListView.builder(
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  return ListTile(
                    leading: Icon(entry is Directory ? Icons.folder : Icons.insert_drive_file),
                    title: Text(entry.path.split('/').last),
                    onTap: () async {
                      if (entry is Directory) {
                        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ReceivedFolder(entry)));
                        return;
                      }
                      final result = await OpenFile.open(entry.path);
                      if (result.type != ResultType.done && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(result.message)));
                      }
                    },
                  );
                },
              );
            },
          ),
        ),
      ],
    ),
  );
}
