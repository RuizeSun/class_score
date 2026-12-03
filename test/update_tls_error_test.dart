import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:class_score/services/update_service.dart';

HandshakeException _handshake(String osMessage) => HandshakeException(
      'Handshake error in client',
      OSError(osMessage, 0),
    );

void main() {
  group('UpdateService.describeHandshake', () {
    test('自签证书链 = 被中间人替换证书，要直说', () {
      final text = UpdateService.describeHandshake(_handshake(
        'CERTIFICATE_VERIFY_FAILED: '
        'self signed certificate in certificate chain(handshake.cc:319)',
      ));
      expect(text, contains('自签证书'));
      expect(text, contains('中间人'));
      expect(text, contains('原始信息'));
      // 业务侧要能看出「不是断网」
      expect(text, contains('不是断网'));
    });

    test('域名不符', () {
      final text = UpdateService.describeHandshake(
        _handshake('CERTIFICATE_VERIFY_FAILED: Hostname mismatch(handshake.cc:319)'),
      );
      expect(text, contains('域名'));
    });

    test('未知签发者 / 缺根证书', () {
      final text = UpdateService.describeHandshake(_handshake(
        'CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate',
      ));
      expect(text, contains('根证书'));
    });

    test('其它握手失败也给出可读原因，不吞掉原始信息', () {
      final text = UpdateService.describeHandshake(_handshake('some unexpected thing'));
      expect(text, contains('TLS 证书校验失败'));
      expect(text, contains('some unexpected thing'));
    });

    test('没有 OS 错误时退回 message 文案', () {
      final text = UpdateService.describeHandshake(
        HandshakeException('Handshake error in client'),
      );
      expect(text, contains('Handshake error in client'));
    });
  });
}
