import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import {
  api,
  ApiError,
  formatErrorDetail,
  setToken,
  setUnauthorizedHandler,
  verifySession,
} from './client';

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

const fetchMock = vi.fn();
const onUnauthorized = vi.fn();

// An in-memory stand-in: the Node this runs under ships its own `localStorage` global
// that is undefined without a backing file, and it shadows jsdom's.
function memoryStorage(): Storage {
  const data = new Map<string, string>();
  return {
    get length() {
      return data.size;
    },
    clear: () => data.clear(),
    getItem: (k: string) => data.get(k) ?? null,
    key: (i: number) => Array.from(data.keys())[i] ?? null,
    removeItem: (k: string) => void data.delete(k),
    setItem: (k: string, v: string) => void data.set(k, String(v)),
  };
}

beforeEach(() => {
  vi.stubGlobal('localStorage', memoryStorage());
  setToken('tok');
  fetchMock.mockReset();
  onUnauthorized.mockReset();
  vi.stubGlobal('fetch', fetchMock);
  setUnauthorizedHandler(onUnauthorized);
});

afterEach(() => {
  setUnauthorizedHandler(null);
  vi.unstubAllGlobals();
});

describe('formatErrorDetail', () => {
  it('passes an unknown string detail through', () => {
    expect(formatErrorDetail("Chegirma muddati kamida 1 oy bo'lishi kerak", 422)).toBe(
      "Chegirma muddati kamida 1 oy bo'lishi kerak"
    );
  });

  it("shows the server's English errors in Uzbek", () => {
    expect(formatErrorDetail('Email already registered', 409)).toBe("Bu email allaqachon ro'yxatdan o'tgan");
    expect(formatErrorDetail('Invalid email or password', 401)).toBe("Email yoki parol noto'g'ri");
    expect(formatErrorDetail('Too many login attempts, try again later', 429)).not.toMatch(/login attempts/);
    expect(
      formatErrorDetail('email: value is not a valid email address: The part after the @-sign is reserved', 422)
    ).toBe("Email manzili noto'g'ri");
  });

  it('says a schema 422 in Uzbek, keeping the field it is about', () => {
    expect(formatErrorDetail('room_number: String should have at most 16 characters', 422)).toBe(
      "Xona raqami: eng ko'pi bilan 16 ta belgi bo'lishi kerak"
    );
    expect(formatErrorDetail("room_number: Value error, Xona raqami bo'sh bo'lmasligi kerak", 422)).toBe(
      "Xona raqami: Xona raqami bo'sh bo'lmasligi kerak"
    );
    expect(formatErrorDetail('floor: Input should be a valid integer', 422)).toBe(
      "Qavat: butun son bo'lishi kerak"
    );
    // A field with no Uzbek label is left exactly as the server worded it.
    expect(formatErrorDetail('allow_amount_mismatch: Field required', 422)).toBe(
      'allow_amount_mismatch: Field required'
    );
  });

  it('turns a FastAPI validation array into a sentence, never "[object Object]"', () => {
    const detail = [
      { type: 'value_error', loc: ['body', 'email'], msg: 'value is not a valid email address' },
      { type: 'string_pattern_mismatch', loc: ['body', 'device_id'], msg: 'String should match pattern' },
    ];
    const text = formatErrorDetail(detail, 422);
    expect(text).not.toContain('[object Object]');
    expect(text).toContain('email: value is not a valid email address');
    expect(text).toContain('device_id: String should match pattern');
  });

  it('copes with an object detail and with no detail at all', () => {
    expect(formatErrorDetail({ msg: 'nope' }, 400)).toBe('nope');
    expect(formatErrorDetail({ code: 7 }, 400)).toBe('{"code":7}');
    expect(formatErrorDetail(null, 500)).toBe('Xato (500)');
    // The proxy answering for a dead API is not an anonymous error code.
    expect(formatErrorDetail(null, 502)).toContain('Server javob bermayapti');
    expect(formatErrorDetail([], 422)).toBe('Xato (422)');
  });
});

describe('request', () => {
  it('surfaces a validation 422 as a readable ApiError message', async () => {
    fetchMock.mockResolvedValue(
      jsonResponse(422, { detail: [{ loc: ['body', 'amount'], msg: 'Input should be a valid integer' }] })
    );
    const err = await api.createRoom({ room_number: '1', floor: 1 }).catch((e: unknown) => e);
    expect(err).toBeInstanceOf(ApiError);
    expect((err as ApiError).message).toContain('amount: Input should be a valid integer');
  });

  it('a 401 from change-password is a wrong password, not a dead session', async () => {
    fetchMock.mockResolvedValue(jsonResponse(401, { detail: 'Current password is incorrect' }));
    const err = await api.changePassword('wrong', 'new-password').catch((e: unknown) => e);
    expect((err as ApiError).status).toBe(401);
    expect(onUnauthorized).not.toHaveBeenCalled();
    expect(localStorage.getItem('nc_token')).toBe('tok');
  });

  it('a 401 from any other route still ends the session', async () => {
    fetchMock.mockResolvedValue(jsonResponse(401, { detail: 'Invalid or expired token' }));
    await api.getRooms().catch(() => {});
    expect(onUnauthorized).toHaveBeenCalledTimes(1);
    expect(localStorage.getItem('nc_token')).toBeNull();
  });

  it('getAdminClinics keeps asking until a short page, so clinic 501 is not lost', async () => {
    const page = (n: number, from: number) => Array.from({ length: n }, (_, i) => ({ id: from + i }));
    fetchMock
      .mockResolvedValueOnce(jsonResponse(200, page(500, 0)))
      .mockResolvedValueOnce(jsonResponse(200, page(3, 500)));
    const clinics = await api.getAdminClinics();
    expect(clinics).toHaveLength(503);
    expect(String(fetchMock.mock.calls[0][0])).toContain('offset=0');
    expect(String(fetchMock.mock.calls[1][0])).toContain('offset=500');
  });
});

describe('verifySession', () => {
  it('reports invalid only for a real 401, and never touches the session itself', async () => {
    fetchMock.mockResolvedValue(new Response('', { status: 401 }));
    expect(await verifySession()).toBe('invalid');
    fetchMock.mockResolvedValue(jsonResponse(200, []));
    expect(await verifySession()).toBe('valid');
    fetchMock.mockResolvedValue(new Response('', { status: 503 }));
    expect(await verifySession()).toBe('unknown');
    fetchMock.mockRejectedValue(new TypeError('Failed to fetch'));
    expect(await verifySession()).toBe('unknown');
    expect(onUnauthorized).not.toHaveBeenCalled();
    expect(localStorage.getItem('nc_token')).toBe('tok');
  });
});
