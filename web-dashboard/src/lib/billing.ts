import type { AdminClinic, Plan } from '../api/types';

/**
 * What one payment covering `periodMonths` should amount to for this clinic.
 *
 * For the clinic's own configured period the server has already worked it out
 * (billing.effective_price) and that figure is used untouched. For any OTHER period --
 * the vendor taking an annual payment from a monthly clinic, say -- it is recomputed
 * here the way server/app/core/billing.py does: the negotiated price scaled to whole
 * multiples of the configured period, else per-device rate x receivers floored at the
 * plan minimum (whole years at the annual rate, the rest monthly), then the promotional
 * discount while it is running.
 *
 * This only decides what the payment form PREFILLS and displays. The server still
 * checks the amount against its own figure, so if the two ever disagree the operator is
 * asked, not silently overruled. Returns null when it cannot be known (no plan and no
 * negotiated price).
 */
export function expectedPaymentFor(
  clinic: AdminClinic,
  plans: Plan[],
  periodMonths: number,
  now: Date = new Date()
): number | null {
  const b = clinic.billing;
  if (periodMonths === b.billing_period_months) return b.effective_price;

  let base: number;
  if (b.custom_price_amount !== null) {
    // A negotiated price is a price for the CONFIGURED period: it scales to whole
    // multiples of that period and is undefined for anything else (the server then
    // checks nothing either).
    const periods = periodMonths / b.billing_period_months;
    if (!Number.isInteger(periods) || periods < 1) return null;
    base = b.custom_price_amount * periods;
  } else {
    const plan = plans.find((p) => p.id === b.plan_id);
    if (!plan) return null;
    // Whole years at the annual rate, the remaining months at the monthly rate, each
    // floored at its own minimum -- price_for_period in server/app/core/billing.py.
    const devices = Math.max(b.device_count, 0);
    const years = Math.floor(periodMonths / 12);
    const rest = periodMonths % 12;
    const annual = Math.max(plan.price_per_device_annual * devices, plan.min_price_annual);
    const monthly = Math.max(plan.price_per_device_monthly * devices, plan.min_price_monthly);
    base = annual * years + monthly * rest;
  }

  const discounted =
    b.discount_percent !== null &&
    b.discount_percent > 0 &&
    b.discount_ends_at !== null &&
    now.getTime() < new Date(b.discount_ends_at).getTime();
  return discounted ? base - Math.floor((base * (b.discount_percent as number)) / 100) : base;
}

/** The server's amount-mismatch 422, as opposed to any other 422 (a malformed field).
 *  Only this one may be answered with "record it anyway". */
export function isAmountMismatchError(status: number, message: string): boolean {
  return status === 422 && /summa mos kelmadi|allow_amount_mismatch/i.test(message);
}
