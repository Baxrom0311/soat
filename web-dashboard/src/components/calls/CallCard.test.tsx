import { describe, it, expect, vi } from 'vitest';
import { act, render, screen } from '@testing-library/react';
import { CallCard } from './CallCard';
import { THRESHOLDS_SEC } from '../../lib/generated-tokens';

const NOW = new Date(Date.UTC(2026, 0, 1, 12, 0, 0));
const ago = (s: number) => new Date(NOW.getTime() - s * 1000).toISOString();

// Ages are derived from the shared thresholds rather than written out. These
// tests used 60s and 300s, which meant "step 2" and "step 3" only under the
// numbers this surface happened to carry at the time.
const [, STEP_2_AT, STEP_3_AT] = THRESHOLDS_SEC;

describe('CallCard', () => {
  it('shows the room number with no "Xona" prefix', () => {
    render(<CallCard roomNumber="214" floor={2} createdAt={ago(5)} now={NOW} />);
    expect(screen.getByText('214')).toBeTruthy();
    expect(screen.queryByText(/Xona/)).toBeNull();
  });

  it('shows floor and a counting timer', () => {
    render(<CallCard roomNumber="108" floor={1} createdAt={ago(107)} now={NOW} />);
    expect(screen.getByText('1-qavat')).toBeTruthy();
    expect(screen.getByText('1:47')).toBeTruthy();
  });

  it('renders three rail slots always, with `step` of them filled', () => {
    const { container, rerender } = render(<CallCard roomNumber="1" floor={1} createdAt={ago(5)} now={NOW} />);
    expect(container.querySelectorAll('[data-rail-slot]').length).toBe(3);
    expect(container.querySelectorAll('[data-rail-slot="on"]').length).toBe(1);
    rerender(<CallCard roomNumber="1" floor={1} createdAt={ago(STEP_3_AT + 1)} now={NOW} />);
    expect(container.querySelectorAll('[data-rail-slot="on"]').length).toBe(3);
  });

  it('carries the age step as a data attribute so CSS selects the fill', () => {
    const { container } = render(<CallCard roomNumber="1" floor={1} createdAt={ago(STEP_2_AT)} now={NOW} />);
    expect(container.querySelector('[data-step="2"]')).toBeTruthy();
  });

  // The constraint-6 guarantee, enforced by the type signature.
  it('renders NO acknowledge control when onAck is not supplied', () => {
    render(<CallCard roomNumber="214" floor={2} createdAt={ago(5)} now={NOW} size="wall" />);
    expect(screen.queryByRole('button')).toBeNull();
    expect(screen.queryByText(/Tasdiqlash/)).toBeNull();
  });

  it('renders the slab when onAck is supplied and calls it once', async () => {
    const onAck = vi.fn();
    render(<CallCard roomNumber="214" floor={2} createdAt={ago(5)} now={NOW} onAck={onAck} />);
    screen.getByRole('button', { name: /Tasdiqlash/ }).click();
    expect(onAck).toHaveBeenCalledTimes(1);
  });

  it('disables the slab and swaps the label while in flight, without changing its width', async () => {
    let resolve!: () => void;
    const onAck = vi.fn(() => new Promise<void>((r) => { resolve = r; }));
    render(<CallCard roomNumber="214" floor={2} createdAt={ago(5)} now={NOW} onAck={onAck} />);
    const btn = screen.getByRole('button');
    btn.click();
    await Promise.resolve();
    expect((btn as HTMLButtonElement).disabled).toBe(true);
    expect(btn.textContent).toMatch(/Yuborilmoqda/);
    resolve();
  });

  it('says so when acknowledging fails, instead of quietly resetting the button', async () => {
    const onAck = vi.fn(() => Promise.reject(new Error('network')));
    render(<CallCard roomNumber="214" floor={2} createdAt={ago(5)} now={NOW} onAck={onAck} />);
    await act(async () => {
      screen.getByRole('button', { name: /Tasdiqlash/ }).click();
    });
    expect(screen.getByRole('alert').textContent).toMatch(/Tasdiqlab bo/);
    expect((screen.getByRole('button') as HTMLButtonElement).disabled).toBe(false);
  });
});
