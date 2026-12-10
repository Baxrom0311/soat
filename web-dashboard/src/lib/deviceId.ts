/** The server's rule for a receiver's device_id (schemas/device.py: 1-29 characters of
 *  A-Z a-z 0-9 _ -). Mirrored on the inputs so a name with a space or a dot is stopped
 *  in the form, with a sentence, instead of coming back as a validation error. */
export const DEVICE_ID_MAX_LENGTH = 29;
export const DEVICE_ID_PATTERN = '[A-Za-z0-9_\\-]+';
export const DEVICE_ID_HINT =
  "Faqat lotin harflari, raqamlar, '-' va '_' — bo'sh joysiz, ko'pi bilan 29 belgi";

const DEVICE_ID_RE = /^[A-Za-z0-9_-]{1,29}$/;

export function isValidDeviceId(value: string): boolean {
  return DEVICE_ID_RE.test(value);
}
