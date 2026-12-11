import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'update_service.dart';

/// The line above the calls list when there is something to say about this
/// build but no reason to stop the nurse working.
///
/// Three cases, in rising severity: a newer release exists, this install needs
/// to move to Play, and -- the one that cannot be dismissed -- the server has
/// already refused this build but the nurse is mid-shift, so the calls stay on
/// screen and only the warning is added.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({
    super.key,
    required this.status,
    required this.onAction,
    this.onDismiss,
  });

  final UpdateStatus status;
  final VoidCallback onAction;

  /// Null for a state that may not be waved away.
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final (ink, icon, text) = switch (status.state) {
      UpdateState.blocked => (
        p.dangerInk,
        Icons.error_outline,
        'Ilovaning bu versiyasi juda eski. Chaqiruvlar hozircha keladi, '
            'lekin ilovani tezroq yangilash kerak.',
      ),
      // Moving to Play means uninstalling first, because the store copy is
      // signed with a different key. That loses the saved session and the
      // watch's token, and on a shared ward phone the nurse does not know
      // the password the admin set -- so the copy sends her to the admin
      // rather than pretending this is a one-tap job.
      UpdateState.moveToPlay => (
        p.accent,
        Icons.shop_outlined,
        'Ilova Play Market’ga ko‘chdi. O‘tish uchun eski ilovani o‘chirib, '
            'Play’dan o‘rnatish kerak — buni klinika administratori bilan '
            'qiling, chunki keyin tizimga qaytadan kirish talab qilinadi.',
      ),
      UpdateState.optional => (
        p.accent,
        Icons.system_update,
        status.note.isEmpty
            ? 'Ilovaning yangi versiyasi chiqdi.'
            : 'Yangi versiya: ${status.note}',
      ),
      UpdateState.ok => (p.accent, Icons.check, ''),
    };
    if (text.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      decoration: BoxDecoration(
        color: p.bannerBg(ink),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: ink.withValues(alpha: 0.45)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 19, color: ink),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: TextStyle(fontSize: 12.5, height: 1.4, color: p.text1)),
                if (status.actionUrl.isNotEmpty)
                  TextButton(
                    onPressed: onAction,
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(
                      status.state == UpdateState.moveToPlay
                          ? 'Play Market’da ochish'
                          : 'Yangilash',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: ink),
                    ),
                  ),
              ],
            ),
          ),
          if (onDismiss != null)
            IconButton(
              onPressed: onDismiss,
              icon: const Icon(Icons.close, size: 18),
              color: p.text3,
              tooltip: 'Yopish',
            ),
        ],
      ),
    );
  }
}
