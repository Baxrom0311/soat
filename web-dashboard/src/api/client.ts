import type {
  AckResponse,
  ActiveCall,
  AdminClinic,
  AdminClinicAdmin,
  AdminDevice,
  AdminDeviceCreateResponse,
  AdminOverview,
  AuthResponse,
  AuthSession,
  BillingPeriodMonths,
  ButtonBinding,
  ClaimDeviceInput,
  ClaimDeviceResponse,
  Clinic,
  ClinicBillingNotice,
  ClinicSelfBilling,
  ContactRequest,
  Device,
  DeviceCreateResponse,
  DiscoveredDevice,
  HistoryCall,
  Payment,
  Plan,
  Room,
  Staff,
  SubscriptionStatus,
  UnassignedSignal,
} from './types';

const TOKEN_KEY = 'nc_token';
const SESSION_KEY = 'nc_session';

export function getToken(): string | null {
  return localStorage.getItem(TOKEN_KEY);
}
export function setToken(token: string): void {
  localStorage.setItem(TOKEN_KEY, token);
}
export function clearToken(): void {
  localStorage.removeItem(TOKEN_KEY);
}

export function getSession(): AuthSession | null {
  try {
    const raw = localStorage.getItem(SESSION_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Partial<AuthSession>;
    // A session written by an older deploy (or truncated) may parse but miss fields;
    // trusting it would route the user into the wrong layout with an undefined role.
    if (typeof parsed.role !== 'string' || typeof parsed.name !== 'string') return null;
    return parsed as AuthSession;
  } catch {
    return null;
  }
}
export function setSession(session: AuthSession): void {
  localStorage.setItem(SESSION_KEY, JSON.stringify(session));
}
export function clearSession(): void {
  localStorage.removeItem(SESSION_KEY);
}

export class ApiError extends Error {
  status: number;
  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

/** Thrown/handled centrally: callers that need 401 to trigger logout listen via `onUnauthorized`. */
let onUnauthorized: (() => void) | null = null;
export function setUnauthorizedHandler(fn: (() => void) | null) {
  onUnauthorized = fn;
}
/** For non-request auth failures (e.g. the WebSocket handshake being rejected with 4401). */
export function triggerUnauthorized(): void {
  clearToken();
  clearSession();
  onUnauthorized?.();
}

/**
 * 402 == this clinic is billing-blocked.
 *
 * The backend only ever returns 402 from clinic MANAGEMENT routes: the alerting path
 * (active calls, ack, the WS stream) and the clinic's own billing screens are
 * deliberately ungated, so an unpaid invoice can never turn into a patient pressing a
 * button and nobody coming. A 402 therefore means "these particular screens are
 * withheld", NOT "the app is over" — this handler only records the blocked FLAG so the
 * UI can show a banner and withhold the management tabs. It must never take the whole
 * app over, and the ApiError is still thrown so the calling tab can render its own
 * inline notice.
 */
let onBlocked: ((blocked: boolean) => void) | null = null;
export function setBlockedHandler(fn: ((blocked: boolean) => void) | null) {
  onBlocked = fn;
}
/** For non-request signals of the same fact (e.g. a WebSocket closed with 4402). */
export function triggerBlocked(blocked = true): void {
  onBlocked?.(blocked);
}

/**
 * Turns whatever the server put in `detail` into one readable line.
 *
 * Our own errors send a string. FastAPI's request validation (422) sends an ARRAY of
 * `{loc, msg, ...}` objects instead, and handing that to `new Error()` printed
 * "[object Object]" in every form that surfaced it.
 */
/**
 * The server words part of its errors in English (other clients match on those exact
 * strings, so they stay as they are there). These are the ones a dashboard user can
 * actually run into; anything not listed is shown as the server sent it.
 */
const SERVER_MESSAGE_UZ: Record<string, string> = {
  'Invalid email or password': "Email yoki parol noto'g'ri",
  'Too many login attempts, try again later':
    "Juda ko'p urinish bo'ldi. Birozdan so'ng qayta urinib ko'ring.",
  'Current password is incorrect': "Joriy parol noto'g'ri",
  'Password must be at least 8 characters': "Parol kamida 8 belgidan iborat bo'lishi kerak",
  'Password must be at most 72 bytes long': 'Parol juda uzun (ko\'pi bilan 72 bayt)',
  'Email already registered': "Bu email allaqachon ro'yxatdan o'tgan",
  'This room number already exists in this clinic': 'Bu raqamli xona klinikada allaqachon bor',
  'device_id already registered': "Bu device_id allaqachon ro'yxatdan o'tgan",
  'device_id: 1-29 ASCII letters, digits, hyphen or underscore':
    "device_id: 1-29 ta lotin harfi, raqam, chiziqcha yoki pastki chiziq bo'lishi kerak",
  'ev1527_code already bound in this clinic': "Bu tugma kodi klinikada allaqachon xonaga bog'langan",
  'Clinic must keep at least one admin': 'Klinikada kamida bitta administrator qolishi kerak',
  'Cannot delete your own account': "O'z hisobingizni o'chira olmaysiz",
  'Call already acknowledged': 'Chaqiruv allaqachon qabul qilingan',
  'Call is outside your assigned floors': 'Bu chaqiruv sizga biriktirilgan qavatda emas',
  'A plan with this name already exists': 'Bunday nomli tarif allaqachon bor',
  'Plan is assigned to clinics — archive it (is_active=false) instead of deleting':
    "Tarif klinikalarga biriktirilgan — o'chirish o'rniga faolsizlantiring",
  'Plan is archived — reactivate it first': 'Tarif arxivlangan — avval uni faollashtiring',
  'Device already claimed': 'Qurilma allaqachon biriktirilgan',
  'Chip already bound to a device': "Bu chip allaqachon qurilmaga bog'langan",
  'Admin role required': 'Bu amal uchun administrator huquqi kerak',
  'Superadmin role required': 'Bu amal uchun superadmin huquqi kerak',
  'Clinic not found': 'Klinika topilmadi',
  'Room not found': 'Xona topilmadi',
  'Device not found': 'Qurilma topilmadi',
  'Discovered device not found': 'Qurilma topilmadi',
  'Staff not found': 'Xodim topilmadi',
  'Plan not found': 'Tarif topilmadi',
  'Button not found': 'Tugma topilmadi',
  'Signal not found': 'Signal topilmadi',
  'Call not found': 'Chaqiruv topilmadi',
};

/** The field names the server's 422 handler prints in front of pydantic's message. */
const FIELD_LABEL_UZ: Record<string, string> = {
  room_number: 'Xona raqami',
  floor: 'Qavat',
  device_id: 'Device ID',
  ev1527_code: 'Tugma kodi',
  email: 'Email',
  name: 'Ism',
  password: 'Parol',
  amount: 'Summa',
};

/**
 * A schema 422 arrives as "<field>: <pydantic's English sentence>". The field name is
 * worth keeping -- it says which input to go back to -- but the sentence is not
 * something a nurse or a clinic admin reads, so the few that a form can actually
 * produce are said in Uzbek. Anything else falls through unchanged.
 */
function formatFieldMessage(detail: string): string | null {
  const match = /^([a-z_]+): (.+)$/s.exec(detail);
  if (!match) return null;
  const label = FIELD_LABEL_UZ[match[1]];
  if (!label) return null;
  // A validator's own ValueError reaches us as "Value error, <text>"; ours are already
  // written in Uzbek, so only the English wrapper is dropped.
  const raw = match[2].replace(/^Value error, /, '');
  const atMost = /^String should have at most (\d+) characters$/.exec(raw);
  if (atMost) return `${label}: eng ko'pi bilan ${atMost[1]} ta belgi bo'lishi kerak`;
  const atLeast = /^String should have at least (\d+) characters?$/.exec(raw);
  if (atLeast) return `${label}: kamida ${atLeast[1]} ta belgi bo'lishi kerak`;
  if (/^Field required$/.test(raw)) return `${label}: to'ldirilishi shart`;
  if (/^Input should be a valid integer/.test(raw)) return `${label}: butun son bo'lishi kerak`;
  return `${label}: ${raw}`;
}

export function formatErrorDetail(detail: unknown, status: number): string {
  // 502-504 with no body is the proxy saying the API itself is not answering.
  const fallback =
    status >= 502 && status <= 504
      ? `Server javob bermayapti (${status}). Birozdan so'ng qayta urinib ko'ring.`
      : `Xato (${status})`;
  if (typeof detail === 'string') {
    if (!detail) return fallback;
    // The 422 for a malformed address is pydantic's own English sentence.
    if (/^email: value is not a valid email address/i.test(detail)) return "Email manzili noto'g'ri";
    const mapped = SERVER_MESSAGE_UZ[detail];
    if (mapped) return mapped;
    return formatFieldMessage(detail) ?? detail;
  }
  if (Array.isArray(detail)) {
    const parts = detail
      .map((item) => {
        if (typeof item === 'string') return item;
        if (item && typeof item === 'object') {
          const { loc, msg } = item as { loc?: unknown; msg?: unknown };
          const field = Array.isArray(loc)
            ? loc.filter((p) => p !== 'body' && p !== 'query' && p !== 'path').join('.')
            : '';
          const text = typeof msg === 'string' ? msg : '';
          if (field && text) return `${field}: ${text}`;
          return text || field;
        }
        return '';
      })
      .filter(Boolean);
    return parts.length ? `Noto'g'ri ma'lumot — ${parts.join('; ')}` : fallback;
  }
  if (detail && typeof detail === 'object') {
    const { msg, message } = detail as { msg?: unknown; message?: unknown };
    if (typeof msg === 'string' && msg) return msg;
    if (typeof message === 'string' && message) return message;
    try {
      return JSON.stringify(detail);
    } catch {
      return fallback;
    }
  }
  return fallback;
}

/**
 * Asks the API whether the stored token is still accepted, with one ungated request.
 *
 * A WebSocket close is a poor witness for "this session is dead": the socket can be
 * closed for reasons that have nothing to do with the token. Before a board wipes its
 * own session and strands itself on the login page, it asks here -- and only an actual
 * 401 counts as proof. Deliberately a bare fetch: it must not trigger the central
 * 401/402 handlers by itself, the caller decides what the answer means.
 */
export async function verifySession(): Promise<'valid' | 'invalid' | 'unknown'> {
  const token = getToken();
  if (!token) return 'invalid';
  try {
    const resp = await fetch('/api/v1/calls/active', {
      headers: { Authorization: `Bearer ${token}` },
    });
    if (resp.status === 401) return 'invalid';
    return resp.ok ? 'valid' : 'unknown';
  } catch {
    return 'unknown';
  }
}

async function request<T>(path: string, opts: RequestInit = {}): Promise<T> {
  const headers: Record<string, string> = {
    'Content-Type': 'application/json',
    ...(opts.headers as Record<string, string> | undefined),
  };
  const token = getToken();
  if (token) headers['Authorization'] = `Bearer ${token}`;

  const resp = await fetch(path, { ...opts, headers });

  // A 401 from login means wrong credentials, not an expired session — it must show
  // the server's message instead of silently wiping the (nonexistent) session.
  // Same for change-password: there the server answers 401 for a wrong CURRENT password.
  // Treating that as a dead session logged a nurse out for a typo, with no message. If
  // the token really has expired, the very next poll says so and logs out as usual.
  const credentialCheck =
    path.startsWith('/api/v1/auth/login') || path.startsWith('/api/v1/auth/change-password');

  if (resp.status === 401 && !credentialCheck) {
    clearToken();
    clearSession();
    onUnauthorized?.();
    throw new ApiError(401, 'Unauthorized');
  }

  if (resp.status === 402) {
    onBlocked?.(true);
    throw new ApiError(402, 'subscription_suspended');
  }

  const isJson = resp.headers.get('content-type')?.includes('application/json');
  const data = isJson ? await resp.json().catch(() => null) : null;

  if (!resp.ok) {
    throw new ApiError(resp.status, formatErrorDetail(data ? data.detail : null, resp.status));
  }
  return data as T;
}

const ADMIN_CLINICS_PAGE_SIZE = 500; // the server's maximum page
const ADMIN_CLINICS_MAX_PAGES = 40; // a runaway-loop guard, not a business limit
/** The server's maximum for GET /contact-requests, which cannot be paged past. */
export const CONTACT_REQUESTS_LIMIT = 500;

export const api = {
  login: (email: string, password: string) =>
    request<AuthResponse>('/api/v1/auth/login', {
      method: 'POST',
      body: JSON.stringify({ email, password }),
    }),

  getClinic: () => request<Clinic>('/api/v1/clinic/me'),

  // ---- Clinic-facing billing (works while the clinic is BLOCKED) ----
  /** Clinic ADMIN only — carries the clinic's prices. */
  getClinicBilling: () => request<ClinicSelfBilling>('/api/v1/clinic/billing'),
  /** Any clinic member, nurses included: no financial data, just the warn/blocked flags. */
  getClinicBillingNotice: () => request<ClinicBillingNotice>('/api/v1/clinic/billing-notice'),

  getStaff: () => request<Staff[]>('/api/v1/staff'),
  createStaff: (input: { email: string; password: string; role: string; name: string; floors: number[] }) =>
    request<Staff>('/api/v1/staff', { method: 'POST', body: JSON.stringify(input) }),
  updateStaff: (
    staffId: number,
    input: Partial<{ name: string; email: string; role: string; password: string; floors: number[] }>
  ) => request<Staff>(`/api/v1/staff/${staffId}`, { method: 'PATCH', body: JSON.stringify(input) }),
  deleteStaff: (staffId: number) => request<void>(`/api/v1/staff/${staffId}`, { method: 'DELETE' }),

  changePassword: (currentPassword: string, newPassword: string) =>
    request<void>('/api/v1/auth/change-password', {
      method: 'POST',
      body: JSON.stringify({ current_password: currentPassword, new_password: newPassword }),
    }),

  getRooms: () => request<Room[]>('/api/v1/rooms'),
  createRoom: (input: { room_number: string; floor: number }) =>
    request<Room>('/api/v1/rooms', { method: 'POST', body: JSON.stringify(input) }),
  updateRoom: (roomId: number, input: Partial<{ room_number: string; floor: number }>) =>
    request<Room>(`/api/v1/rooms/${roomId}`, { method: 'PATCH', body: JSON.stringify(input) }),
  deleteRoom: (roomId: number) =>
    request<void>(`/api/v1/rooms/${roomId}`, { method: 'DELETE' }),

  getDevices: () => request<Device[]>('/api/v1/devices'),
  createDevice: (input: { device_id: string; floor: number }) =>
    request<DeviceCreateResponse>('/api/v1/devices', {
      method: 'POST',
      body: JSON.stringify(input),
    }),
  updateDevice: (devicePk: number, input: { floor: number }) =>
    request<Device>(`/api/v1/devices/${devicePk}`, { method: 'PATCH', body: JSON.stringify(input) }),
  deleteDevice: (devicePk: number) =>
    request<void>(`/api/v1/devices/${devicePk}`, { method: 'DELETE' }),

  getButtons: () => request<ButtonBinding[]>('/api/v1/buttons'),
  createButton: (input: { ev1527_code: string; room_id: number }) =>
    request<ButtonBinding>('/api/v1/buttons', { method: 'POST', body: JSON.stringify(input) }),
  updateButton: (id: number, input: { room_id: number }) =>
    request<ButtonBinding>(`/api/v1/buttons/${id}`, { method: 'PATCH', body: JSON.stringify(input) }),
  deleteButton: (id: number) => request<void>(`/api/v1/buttons/${id}`, { method: 'DELETE' }),

  getUnassignedSignals: () => request<UnassignedSignal[]>('/api/v1/unassigned-signals'),
  deleteUnassignedSignal: (id: number) => request<void>(`/api/v1/unassigned-signals/${id}`, { method: 'DELETE' }),
  clearAllUnassignedSignals: () => request<void>('/api/v1/unassigned-signals', { method: 'DELETE' }),

  getActiveCalls: () => request<ActiveCall[]>('/api/v1/calls/active'),
  getCallHistory: (limit = 50) => request<HistoryCall[]>(`/api/v1/calls/history?limit=${limit}`),
  ackCall: (callId: number, acknowledged_by?: string) =>
    request<AckResponse>(`/api/v1/calls/${callId}/ack`, {
      method: 'POST',
      body: JSON.stringify(acknowledged_by ? { acknowledged_by } : {}),
    }),

  getAdminOverview: () => request<AdminOverview>('/api/v1/admin/overview'),
  /** Every clinic, not just the first page: the server caps one page (default 100), and
   *  a clinic that fell off the end could be neither managed nor picked in a selector. */
  getAdminClinics: async () => {
    const all: AdminClinic[] = [];
    for (let page = 0; page < ADMIN_CLINICS_MAX_PAGES; page += 1) {
      const batch = await request<AdminClinic[]>(
        `/api/v1/admin/clinics?limit=${ADMIN_CLINICS_PAGE_SIZE}&offset=${all.length}`
      );
      all.push(...batch);
      if (batch.length < ADMIN_CLINICS_PAGE_SIZE) break;
    }
    return all;
  },
  createAdminClinic: (input: { name: string }) =>
    request<AdminClinic>('/api/v1/admin/clinics', { method: 'POST', body: JSON.stringify(input) }),
  updateAdminClinic: (
    clinicId: number,
    input: {
      name?: string;
      subscription_status?: SubscriptionStatus;
      plan_id?: number;
      clear_plan?: boolean;
      custom_price_amount?: number;
      clear_custom_price?: boolean;
      billing_period_months?: BillingPeriodMonths;
      // A discount is one deal, not three fields: percent + months go together, and
      // clear_discount removes the whole thing.
      discount_percent?: number;
      discount_months?: number;
      clear_discount?: boolean;
      enforcement_enabled?: boolean;
    }
  ) =>
    request<AdminClinic>(`/api/v1/admin/clinics/${clinicId}`, {
      method: 'PATCH',
      body: JSON.stringify(input),
    }),
  /** Ends a trial: trial → active, and stamps paid_until. 409 if not on trial. */
  startBilling: (clinicId: number) =>
    request<AdminClinic>(`/api/v1/admin/clinics/${clinicId}/start-billing`, { method: 'POST' }),

  // ---- Plans (tariff rejalari) ----
  getPlans: () => request<Plan[]>('/api/v1/admin/plans'),
  createPlan: (input: {
    name: string;
    currency?: string;
    price_per_device_monthly: number;
    price_per_device_annual: number;
    min_price_monthly?: number;
    min_price_annual?: number;
  }) => request<Plan>('/api/v1/admin/plans', { method: 'POST', body: JSON.stringify(input) }),
  updatePlan: (
    planId: number,
    input: Partial<{
      name: string;
      currency: string;
      price_per_device_monthly: number;
      price_per_device_annual: number;
      min_price_monthly: number;
      min_price_annual: number;
      is_active: boolean;
    }>
  ) => request<Plan>(`/api/v1/admin/plans/${planId}`, { method: 'PATCH', body: JSON.stringify(input) }),
  deletePlan: (planId: number) => request<void>(`/api/v1/admin/plans/${planId}`, { method: 'DELETE' }),

  // ---- Payments (to'lovlar) ----
  getClinicPayments: (clinicId: number) =>
    request<Payment[]>(`/api/v1/admin/clinics/${clinicId}/payments`),
  recordPayment: (
    clinicId: number,
    input: {
      amount: number;
      /** Omitted == use the clinic's own configured billing period. */
      period_months?: number;
      note?: string;
      idempotency_key?: string;
      /** Only set after the operator has been shown the 422 and affirmed the figure. */
      allow_amount_mismatch?: boolean;
    }
  ) =>
    request<Payment>(`/api/v1/admin/clinics/${clinicId}/payments`, {
      method: 'POST',
      body: JSON.stringify(input),
    }),
  createClinicAdmin: (clinicId: number, input: { email: string; password: string; name: string }) =>
    request<AdminClinicAdmin>(`/api/v1/admin/clinics/${clinicId}/admins`, {
      method: 'POST',
      body: JSON.stringify(input),
    }),
  getClinicStaff: (clinicId: number) => request<Staff[]>(`/api/v1/admin/clinics/${clinicId}/staff`),
  resetStaffPassword: (clinicId: number, staffId: number) =>
    request<{ new_password: string }>(
      `/api/v1/admin/clinics/${clinicId}/staff/${staffId}/reset-password`,
      { method: 'POST' }
    ),
  getAdminDevices: (clinicId?: number) =>
    request<AdminDevice[]>(
      clinicId ? `/api/v1/admin/devices?clinic_id=${clinicId}` : '/api/v1/admin/devices'
    ),
  createAdminDevice: (input: { clinic_id: number; device_id: string; floor: number }) =>
    request<AdminDeviceCreateResponse>('/api/v1/admin/devices', {
      method: 'POST',
      body: JSON.stringify(input),
    }),
  updateAdminDevice: (devicePk: number, input: { floor: number }) =>
    request<AdminDevice>(`/api/v1/admin/devices/${devicePk}`, {
      method: 'PATCH',
      body: JSON.stringify(input),
    }),
  deleteAdminDevice: (devicePk: number) =>
    request<void>(`/api/v1/admin/devices/${devicePk}`, { method: 'DELETE' }),

  // ---- Contact requests (landing sahifadagi so'rovlar) ----
  /** The route has no offset, so this asks for the largest page the server allows; the
   *  tab says so when the list comes back full (see CONTACT_REQUESTS_LIMIT). */
  getContactRequests: () =>
    request<ContactRequest[]>(`/api/v1/contact-requests?limit=${CONTACT_REQUESTS_LIMIT}`),
  markContactRequestHandled: (id: number) =>
    request<ContactRequest>(`/api/v1/contact-requests/${id}/handled`, { method: 'POST' }),

  getDiscoveredDevices: () => request<DiscoveredDevice[]>('/api/v1/admin/discovered-devices'),
  claimDiscoveredDevice: (chipId: string, input: ClaimDeviceInput) =>
    request<ClaimDeviceResponse>(`/api/v1/admin/discovered-devices/${chipId}/claim`, {
      method: 'POST',
      body: JSON.stringify(input),
    }),
};

export function decodeJwtPayload<T = Record<string, unknown>>(token: string): T | null {
  try {
    const b64 = token.split('.')[1].replace(/-/g, '+').replace(/_/g, '/');
    const json = decodeURIComponent(
      atob(b64)
        .split('')
        .map((c) => '%' + c.charCodeAt(0).toString(16).padStart(2, '0'))
        .join('')
    );
    return JSON.parse(json) as T;
  } catch {
    return null;
  }
}

/**
 * Opens the printable bill (GET /api/v1/clinic/bill) in a new window.
 *
 * The route is bearer-authenticated and returns raw HTML, so a plain `<a href>` would
 * arrive without the Authorization header and 401. Instead we fetch it ourselves, wrap
 * the HTML in a Blob and hand the browser a blob: URL — which the new window can render
 * (and the user can print or save) with no further request to the API.
 */
export async function openClinicBill(): Promise<void> {
  const token = getToken();
  const resp = await fetch('/api/v1/clinic/bill', {
    headers: token ? { Authorization: `Bearer ${token}` } : {},
  });
  if (!resp.ok) {
    throw new ApiError(resp.status, `Hisobni olib bo'lmadi (${resp.status})`);
  }
  const html = await resp.text();
  const url = URL.createObjectURL(new Blob([html], { type: 'text/html' }));
  const win = window.open(url, '_blank');
  if (!win) {
    URL.revokeObjectURL(url);
    throw new ApiError(0, "Brauzer yangi oynani bloklab qo'ydi — pop-up'ga ruxsat bering.");
  }
  // Revoking immediately can race the new window's own load in some browsers; give it
  // a moment, then release so a long session doesn't accumulate blob URLs.
  window.setTimeout(() => URL.revokeObjectURL(url), 60_000);
}

/** The socket URL carries NO credential. The token goes in the subprotocol instead
 *  (see wsProtocols): a query string is written verbatim into uvicorn's and nginx's
 *  access logs, which had left months of live session tokens sitting in plaintext. */
export function wsUrl(): string {
  const proto = window.location.protocol === 'https:' ? 'wss' : 'ws';
  return `${proto}://${window.location.host}/ws/calls`;
}

/** Passed as the WebSocket subprotocol list; the server reads element 1 as the JWT and
 *  echoes "bearer" back. Subprotocol values are not logged by either proxy layer. */
export function wsProtocols(token: string): string[] {
  return ['bearer', token];
}
