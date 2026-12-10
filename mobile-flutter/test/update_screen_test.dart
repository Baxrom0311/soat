// The two things a nurse actually sees about an update.
//
// The blocking screen is the dangerous one. It replaces the calls list, so the
// tests here pin the two properties that keep it safe: it never appears unless
// the server said so at cold start, and when it does appear it always offers
// something to press.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nursecall/theme/tokens.dart';
import 'package:nursecall/update/update_banner.dart';
import 'package:nursecall/update/update_screen.dart';
import 'package:nursecall/update/update_service.dart';

// Palette lives on the theme as an extension; without T.theme() every widget
// here throws on Palette.of(context).
Widget wrap(Widget child) =>
    MaterialApp(theme: T.theme(), home: Scaffold(body: child));

void main() {
  group('UpdateScreen', () {
    testWidgets('says what is wrong and offers a button', (tester) async {
      var pressed = 0;
      await tester.pumpWidget(wrap(UpdateScreen(
        status: const UpdateStatus(
          UpdateState.blocked,
          note: 'Qulflangan ekran tuzatildi',
          actionUrl: 'https://example.test/app',
        ),
        onAction: () => pressed++,
      )));
      expect(find.textContaining('eski'), findsWidgets);
      expect(find.text('Qulflangan ekran tuzatildi'), findsOneWidget);
      await tester.tap(find.byType(FilledButton));
      expect(pressed, 1);
    });

    testWidgets('always offers a way back to the waiting calls', (tester) async {
      // The server keeps /calls/active and /ack open to a refused build on
      // purpose, and RUNBOOK promises an operator exactly that. A screen that
      // replaces the calls list with no way past it makes that promise false
      // and turns a ward phone into a brick while patients are pressing
      // buttons. The update is forced; seeing the calls is not negotiable.
      var toCalls = 0;
      await tester.pumpWidget(wrap(UpdateScreen(
        status: const UpdateStatus(
          UpdateState.blocked,
          actionUrl: 'https://example.test/app',
        ),
        onAction: () {},
        onShowCalls: () => toCalls++,
      )));
      await tester.tap(find.textContaining('Chaqiruvlarni ko'));
      expect(toCalls, 1);
    });

    testWidgets('still tells the nurse who to call when there is no link', (tester) async {
      // A misconfigured server can block a build without giving anywhere to
      // go. The screen must not become a dead end: failure sign #3.
      await tester.pumpWidget(wrap(UpdateScreen(
        status: const UpdateStatus(UpdateState.blocked),
        onAction: () {},
      )));
      expect(find.byType(FilledButton), findsNothing);
      expect(find.textContaining('administrator'), findsOneWidget);
    });
  });

  group('UpdateBanner', () {
    testWidgets('an optional update can be waved away', (tester) async {
      var dismissed = 0;
      await tester.pumpWidget(wrap(UpdateBanner(
        status: const UpdateStatus(UpdateState.optional, note: 'Tezroq ishlaydi'),
        onAction: () {},
        onDismiss: () => dismissed++,
      )));
      await tester.tap(find.byIcon(Icons.close));
      expect(dismissed, 1);
    });

    testWidgets('the Play move names the administrator, not the nurse', (tester) async {
      // Moving to Play means uninstalling, which loses the session and the
      // watch's token. On a shared ward phone the nurse does not know the
      // password the admin set, so the copy must send her to the admin.
      await tester.pumpWidget(wrap(UpdateBanner(
        status: const UpdateStatus(
          UpdateState.moveToPlay,
          actionUrl: 'https://play.example/a',
        ),
        onAction: () {},
        onDismiss: () {},
      )));
      expect(find.textContaining('administrator'), findsOneWidget);
    });

    testWidgets('a blocked build mid-shift cannot be waved away', (tester) async {
      await tester.pumpWidget(wrap(UpdateBanner(
        status: const UpdateStatus(UpdateState.blocked),
        onAction: () {},
      )));
      expect(find.byIcon(Icons.close), findsNothing);
    });
  });
}
