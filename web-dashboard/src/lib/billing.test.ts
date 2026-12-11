import { describe, expect, it } from 'vitest';
import type { AdminClinic, Plan } from '../api/types';
import { expectedPaymentFor, isAmountMismatchError } from './billing';

const NOW = new Date('2026-06-01T00:00:00Z');

const plan: Plan = {
  id: 7,
  name: 'Standart',
  currency: 'UZS',
  price_per_device_monthly: 100_000,
  price_per_device_annual: 1_000_000,
  min_price_monthly: 250_000,
  min_price_annual: 2_500_000,
  is_active: true,
  created_at: '2026-01-01T00:00:00Z',
};

function clinic(over: Partial<AdminClinic['billing']> = {}): AdminClinic {
  return {
    id: 1,
    name: 'Shifo',
    subscription_status: 'active',
    created_at: '2026-01-01T00:00:00Z',
    staff_count: 0,
    device_count: 4,
    room_count: 0,
    active_calls: 0,
    billing: {
      plan_id: 7,
      plan_name: 'Standart',
      list_price: 400_000,
      effective_price: 400_000,
      custom_price_amount: null,
      currency: 'UZS',
      billing_period_months: 1,
      device_count: 4,
      paid_until: null,
      effective_status: 'active',
      days_until_expiry: null,
      blocked_at: null,
      enforcement_enabled: true,
      suspension_reason: null,
      discount_percent: null,
      discount_months: null,
      discount_ends_at: null,
      ...over,
    },
  };
}

describe('expectedPaymentFor', () => {
  it("uses the server's own figure for the clinic's configured period", () => {
    expect(expectedPaymentFor(clinic({ effective_price: 123 }), [plan], 1, NOW)).toBe(123);
  });

  it('prices an annual payment for a monthly clinic at the annual rate, not the monthly one', () => {
    expect(expectedPaymentFor(clinic(), [plan], 12, NOW)).toBe(4_000_000);
  });

  it('applies the plan minimum of the selected period', () => {
    expect(expectedPaymentFor(clinic({ device_count: 1 }), [plan], 12, NOW)).toBe(2_500_000);
  });

  it('applies a discount that is still running, and ignores one that has ended', () => {
    const running = clinic({ discount_percent: 10, discount_ends_at: '2026-07-01T00:00:00Z' });
    const ended = clinic({ discount_percent: 10, discount_ends_at: '2026-05-01T00:00:00Z' });
    expect(expectedPaymentFor(running, [plan], 12, NOW)).toBe(3_600_000);
    expect(expectedPaymentFor(ended, [plan], 12, NOW)).toBe(4_000_000);
  });

  it('scales a negotiated price by whole periods, and admits when it cannot know', () => {
    const monthlyCustom = clinic({ custom_price_amount: 999, billing_period_months: 1 });
    expect(expectedPaymentFor(monthlyCustom, [plan], 12, NOW)).toBe(11_988);
    const annualCustom = clinic({ custom_price_amount: 999, billing_period_months: 12 });
    expect(expectedPaymentFor(annualCustom, [plan], 1, NOW)).toBeNull();
    expect(expectedPaymentFor(clinic({ plan_id: null }), [plan], 12, NOW)).toBeNull();
  });
});

describe('isAmountMismatchError', () => {
  it('recognises only the amount-mismatch 422', () => {
    expect(isAmountMismatchError(422, 'Summa mos kelmadi: klinika uchun kutilgan summa 5, yuborilgani 4.')).toBe(true);
    expect(isAmountMismatchError(422, "Noto'g'ri ma'lumot — amount: Input should be a valid integer")).toBe(false);
    expect(isAmountMismatchError(409, 'Summa mos kelmadi')).toBe(false);
  });
});
