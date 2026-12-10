import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'update_service.dart';

/// Shown instead of the calls list when the server has refused this build.
///
/// Only ever on a cold start, and only when the server said so -- never on a
/// network failure, and never over a session already in progress. The rule it
/// exists under is that it must not be possible for this screen to cover a
/// patient's waiting call.
class UpdateScreen extends StatelessWidget {
  const UpdateScreen({
    super.key,
    required this.status,
    required this.onAction,
    this.onShowCalls,
  });

  final UpdateStatus status;
  final VoidCallback onAction;

  /// Goes to the calls list anyway.
  ///
  /// Not a loophole. The server keeps the alerting path open to a refused
  /// build deliberately -- listing active calls and acknowledging one are the
  /// two things it will still serve -- so a screen with no way past it would
  /// take away the one capability that was carefully preserved, and turn a
  /// ward phone into a brick while patients are pressing buttons. Everything
  /// else stays refused by the server, which is where the force belongs.
  final VoidCallback? onShowCalls;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Scaffold(
      backgroundColor: p.page,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(Icons.system_update, size: 56, color: p.accent),
                const SizedBox(height: 20),
                Text(
                  'Ilovaning bu versiyasi juda eski',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    color: p.text1,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Server bu versiya bilan ishlashni to‘xtatdi. Chaqiruvlar '
                  'hali ham keladi, lekin qolgan hamma narsa uchun ilovani '
                  'yangilash kerak.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14.5, height: 1.45, color: p.text2),
                ),
                if (status.note.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  Container(
                    padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
                    decoration: BoxDecoration(
                      color: p.bannerBg(p.accent),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      status.note,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13.5, color: p.text1),
                    ),
                  ),
                ],
                const SizedBox(height: 26),
                // No URL means no button. An button that goes nowhere is the
                // dead end this screen must never become, so the fallback is
                // a sentence naming who can actually help.
                if (status.actionUrl.isNotEmpty)
                  FilledButton.icon(
                    onPressed: onAction,
                    icon: const Icon(Icons.download),
                    label: const Text('Yangi versiyani o‘rnatish'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(50),
                    ),
                  )
                else
                  Text(
                    'Yangilashni klinika administratoriga ayting — yuklab '
                    'olish havolasi hozir mavjud emas.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13.5, height: 1.45, color: p.text2),
                  ),
                if (onShowCalls != null) ...[
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: onShowCalls,
                    child: Text(
                      'Chaqiruvlarni ko‘rish',
                      style: TextStyle(fontSize: 14.5, color: p.text2),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
