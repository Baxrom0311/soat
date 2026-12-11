/// How a room is named on screen.
///
/// `room_number` is free text on the server — no length limit, no trimming, no
/// format. A production dump of real clinics has `101`, `VIP 1`, but also
/// `306- xona`, `314-xona ` (trailing space) and `Reanimatsiya-12A`. The app
/// used to write `'${room.roomNumber}-xona'` in five places, which turned those
/// last ones into `306- xona-xona` and `314-xona -xona` on the history list and
/// in the delete confirmation.
///
/// So the suffix is appended here, once, and only when the clinic has not
/// already typed it.
library;

/// The room number with its surrounding whitespace gone. Use this wherever the
/// bare number is drawn (the call card's headline, the pairing grid).
String roomNumberText(String roomNumber) => roomNumber.trim();

/// The room number as a label — `101` becomes `101-xona`, while `306- xona`
/// and `314-xona ` are already labelled and are only tidied.
String roomLabel(String roomNumber) {
  final n = roomNumberText(roomNumber);
  if (n.isEmpty) return 'Xona';
  // Case-folded, because the clinic types it by hand: `Xona`, `XONA`, `xona`.
  return n.toLowerCase().endsWith('xona') ? n : '$n-xona';
}
