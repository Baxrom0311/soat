/**
 * Dates, durations and role names as the dashboard prints them.
 *
 * Dates are built by hand rather than with toLocaleString(): Chrome ships no Uzbek
 * locale data, so a browser set to Uzbek rendered December as "M12 8" ("2026 M12 8" in
 * the billing screens), and every other browser language printed its own month names
 * into an otherwise Uzbek page.
 */
const MONTHS_SHORT = ['yan', 'fev', 'mar', 'apr', 'may', 'iyn', 'iyl', 'avg', 'sen', 'okt', 'noy', 'dek'];

const pad = (n: number) => String(n).padStart(2, '0');

/** "8-dek, 20:48:23" */
export function fmtDateTime(iso: string): string {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '—';
  return `${d.getDate()}-${MONTHS_SHORT[d.getMonth()]}, ${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`;
}

/** "8-dek 2026" */
export function fmtDay(iso: string): string {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '—';
  return `${d.getDate()}-${MONTHS_SHORT[d.getMonth()]} ${d.getFullYear()}`;
}

/** 45 -> "45 s", 95 -> "1 daq 35 s", 5448 -> "1 soat 30 daq". */
export function fmtDuration(totalSeconds: number): string {
  const sec = Math.max(0, Math.round(totalSeconds));
  if (sec < 60) return `${sec} s`;
  if (sec < 3600) {
    const rest = sec % 60;
    return rest ? `${Math.floor(sec / 60)} daq ${rest} s` : `${Math.floor(sec / 60)} daq`;
  }
  const minutes = Math.floor((sec % 3600) / 60);
  return minutes ? `${Math.floor(sec / 3600)} soat ${minutes} daq` : `${Math.floor(sec / 3600)} soat`;
}

const ROLE_LABEL: Record<string, string> = {
  admin: 'Administrator',
  nurse: 'Hamshira',
  superadmin: 'Superadmin',
};

export function roleLabel(role: string): string {
  return ROLE_LABEL[role] ?? role;
}
