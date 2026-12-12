import 'package:flutter/material.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/offline_outbox.dart';
import 'package:refena_flutter/refena_flutter.dart';

class OfflineSendDialog extends StatefulWidget {
  final List<CrossFile> files;
  const OfflineSendDialog({required this.files, super.key});
  @override
  State<OfflineSendDialog> createState() => _OfflineSendDialogState();
}

class _OfflineSendDialogState extends State<OfflineSendDialog> {
  bool busy = true;
  String error = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final ref = context.ref;
      try {
        await offlineOutbox.start(ref);
        if (widget.files.isNotEmpty) await offlineOutbox.enqueue(widget.files);
        for (final device in ref.read(nearbyDevicesProvider).devices.values) {
          offlineOutbox.online(device);
        }
        ref.redux(nearbyDevicesProvider).dispatch(StartMulticastScan());
      } catch (e) {
        error = '无法保存待发任务：$e';
      }
      if (mounted) setState(() => busy = false);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: offlineOutbox,
    builder: (context, _) => AlertDialog(
      title: const Text('离线发送'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (busy) const LinearProgressIndicator(),
          if (error.isNotEmpty) Text(error),
          if (!busy && offlineOutbox.jobs.isEmpty && error.isEmpty) const Text('没有待发任务'),
          if (offlineOutbox.jobs.isNotEmpty) const Text('局域网设备上线后会收到接收邀请。可关闭此窗口，重启言易后也会继续投递。'),
          for (final job in offlineOutbox.jobs)
            ListTile(
              title: Text(job.files.first.name + (job.files.length > 1 ? ' 等 ${job.files.length} 项' : '')),
              subtitle: Text('已送达 ${job.delivered.length} 台 · 投递中 ${job.active.length} 台 · 已拒绝 ${job.declined.length} 台'),
              trailing: IconButton(
                tooltip: '停止这项投递',
                icon: const Icon(Icons.stop_circle_outlined),
                onPressed: () async {
                  try {
                    await offlineOutbox.stop(job);
                  } catch (e) {
                    if (mounted) setState(() => error = '停止投递失败：$e');
                  }
                },
              ),
            ),
        ],
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭窗口'))],
    ),
  );
}
