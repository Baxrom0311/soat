import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nursecall/desktop/desktop.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('every desk OS is a desk build, and no handheld one is', () {
    // This test was once "Windows and only Windows". It is the reason the
    // Linux and macOS builds would have silently behaved like phones -- no
    // chime, no window pulled forward, a watch handshake attempted against
    // nothing -- had the flag not been widened with them.
    for (final p in [
      TargetPlatform.windows,
      TargetPlatform.macOS,
      TargetPlatform.linux,
    ]) {
      debugDefaultTargetPlatformOverride = p;
      expect(isDesktop, isTrue, reason: '$p is a desk');
    }
    for (final p in [
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.fuchsia,
    ]) {
      debugDefaultTargetPlatformOverride = p;
      expect(isDesktop, isFalse, reason: '$p is not a desk');
    }
  });
}
