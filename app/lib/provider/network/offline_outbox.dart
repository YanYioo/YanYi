import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:localsend_isolates/util/android_channel.dart' as android;
import 'package:path_provider/path_provider.dart';
import 'package:refena_flutter/refena_flutter.dart' hide ChangeNotifier;

final offlineOutbox = OfflineOutbox();

class OfflineJob {
  final Directory directory;
  final List<CrossFile> files;
  final Set<String> delivered, declined;
  final active = <String, String>{};
  final retry = <String, DateTime>{};
  OfflineJob(this.directory, this.files, this.delivered, this.declined);

  void save() {
    final tmp = File('${directory.path}/queue.tmp');
    tmp.writeAsStringSync(
      jsonEncode({'files': files.map((f) => f.toJson()).toList(), 'delivered': delivered.toList(), 'declined': declined.toList()}),
      flush: true,
    );
    tmp.renameSync('${directory.path}/queue.json');
  }
}

class OfflineOutbox extends ChangeNotifier {
  final jobs = <OfflineJob>[];
  final devices = <String, Device>{};
  late Ref ref;
  late Directory root;
  Future<void>? loading;
  Timer? timer;
  AppLifecycleListener? lifecycle;
  Timer? backgroundPulse;
  final backgroundTime = Stopwatch();
  bool get idle => backgroundTime.isRunning && backgroundTime.elapsed >= const Duration(minutes: 15);

  void lifecycleChanged(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      backgroundPulse?.cancel();
      backgroundPulse = null;
      backgroundTime.stop();
      backgroundTime.reset();
      schedule();
    } else if (state == AppLifecycleState.paused && !backgroundTime.isRunning) {
      backgroundTime.start();
      timer?.cancel();
      timer = null;
      backgroundPulse = Timer.periodic(const Duration(seconds: 30), (pulse) {
        if (idle) {
          pulse.cancel();
          return;
        }
        ref.redux(nearbyDevicesProvider).dispatch(StartMulticastScan());
        dispatch();
      });
    }
  }

  Future<void> start(Ref container) async {
    ref = container;
    if (Platform.isAndroid && lifecycle == null) {
      lifecycle = AppLifecycleListener(onStateChange: lifecycleChanged);
      final current = WidgetsBinding.instance.lifecycleState;
      if (current != null) lifecycleChanged(current);
    }
    try {
      await (loading ??= restore());
    } catch (_) {
      loading = null;
      rethrow;
    }
  }

  Future<void> restore([Directory? directory]) async {
    root = directory ?? Directory('${(await getApplicationSupportDirectory()).path}/offline-outbox');
    await root.create(recursive: true);
    await for (final dir in root.list()) {
      if (dir is! Directory) continue;
      final manifest = File('${dir.path}/queue.json');
      if (!await manifest.exists()) continue;
      final data = jsonDecode(await manifest.readAsString());
      jobs.add(
        OfflineJob(
          dir,
          [for (final f in data['files']) CrossFileMapper.fromJson(f)],
          Set<String>.from(data['delivered']),
          Set<String>.from(data['declined']),
        ),
      );
    }
    schedule();
  }

  Future<void> enqueue(List<CrossFile> selection) async {
    final dir = await root.createTemp('job-');
    final files = <CrossFile>[];
    try {
      for (final f in selection) {
        final dest = File('${dir.path}/${files.length}.bin');
        final path = f.path ?? (await f.asset?.file)?.path;
        if (f.bytes != null) {
          await dest.writeAsBytes(f.bytes!, flush: true);
        } else if (path != null && path.startsWith('content://')) {
          final fd = await android.getFileDescriptorAndroid(uri: path);
          try {
            await File('/proc/self/fd/$fd').openRead().pipe(dest.openWrite());
          } finally {
            DynamicLibrary.process().lookupFunction<Int32 Function(Int32), int Function(int)>('close')(fd);
          }
        } else {
          await File(path!).copy(dest.path);
        }
        files.add(
          f.copyWith(bytes: f.fileType == FileType.text ? f.bytes : null, thumbnail: null, asset: null, path: dest.path, size: await dest.length()),
        );
      }
      final job = OfflineJob(dir, files, {}, {});
      job.save();
      jobs.add(job);
    } catch (_) {
      await dir.delete(recursive: true);
      rethrow;
    }
    schedule();
  }

  void schedule() {
    if (jobs.isEmpty) {
      timer?.cancel();
      timer = null;
    } else {
      if (!backgroundTime.isRunning) timer ??= Timer.periodic(const Duration(seconds: 30), (_) => dispatch());
      dispatch();
    }
    notifyListeners();
  }

  void online(Device device) {
    if (device.fingerprint.isEmpty || device.ip == null) return;
    devices[device.fingerprint] = device;
    for (final job in jobs) {
      unawaited(attempt(job, device));
    }
  }

  void unreachable(Device device) {
    if (devices[device.fingerprint]?.ip != device.ip) return;
    devices.remove(device.fingerprint);
    for (final job in jobs) {
      job.retry.remove(device.fingerprint);
    }
  }

  void dispatch() {
    for (final device in devices.values) {
      for (final job in jobs) {
        unawaited(attempt(job, device));
      }
    }
  }

  Future<void> attempt(OfflineJob job, Device device) async {
    if (idle) return;
    final key = device.fingerprint;
    if (job.active.containsKey(key) || job.delivered.contains(key) || job.declined.contains(key) || job.retry[key]?.isAfter(DateTime.now()) == true) {
      return;
    }
    final session = 'offline-${job.directory.uri.pathSegments.reversed.elementAt(1)}-$key';
    job.active[key] = session;
    notifyListeners();
    final sender = ref.notifier(sendProvider);
    try {
      await sender.startSession(
        target: device,
        files: job.files,
        background: true,
        queueSessionId: session,
        onDelivered: () {
          if (!jobs.contains(job)) return;
          job.delivered.add(key);
          job.save();
        },
      );
      final status = ref.read(sendProvider)[session]?.status;
      if (jobs.contains(job) && [SessionStatus.declined, SessionStatus.canceledByReceiver, SessionStatus.tooManyAttempts].contains(status)) {
        job.declined.add(key);
        job.save();
      }
    } catch (e) {
      debugPrint('离线投递失败 $e');
    } finally {
      if (ref.read(sendProvider).containsKey(session)) sender.closeSession(session);
      job.active.remove(key);
      job.retry[key] = DateTime.now().add(const Duration(seconds: 10));
      notifyListeners();
    }
  }

  Future<void> stop(OfflineJob job) async {
    await File('${job.directory.path}/queue.json').delete();
    jobs.remove(job);
    for (final session in job.active.values.toList()) {
      ref.notifier(sendProvider).cancelSession(session);
    }
    schedule();
    await job.directory.delete(recursive: true);
  }
}
