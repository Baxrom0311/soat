import 'package:flutter/foundation.dart';

/// True on a desk build: a PC at the nurses' station rather than a phone in a
/// pocket. Windows, macOS and Linux all answer yes.
///
/// It used to mean Windows alone, because Windows was the only desk the clinics
/// had. That turned out to be the wrong thing to encode: the behaviour this
/// flag switches on has nothing to do with Windows and everything to do with
/// sitting on a desk, so a clinic with a Linux reception machine or a Mac in
/// the head nurse's office got the phone build's assumptions and no chime.
///
/// The differences that follow from it are few but load-bearing. There is no
/// push (Firebase Messaging exists on none of the three), so the live socket
/// and the poll are the only way a call arrives, and they must keep running
/// while the window is minimised. There is no foreground service, so the app
/// plays the chime itself. And there is no watch to pair with.
///
/// Read from [defaultTargetPlatform] rather than `dart:io` so a test can switch
/// it with `debugDefaultTargetPlatformOverride`.
bool get isDesktop =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux);
