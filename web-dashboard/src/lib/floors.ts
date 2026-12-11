/** Parses the "which floors" text field of the staff form.
 *
 *  An EMPTY list means "unrestricted -- every floor", so this parser must never arrive
 *  at an empty list by accident. The previous version silently dropped anything it
 *  could not read: typing "ikkinchi" produced [] and quietly gave the nurse the whole
 *  building, and "1-3" produced [1]. Unreadable input is now an error the form shows,
 *  and a range means what it says.
 */
export type FloorsParse = { ok: true; floors: number[] } | { ok: false; error: string };

/** A range wider than this is a typo (e.g. "1-300"), not a building. */
const MAX_RANGE_SPAN = 100;

export function parseFloors(text: string): FloorsParse {
  const seen = new Set<number>();
  // "1 - 3" is one range, not three tokens: close up the dash before splitting.
  const normalized = text.replace(/\s*[-–—]\s*/g, '-');
  for (const part of normalized.split(/[,;\s]+/)) {
    if (part === '') continue;
    if (/^\d+$/.test(part)) {
      seen.add(Number(part));
      continue;
    }
    const range = /^(\d+)-(\d+)$/.exec(part);
    if (range) {
      const from = Number(range[1]);
      const to = Number(range[2]);
      if (from > to) {
        return { ok: false, error: `Qavat oralig'i noto'g'ri: "${part}" (kichigidan kattasiga yozing)` };
      }
      if (to - from > MAX_RANGE_SPAN) {
        return { ok: false, error: `Qavat oralig'i juda katta: "${part}"` };
      }
      for (let f = from; f <= to; f += 1) seen.add(f);
      continue;
    }
    return {
      ok: false,
      error: `Qavatni tushunib bo'lmadi: "${part}". Raqam yozing, masalan: 1, 2 yoki 1-3`,
    };
  }
  return { ok: true, floors: Array.from(seen).sort((a, b) => a - b) };
}
