import { act, renderHook } from '@testing-library/react';
import { StrictMode } from 'react';
import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest';

const getActiveCalls = vi.fn();
const ackCallApi = vi.fn();
const verifySession = vi.fn();
const triggerUnauthorized = vi.fn();
vi.mock('../api/client', () => ({
  api: {
    getActiveCalls: () => getActiveCalls(),
    getCallHistory: vi.fn(async () => []),
    getUnassignedSignals: vi.fn(async () => []),
    ackCall: (id: number) => ackCallApi(id),
  },
  triggerBlocked: vi.fn(),
  triggerUnauthorized: () => triggerUnauthorized(),
  verifySession: () => verifySession(),
  wsProtocols: (t: string) => ['bearer', t],
  wsUrl: () => 'ws://test/ws/calls',
}));

const playAlert = vi.fn(() => true);
vi.mock('../lib/alarm', () => ({
  isAudioBlocked: () => false,
  playAlert: () => playAlert(),
  playConfirmation: vi.fn(),
  subscribe: () => () => {},
  unlockAudio: vi.fn(),
}));

import { useCallsFeed } from './useCallsFeed';

class FakeSocket {
  static all: FakeSocket[] = [];
  onopen: (() => void) | null = null;
  onclose: ((e: { code: number }) => void) | null = null;
  onerror: (() => void) | null = null;
  onmessage: ((e: { data: string }) => void) | null = null;
  constructor() {
    FakeSocket.all.push(this);
  }
  close() {}
  open() {
    this.onopen?.();
  }
  drop(code = 1006) {
    this.onclose?.({ code });
  }
  send(msg: unknown) {
    this.onmessage?.({ data: typeof msg === 'string' ? msg : JSON.stringify(msg) });
  }
}

const call = (id: number, floor = 1) => ({
  call_id: id,
  room_number: `${100 + id}`,
  floor,
  created_at: new Date().toISOString(),
});

async function flush() {
  await act(async () => {
    await Promise.resolve();
  });
}

beforeEach(() => {
  vi.useFakeTimers();
  vi.spyOn(Math, 'random').mockReturnValue(0.5); // jitter factor == 1
  FakeSocket.all = [];
  vi.stubGlobal('WebSocket', FakeSocket);
  getActiveCalls.mockReset().mockResolvedValue([]);
  ackCallApi.mockReset().mockResolvedValue({});
  verifySession.mockReset().mockResolvedValue('valid');
  triggerUnauthorized.mockReset();
  playAlert.mockClear();
});

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe('useCallsFeed', () => {
  test('a new call beeps exactly once, even under StrictMode', async () => {
    const { result } = renderHook(() => useCallsFeed('tok'), { wrapper: StrictMode });
    await flush();
    const ws = FakeSocket.all.at(-1)!;
    act(() => ws.open());
    await flush();

    act(() => ws.send({ type: 'new_call', call: call(1) }));
    expect(playAlert).toHaveBeenCalledTimes(1);
    expect(result.current.activeCalls.has(1)).toBe(true);

    // The same call echoed again (e.g. around a reconnect) must not beep twice.
    act(() => ws.send({ type: 'new_call', call: call(1) }));
    expect(playAlert).toHaveBeenCalledTimes(1);
  });

  test('a malformed socket message is ignored instead of throwing', async () => {
    renderHook(() => useCallsFeed('tok'));
    await flush();
    const ws = FakeSocket.all.at(-1)!;
    expect(() => act(() => ws.send('not json'))).not.toThrow();
  });

  test('the tab title carries the waiting count', async () => {
    const { unmount } = renderHook(() => useCallsFeed('tok'));
    await flush();
    const ws = FakeSocket.all.at(-1)!;
    act(() => ws.send({ type: 'new_call', call: call(1) }));
    act(() => ws.send({ type: 'new_call', call: call(2) }));
    expect(document.title).toBe('(2) Chaqiruv — NurseCall');
    act(() => ws.send({ type: 'ack', call_id: 1 }));
    act(() => ws.send({ type: 'ack', call_id: 2 }));
    expect(document.title).toBe('NurseCall — Bemor chaqiruv paneli');
    unmount();
  });

  test('reconnects with growing delays and resets once a socket has proved itself', async () => {
    renderHook(() => useCallsFeed('tok'));
    await flush();
    expect(FakeSocket.all).toHaveLength(1);

    act(() => FakeSocket.all[0].drop());
    act(() => vi.advanceTimersByTime(1999));
    expect(FakeSocket.all).toHaveLength(1);
    act(() => vi.advanceTimersByTime(1));
    expect(FakeSocket.all).toHaveLength(2); // after 2s

    act(() => FakeSocket.all[1].drop());
    act(() => vi.advanceTimersByTime(3999));
    expect(FakeSocket.all).toHaveLength(2);
    act(() => vi.advanceTimersByTime(1));
    expect(FakeSocket.all).toHaveLength(3); // after 4s

    // The server accepts a socket before it can refuse it, so an open that is
    // dropped straight away is not a recovery: the delay keeps growing.
    act(() => FakeSocket.all[2].open());
    await flush();
    act(() => FakeSocket.all[2].drop());
    act(() => vi.advanceTimersByTime(7999));
    expect(FakeSocket.all).toHaveLength(3);
    act(() => vi.advanceTimersByTime(1));
    expect(FakeSocket.all).toHaveLength(4); // after 8s

    // One that stays up has: back to the base delay.
    act(() => FakeSocket.all[3].open());
    await flush();
    act(() => vi.advanceTimersByTime(10000));
    act(() => FakeSocket.all[3].drop());
    act(() => vi.advanceTimersByTime(2000));
    expect(FakeSocket.all).toHaveLength(5); // back to 2s
  });

  test('polls slowly while the socket is live and fast while it is down', async () => {
    renderHook(() => useCallsFeed('tok'));
    await flush();
    const ws = FakeSocket.all[0];
    act(() => ws.open());
    await flush();
    getActiveCalls.mockClear();

    act(() => vi.advanceTimersByTime(10000));
    expect(getActiveCalls).not.toHaveBeenCalled();
    act(() => vi.advanceTimersByTime(5000));
    expect(getActiveCalls).toHaveBeenCalledTimes(1);

    act(() => ws.drop());
    getActiveCalls.mockClear();
    act(() => vi.advanceTimersByTime(5000));
    expect(getActiveCalls).toHaveBeenCalledTimes(1);
  });

  test('a call that only the poll sees still beeps', async () => {
    renderHook(() => useCallsFeed('tok'));
    await flush(); // initial load: silent
    getActiveCalls.mockResolvedValue([call(7)]);
    act(() => vi.advanceTimersByTime(5000));
    await flush();
    expect(playAlert).toHaveBeenCalledTimes(1);
  });
  test('a 4401 close is confirmed over REST before the session is dropped', async () => {
    // The server could not be reached / still accepts the token: keep the session.
    verifySession.mockResolvedValue('unknown');
    renderHook(() => useCallsFeed('tok'));
    await flush();
    act(() => FakeSocket.all[0].drop(4401));
    await flush();
    expect(verifySession).toHaveBeenCalledTimes(1);
    expect(triggerUnauthorized).not.toHaveBeenCalled();
    act(() => vi.advanceTimersByTime(2000));
    expect(FakeSocket.all).toHaveLength(2); // reconnected with backoff instead

    // Only an actual 401 from the API logs out, and then nothing reconnects.
    verifySession.mockResolvedValue('invalid');
    act(() => FakeSocket.all[1].drop(4401));
    await flush();
    expect(triggerUnauthorized).toHaveBeenCalledTimes(1);
    act(() => vi.advanceTimersByTime(60000));
    expect(FakeSocket.all).toHaveLength(2);
  });

  test('a 4503 close ("could not verify right now") keeps the session and reconnects', async () => {
    renderHook(() => useCallsFeed('tok'));
    await flush();
    act(() => FakeSocket.all[0].drop(4503));
    await flush();
    expect(verifySession).not.toHaveBeenCalled();
    expect(triggerUnauthorized).not.toHaveBeenCalled();
    act(() => vi.advanceTimersByTime(2000));
    expect(FakeSocket.all).toHaveLength(2);
  });

  test('with a floor filter, calls on other floors neither beep nor count in the title', async () => {
    const { result } = renderHook(() => useCallsFeed('tok', false, '', 2));
    await flush();
    const ws = FakeSocket.all.at(-1)!;

    act(() => ws.send({ type: 'new_call', call: call(1, 3) }));
    expect(playAlert).not.toHaveBeenCalled();
    expect(document.title).toBe('NurseCall — Bemor chaqiruv paneli');
    expect(result.current.activeCalls.has(1)).toBe(true); // the feed itself stays whole

    // ...and the repeat alarm stays quiet for it too.
    act(() => vi.advanceTimersByTime(20000));
    expect(playAlert).not.toHaveBeenCalled();

    act(() => ws.send({ type: 'new_call', call: call(2, 2) }));
    expect(playAlert).toHaveBeenCalledTimes(1);
    expect(document.title).toBe('(1) Chaqiruv — NurseCall');
  });

  test('with a floor filter, a call only the poll sees beeps only for that floor', async () => {
    renderHook(() => useCallsFeed('tok', false, '', 2));
    await flush();
    getActiveCalls.mockResolvedValue([call(7, 3)]);
    act(() => vi.advanceTimersByTime(5000));
    await flush();
    expect(playAlert).not.toHaveBeenCalled();
    getActiveCalls.mockResolvedValue([call(7, 3), call(8, 2)]);
    act(() => vi.advanceTimersByTime(5000));
    await flush();
    expect(playAlert).toHaveBeenCalledTimes(1);
  });

  test('repeated poll failures show as disconnected even while the socket looks open', async () => {
    const { result } = renderHook(() => useCallsFeed('tok'));
    await flush();
    act(() => FakeSocket.all[0].open());
    await flush();
    expect(result.current.connStatus).toBe('live');

    getActiveCalls.mockRejectedValue(new Error('network'));
    act(() => vi.advanceTimersByTime(15000));
    await flush();
    expect(result.current.connStatus).toBe('live'); // one failure is a blip
    act(() => vi.advanceTimersByTime(15000));
    await flush();
    expect(result.current.connStatus).toBe('disconnected');

    // The first poll that gets through puts it back.
    getActiveCalls.mockResolvedValue([]);
    act(() => vi.advanceTimersByTime(5000));
    await flush();
    expect(result.current.connStatus).toBe('live');
  });

  test('acknowledging a call somebody else already took (409) removes the card', async () => {
    const { result } = renderHook(() => useCallsFeed('tok'));
    await flush();
    const ws = FakeSocket.all.at(-1)!;
    act(() => ws.send({ type: 'new_call', call: call(1) }));
    ackCallApi.mockRejectedValue(Object.assign(new Error('Call already acknowledged'), { status: 409 }));
    await act(async () => {
      await result.current.ackCall(1);
    });
    expect(result.current.activeCalls.has(1)).toBe(false);
  });

  test('any other acknowledge failure is reported and the card stays', async () => {
    const { result } = renderHook(() => useCallsFeed('tok'));
    await flush();
    const ws = FakeSocket.all.at(-1)!;
    act(() => ws.send({ type: 'new_call', call: call(1) }));
    ackCallApi.mockRejectedValue(new TypeError('Failed to fetch'));
    let failed = false;
    await act(async () => {
      await result.current.ackCall(1).catch(() => {
        failed = true;
      });
    });
    expect(failed).toBe(true);
    expect(result.current.activeCalls.has(1)).toBe(true);
  });

  test('a half-open socket is recycled once REST polling recovers from stale', async () => {
    const { result } = renderHook(() => useCallsFeed('tok'));
    await flush();
    act(() => FakeSocket.all[0].open());
    await flush();
    expect(FakeSocket.all).toHaveLength(1);

    getActiveCalls.mockRejectedValue(new Error('network'));
    act(() => vi.advanceTimersByTime(15000));
    await flush();
    act(() => vi.advanceTimersByTime(15000));
    await flush();
    expect(result.current.connStatus).toBe('disconnected');

    getActiveCalls.mockResolvedValue([]);
    act(() => vi.advanceTimersByTime(5000));
    await flush();
    expect(FakeSocket.all).toHaveLength(2);
  });

  test('unassigned-signal broadcasts are kept for an admin and dropped for a nurse', async () => {
    const signal = {
      id: 1,
      ev1527_code: 123456,
      device_id: 'esp-1',
      first_seen_at: new Date().toISOString(),
      last_seen_at: new Date().toISOString(),
      seen_count: 1,
    };
    const nurse = renderHook(() => useCallsFeed('tok', false, 'nurse'));
    await flush();
    act(() => FakeSocket.all.at(-1)!.send({ type: 'unassigned_signal', signal }));
    expect(nurse.result.current.unassignedSignals).toHaveLength(0);
    nurse.unmount();

    const admin = renderHook(() => useCallsFeed('tok', false, 'admin'));
    await flush();
    act(() => FakeSocket.all.at(-1)!.send({ type: 'unassigned_signal', signal }));
    expect(admin.result.current.unassignedSignals).toHaveLength(1);
  });
});
