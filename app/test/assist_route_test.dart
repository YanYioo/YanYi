import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/assist/invitation.dart';

void main() {
  test('LAN address wins over FlClash and VMware adapters regardless of order', () {
    const addresses = ['28.0.0.1', '192.168.52.1', '192.168.88.1', '192.168.0.4'];
    expect(assistLanAddress(addresses, '192.168.0.6'), '192.168.0.4');
    expect(assistLanAddress(addresses.reversed, '192.168.0.6'), '192.168.0.4');
  });
  test('ambiguous or other subnets defer to OS routing rather than guessing', () {
    expect(assistLanAddress(['192.168.0.4', '192.168.0.5'], '192.168.0.6'), isNull);
    expect(assistLanAddress(['192.168.0.4'], '192.168.1.6'), isNull);
    expect(assistLanAddress([], '192.168.0.6'), isNull);
  });
  test('ignore loopback, link-local and invalid IPv4 candidates', () {
    expect(assistLanAddress(['127.0.0.1'], '127.0.0.2'), isNull);
    expect(assistLanAddress(['169.254.1.1'], '169.254.1.2'), isNull);
    expect(assistLanAddress(['::1', 'bad', '10.0.0.4'], '10.0.0.5'), '10.0.0.4');
    expect(assistLanAddress(['192.168.0.4'], 'bad'), isNull);
  });
  test('connection diagnostics preserve actionable permission errors and stage', () {
    expect(assistOfferError(const FormatException('请开启无障碍'), '读取协助设置'), '请开启无障碍');
    final failed = assistOfferError(const SocketException('failed', osError: OSError('denied', 10013)), '启动协助服务');
    expect(failed, contains('启动协助服务'));
    expect(failed, contains('10013'));
    expect(assistOfferError(TimeoutException('timeout'), '发送协助邀请'), contains('连接超时'));
    expect(assistOfferError(const TlsException('bad certificate'), '启动协助服务'), contains('证书'));
  });
}
