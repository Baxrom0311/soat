import 'package:flutter/material.dart';
// window_manager 0.7 rebuilt itself on nativeapi: `windowManager`,
// `WindowListener` and the rest of the 0.5 API now live behind this import,
// and the new `Window`/`WindowManager` API sits in window_manager.dart.
//
// The bridge rather than the new API, deliberately. What this file does -- a
// minimum size, prevent-close, and pulling focus back while a call rings --
// is already verified on all three desks, and the new API is a different
// shape (synchronous properties, EventRequest for the close veto). The one
// desk that cannot be re-verified here is Windows, which is the one a clinic
// is actually running, so the migration is worth doing on its own, with a
// Windows machine to check it on, rather than smuggled into a version bump.
import 'package:window_manager/legacy.dart';

import '../calls/alarm_service.dart';
import '../theme/tokens.dart';

/// Window behaviour for the desk builds: Windows, macOS and Linux.
///
/// Two rules matter. Closing the window must not quietly stop the alarm: on a
/// phone the push path rings whatever the app is doing; on a PC this process
/// *is* the alarm, so the close button asks first and offers to minimise
/// instead. And while a call is ringing, the window must not just look
/// frontmost -- it must actually hold input focus, or the nurse's first click
/// on Tasdiqlash only re-focuses the window and the tap itself is lost, which
/// reads as the button being unresponsive at the one moment it matters most.
///
/// That second rule is why the blur handler below is not Windows-specific
/// despite having been written for it. Windows' anti-focus-stealing rule is
/// the loudest version of the behaviour, but a Mac click-through and a Linux
/// window manager's focus-follows-mouse lose the same first click in the same
/// way, and window_manager reports blur on all three.
class DesktopWindow with WindowListener {
  DesktopWindow(this.navigatorKey);

  final GlobalKey<NavigatorState> navigatorKey;
  bool _asking = false;

  Future<void> init() async {
    await windowManager.ensureInitialized();
    await windowManager.setTitle('NurseCall');
    // 400x640 was the phone's floor and let the window be dragged down to a
    // width the desk layout cannot draw: the navigation rail is 185px before
    // any call is shown, and below roughly 820 the clinic name and the stat
    // tiles truncate mid-word. Checked against the running Linux build at 480
    // (broken) and 820 (correct).
    await windowManager.setMinimumSize(const Size(820, 600));
    await windowManager.setPreventClose(true);
    windowManager.addListener(this);
  }

  @override
  Future<void> onWindowClose() async {
    final context = navigatorKey.currentContext;
    if (context == null) return windowManager.destroy();
    if (_asking) return;
    _asking = true;
    final quit = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Dasturni yopasizmi?'),
        content: const Text(
          'Yopilsa, bu kompyuter chaqiruvlarda signal bermaydi. '
          'Oyna kichraytirilsa, signal ishlashda davom etadi.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: T.red600),
            child: const Text('Yopish'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Kichraytirish'),
          ),
        ],
      ),
    );
    _asking = false;
    if (quit == true) {
      await windowManager.destroy();
    } else if (quit == false) {
      await windowManager.minimize();
    }
  }

  @override
  Future<void> onWindowBlur() async {
    // setAlwaysOnTop keeps the window visually frontmost, but a click on some
    // other app still takes OS input focus away from it silently -- nothing
    // else notices. If a call is still ringing, pull focus straight back so
    // the very next click lands on the button instead of merely refocusing
    // the window. Harmless on a desktop that was already going to give focus
    // back; the point is the one that would not.
    if (AlarmService.instance.isPlaying) {
      await windowManager.focus();
    }
  }
}
