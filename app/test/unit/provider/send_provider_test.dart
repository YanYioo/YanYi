import 'package:localsend_app/assist/invitation_sender.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:localsend_app/provider/network/offline_outbox.dart';

import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/send_mode.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/file_transfer_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/rust/api/cancel.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/rust/api/model.dart' show PrepareUploadRequestDto, PrepareUploadResponseDto, ProtocolType;
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:test/test.dart';

import '../../mocks.mocks.dart';

class _SyncState extends Fake implements SyncState {}

class _Settings extends Fake implements SettingsState {
  @override
  SendMode get sendMode => SendMode.multiple;
  @override
  bool get createChecksums => false;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _Settings();
}

class _CancellationToken extends Fake implements RsCancellationToken {
  @override
  void cancel() {}
}

class _RustLibApi extends Fake implements RustLibApi {
  @override
  RsCancellationToken crateApiCancelCreateCancellationToken() => _CancellationToken();
}

/// A client whose prepare-upload request is answered by the test.
class _HttpClient extends Fake implements RsHttpClient {
  final prepareUploadResponse = Completer<PrepareUploadResult>();
  final prepareUploadCalled = Completer<void>();
  final canceledSessions = <String>[];
  PrepareUploadRequestDto? payload;

  @override
  Future<PrepareUploadResult> prepareUpload({
    required ProtocolType protocol,
    required String ip,
    required int port,
    required PrepareUploadRequestDto payload,
    String? publicKey,
    String? pin,
    required RsCancellationToken cancelToken,
  }) {
    this.payload = payload;
    prepareUploadCalled.complete();
    return prepareUploadResponse.future;
  }

  @override
  Future<void> cancel({required ProtocolType protocol, required String ip, required int port, required String sessionId}) async {
    canceledSessions.add(sessionId);
  }
}

class _HttpClientCollection extends Fake implements HttpClientCollection {
  final RsHttpClient client;

  _HttpClientCollection(this.client);

  @override
  RsHttpClient pinnedTo(String fingerprint) => client;
}

void main() {
  setUpAll(() {
    RustLib.initMock(api: _RustLibApi());
  });

  for (final screen in [true, false]) {
    for (final control in [true, false]) {
      test('assist invitation uses acknowledged text, screen=$screen control=$control', () async {
        final client = _HttpClient();
        final ref = _invitationContainer(client);
        addTearDown(ref.disposeContainer);
        final link = 'yanyi-assist://192.168.0.4:50000/' + 'a' * 64 + '/' + 'b' * 32;
        final pending = deliverAssistInvitation(
          ref,
          _createDevice(fingerprint: 'target'),
          link,
          screen: screen,
          controlRemote: control,
        );
        await client.prepareUploadCalled.future;
        final file = client.payload!.files.values.single;
        expect(file.preview, '言易远程协助/1 ' + (control ? '' : 'offer-') + (screen ? 'screen' : 'blind') + ' ' + link);
        expect(file.size, BigInt.from(utf8.encode(file.preview!).length));
        expect(ref.read(sendProvider), isNotEmpty);
        client.prepareUploadResponse.complete(const PrepareUploadResult(statusCode: 204));
        await pending;
        expect(ref.read(sendProvider), isEmpty);
      });
    }
  }
  for (final scenario in {409: '对方正在接收', 403: '对方拒绝', 429: '请求过于频繁', 500: '500'}.entries) {
    test('assist failure reports HTTP status ${scenario.key} and releases local session', () async {
      final client = _HttpClient();
      final ref = _invitationContainer(client);
      addTearDown(ref.disposeContainer);
      final link = 'yanyi-assist://192.168.0.4:50000/' + 'a' * 64 + '/' + 'b' * 32;
      final pending = deliverAssistInvitation(ref, _createDevice(fingerprint: 'target'), link, screen: true);
      final check = expectLater(pending, throwsA(isA<FormatException>().having((e) => e.message, 'reason', contains(scenario.value))));
      await client.prepareUploadCalled.future;
      client.prepareUploadResponse.completeError(RsHttpClientError.statusCode(status: scenario.key));
      await check;
      expect(ref.read(sendProvider), isEmpty);
    });
  }

  test('restored offline message sends on discovery and remembers receiver acknowledgement', () async {
    final root = await Directory.systemTemp.createTemp('offline-outbox-test');
    addTearDown(() => root.delete(recursive: true));
    final client = _HttpClient();
    final ref = RefenaContainer(
      overrides: [
        settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
        httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
        parentIsolateProvider.overrideWithReducer(
          notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {IsolateDiscoveryReportOutboundAction: null},
        ),
      ],
    );
    addTearDown(ref.disposeContainer);
    final original = OfflineOutbox()..ref = ref;
    await original.restore(root);
    await original.enqueue([
      const CrossFile(
        name: 'message.txt',
        fileType: FileType.text,
        size: 2,
        path: null,
        bytes: [104, 105],
        asset: null,
        thumbnail: null,
        lastModified: null,
        lastAccessed: null,
      ),
    ]);
    original.timer?.cancel();
    final restored = OfflineOutbox()..ref = ref;
    await restored.restore(root);
    addTearDown(() => restored.timer?.cancel());
    expect(restored.jobs.single.files.single.name, 'message.txt');
    expect(client.prepareUploadCalled.isCompleted, false);
    final phone = _createDevice(fingerprint: 'phone');
    restored.online(phone);
    restored.online(phone);
    await client.prepareUploadCalled.future.timeout(const Duration(seconds: 2));
    expect(client.payload!.files.values.single.preview, 'hi');
    final finished = Completer<void>();
    restored.addListener(() {
      if (!finished.isCompleted && restored.jobs.single.active.isEmpty) finished.complete();
    });
    client.prepareUploadResponse.complete(const PrepareUploadResult(statusCode: 204));
    await finished.future.timeout(const Duration(seconds: 2));
    final reopened = OfflineOutbox()..ref = ref;
    await reopened.restore(root);
    expect(reopened.jobs.single.delivered, {'phone'});
    reopened.online(phone);
    expect(reopened.jobs.single.active, isEmpty);
    await reopened.stop(reopened.jobs.single);
    expect(root.listSync(), isEmpty);
  });

  test('Should cancel the remote session when the prepare-upload response arrives after a local cancel', () async {
    final client = _HttpClient();
    final ref = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(MockPersistenceService()),
        settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
        httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
        parentIsolateProvider.overrideWithReducer(
          notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryReportOutboundAction: null,
          },
        ),
      ],
    );

    final session = ref
        .notifier(sendProvider)
        .startSession(
          target: _createDevice(fingerprint: 'target'),
          files: [
            const CrossFile(
              name: 'a.txt',
              fileType: FileType.text,
              size: 1,
              thumbnail: null,
              asset: null,
              path: null,
              bytes: [97],
              lastModified: null,
              lastAccessed: null,
            ),
          ],
          background: true,
        );

    await client.prepareUploadCalled.future;
    final sessionId = ref.read(sendProvider).keys.single;

    ref.notifier(sendProvider).cancelSession(sessionId);
    // The receiver had already answered.
    client.prepareUploadResponse.complete(
      const PrepareUploadResult(
        statusCode: 200,
        response: PrepareUploadResponseDto(sessionId: 'remote-session', files: {'file-id': 'token'}),
      ),
    );
    await session;

    expect(ref.read(sendProvider), isEmpty);
    expect(ref.read(fileTransferProvider).getData(), isEmpty);
    expect(client.canceledSessions, ['remote-session']);
  });

  for (final text in ['Hello, 你好 👋', 'a' * 16384, 'a' * 105000, '中' * 6000]) {
    final bytes = utf8.encode(text);
    test('inline preview is bounded without losing ${bytes.length} bytes of text', () async {
      final client = _HttpClient();
      final ref = RefenaContainer(
        overrides: [
          settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
          httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
          deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
          parentIsolateProvider.overrideWithReducer(
            notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
            reducer: {IsolateDiscoveryReportOutboundAction: null},
          ),
        ],
      );
      addTearDown(ref.disposeContainer);
      final session = ref
          .notifier(sendProvider)
          .startSession(
            target: _createDevice(fingerprint: 'target'),
            files: [
              CrossFile(
                name: 'message.txt',
                fileType: FileType.text,
                size: bytes.length,
                thumbnail: null,
                asset: null,
                path: null,
                bytes: bytes,
                lastModified: null,
                lastAccessed: null,
              ),
            ],
            background: true,
          );
      await client.prepareUploadCalled.future;
      final sessionId = ref.read(sendProvider).keys.single;
      final sendingFile = ref.read(sendProvider)[sessionId]!.files.values.single;
      expect(client.payload!.files.values.single.preview, bytes.length <= 16384 ? text : isNull);
      expect(sendingFile.bytes, bytes);
      expect(sendingFile.file.size, bytes.length);

      ref.notifier(sendProvider).cancelSession(sessionId);
      client.prepareUploadResponse.complete(
        const PrepareUploadResult(
          statusCode: 200,
          response: PrepareUploadResponseDto(sessionId: 'remote', files: {}),
        ),
      );
      await session;
    });
  }
}

Device _createDevice({required String fingerprint}) {
  return Device(
    signalingId: null,
    ip: '192.168.1.2',
    version: '2.1',
    port: 53317,
    https: true,
    fingerprint: fingerprint,
    alias: 'Nice Banana',
    deviceModel: 'Pixel',
    deviceType: DeviceType.mobile,
    download: false,
    channels: [HttpChannel(host: '192.168.1.2', port: 53317, https: true)],
  );
}

RefenaContainer _invitationContainer(_HttpClient client) => RefenaContainer(
  overrides: [
    settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
    httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
    deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
    parentIsolateProvider.overrideWithReducer(
      notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
      reducer: {IsolateDiscoveryReportOutboundAction: null},
    ),
  ],
);
