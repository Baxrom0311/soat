import { act, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const changePassword = vi.fn();
const triggerUnauthorized = vi.fn();
vi.mock('../api/client', () => {
  class ApiError extends Error {
    status: number;
    constructor(status: number, message: string) {
      super(message);
      this.status = status;
    }
  }
  return {
    ApiError,
    api: { changePassword: (a: string, b: string) => changePassword(a, b) },
    triggerUnauthorized: () => triggerUnauthorized(),
  };
});

import { ApiError } from '../api/client';
import { ChangePasswordModal } from './ChangePasswordModal';

async function submit(current: string, next: string) {
  fireEvent.change(screen.getByLabelText('Joriy parol'), { target: { value: current } });
  fireEvent.change(screen.getByLabelText('Yangi parol'), { target: { value: next } });
  fireEvent.change(screen.getByLabelText('Yangi parolni takrorlang'), { target: { value: next } });
  await act(async () => {
    fireEvent.click(screen.getByRole('button', { name: 'Saqlash' }));
  });
}

beforeEach(() => {
  vi.useFakeTimers();
  changePassword.mockReset();
  triggerUnauthorized.mockReset();
});

afterEach(() => {
  vi.useRealTimers();
});

describe('ChangePasswordModal', () => {
  it('a wrong current password is reported in the form and does not log out', async () => {
    changePassword.mockRejectedValue(new ApiError(401, 'Current password is incorrect'));
    render(<ChangePasswordModal onClose={vi.fn()} />);
    await submit('wrong-one', 'new-password');
    expect(screen.getByText("Joriy parol noto'g'ri")).toBeTruthy();
    act(() => vi.advanceTimersByTime(60000));
    expect(triggerUnauthorized).not.toHaveBeenCalled();
  });

  it('shows the success message first and only then forces the re-login', async () => {
    changePassword.mockResolvedValue(undefined);
    render(<ChangePasswordModal onClose={vi.fn()} />);
    await submit('old-password', 'new-password');
    expect(screen.getByText(/Parol muvaffaqiyatli o'zgartirildi/)).toBeTruthy();
    expect(triggerUnauthorized).not.toHaveBeenCalled();
    act(() => vi.advanceTimersByTime(4000));
    expect(triggerUnauthorized).toHaveBeenCalledTimes(1);
  });
});
