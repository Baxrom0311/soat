// Who this build says it is, and what happens when the native half cannot say.
//
// The stakes are not cosmetic: the Windows, macOS and Linux clients are built
// from this same codebase, this same ApiClient and this same pubspec version
// number, but ship on their own installers at their own pace. If they claimed
// to be the phone, raising the phone's minimum version to force a ward to
// update would also black out the nurses' station PC.

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nursecall/update/app_identity.dart';

void main() {
  group('AppIdentity', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('a desk build identifies itself as desk and carries no version', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final id = await AppIdentity.detect();
      expect(id.client, 'desktop-flutter');
      expect(id.versionCode, isNull);
    });

    test('a channel that answers nothing still yields a usable identity', () async {
      // An older native half, or a platform with no channel at all. Never a
      // crash on launch, and never a version that invites a block.
      final id = await AppIdentity.detect();
      expect(id.versionCode, isNull);
      expect(id.fromPlay, isFalse);
    });

    test('the fallback identity is the desk one, which is never blocked', () {
      expect(AppIdentity.unknown.client, 'desktop-flutter');
      expect(AppIdentity.unknown.versionCode, isNull);
      expect(AppIdentity.unknown.fromPlay, isFalse);
    });
  });
}
