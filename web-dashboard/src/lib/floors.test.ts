import { describe, expect, it } from 'vitest';
import { parseFloors } from './floors';

const floors = (text: string) => {
  const r = parseFloors(text);
  return r.ok ? r.floors : r.error;
};

describe('parseFloors', () => {
  it('reads a comma- or space-separated list, sorted and de-duplicated', () => {
    expect(floors('2, 1 3,2')).toEqual([1, 2, 3]);
  });

  it('treats an empty field as "unrestricted"', () => {
    expect(floors('')).toEqual([]);
    expect(floors('  ')).toEqual([]);
  });

  it('expands ranges instead of keeping only their first number', () => {
    expect(floors('1-3')).toEqual([1, 2, 3]);
    expect(floors('1 - 3, 5')).toEqual([1, 2, 3, 5]);
  });

  it('rejects unreadable input rather than silently meaning "every floor"', () => {
    expect(parseFloors('ikkinchi').ok).toBe(false);
    expect(parseFloors('1, ikki').ok).toBe(false);
    expect(parseFloors('1.5').ok).toBe(false);
    expect(parseFloors('-2').ok).toBe(false);
  });

  it('rejects a reversed or absurdly wide range', () => {
    expect(parseFloors('3-1').ok).toBe(false);
    expect(parseFloors('1-300').ok).toBe(false);
  });
});
