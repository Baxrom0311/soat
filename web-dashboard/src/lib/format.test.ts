import { describe, expect, it } from 'vitest';
import { fmtDateTime, fmtDay, fmtDuration, roleLabel } from './format';

describe('format', () => {
  it('prints dates with Uzbek month names, whatever the browser locale has', () => {
    const iso = new Date(2026, 11, 8, 20, 48, 3).toISOString();
    expect(fmtDateTime(iso)).toBe('8-dek, 20:48:03');
    expect(fmtDay(iso)).toBe('8-dek 2026');
    expect(fmtDay('not a date')).toBe('—');
  });

  it('prints a duration in the largest sensible units', () => {
    expect(fmtDuration(45)).toBe('45 s');
    expect(fmtDuration(95)).toBe('1 daq 35 s');
    expect(fmtDuration(120)).toBe('2 daq');
    expect(fmtDuration(5448)).toBe('1 soat 30 daq');
  });

  it('names roles in Uzbek and passes an unknown one through', () => {
    expect(roleLabel('nurse')).toBe('Hamshira');
    expect(roleLabel('auditor')).toBe('auditor');
  });
});
