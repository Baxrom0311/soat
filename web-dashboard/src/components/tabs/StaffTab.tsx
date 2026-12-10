import { useEffect, useState } from 'react';
import type { FormEvent } from 'react';
import { api, ApiError } from '../../api/client';
import { useAuth } from '../../context/AuthContext';
import type { Staff, StaffRole } from '../../api/types';
import { parseFloors } from '../../lib/floors';
import { PlusIcon } from '../Icons';

function formatFloors(floors: number[]): string {
  return floors.length ? floors.join(', ') : 'Barchasi';
}

import { ColumnPicker, useColumnVisibility, type ColumnDef } from '../common/ColumnPicker';
import { roleLabel } from '../../lib/format';

type StaffColKey = 'name' | 'email' | 'role' | 'floors' | 'actions';

const ALL_STAFF_COLUMNS: ColumnDef<StaffColKey>[] = [
  { key: 'name', label: 'Ism' },
  { key: 'email', label: 'Email' },
  { key: 'role', label: 'Rol' },
  { key: 'floors', label: 'Qavat' },
  { key: 'actions', label: 'Amallar' },
];

export function StaffTab() {
  const { session } = useAuth();
  const isAdmin = session?.role === 'admin';

  const staffColumns = isAdmin ? ALL_STAFF_COLUMNS : ALL_STAFF_COLUMNS.filter((c) => c.key !== 'actions');

  const { visibleCols, toggleCol, resetCols } = useColumnVisibility<StaffColKey>(
    'nursecall.staff.columns',
    staffColumns
  );

  const [staff, setStaff] = useState<Staff[]>([]);
  const [search, setSearch] = useState('');
  const [name, setName] = useState('');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [role, setRole] = useState<StaffRole>('nurse');
  const [floorsInput, setFloorsInput] = useState('');
  const [error, setError] = useState('');
  const [loadError, setLoadError] = useState('');
  const [submitting, setSubmitting] = useState(false);

  const [editingId, setEditingId] = useState<number | null>(null);
  const [editName, setEditName] = useState('');
  const [editEmail, setEditEmail] = useState('');
  const [editRole, setEditRole] = useState<StaffRole>('nurse');
  const [editPassword, setEditPassword] = useState('');
  const [editFloorsInput, setEditFloorsInput] = useState('');
  const [editError, setEditError] = useState('');
  const [editBusy, setEditBusy] = useState(false);
  const [rowError, setRowError] = useState('');

  async function load() {
    setLoadError('');
    try {
      setStaff(await api.getStaff());
    } catch (err) {
      setLoadError(err instanceof ApiError ? err.message : "Xodimlarni yuklab bo'lmadi");
    }
  }

  useEffect(() => {
    load();
  }, []);

  async function handleSubmit(e: FormEvent) {
    e.preventDefault();
    setError('');
    const parsedFloors = parseFloors(floorsInput);
    if (!parsedFloors.ok) {
      setError(parsedFloors.error);
      return;
    }
    setSubmitting(true);
    try {
      await api.createStaff({ name, email, password, role, floors: parsedFloors.floors });
      setName('');
      setEmail('');
      setPassword('');
      setRole('nurse');
      setFloorsInput('');
      await load();
    } catch (err) {
      setError(err instanceof ApiError ? err.message : 'Server bilan aloqa xato');
    } finally {
      setSubmitting(false);
    }
  }

  function startEdit(s: Staff) {
    setEditingId(s.id);
    setEditName(s.name);
    setEditEmail(s.email);
    setEditRole(s.role);
    setEditPassword('');
    setEditFloorsInput(s.floors.join(', '));
    setEditError('');
  }

  async function saveEdit(staffId: number) {
    setEditError('');
    const parsedFloors = parseFloors(editFloorsInput);
    if (!parsedFloors.ok) {
      setEditError(parsedFloors.error);
      return;
    }
    setEditBusy(true);
    try {
      await api.updateStaff(staffId, {
        name: editName,
        email: editEmail,
        role: editRole,
        floors: parsedFloors.floors,
        ...(editPassword ? { password: editPassword } : {}),
      });
      setEditingId(null);
      await load();
    } catch (err) {
      setEditError(err instanceof ApiError ? err.message : 'Server bilan aloqa xato');
    } finally {
      setEditBusy(false);
    }
  }

  async function remove(s: Staff) {
    setRowError('');
    if (!window.confirm(`"${s.name}" (${s.email}) o'chirilsinmi? Bu amalni ortga qaytarib bo'lmaydi.`)) return;
    try {
      await api.deleteStaff(s.id);
      await load();
    } catch (err) {
      setRowError(err instanceof ApiError ? err.message : 'Server bilan aloqa xato');
    }
  }

  const filteredStaff = staff.filter(
    (s) =>
      s.name.toLowerCase().includes(search.toLowerCase()) ||
      s.email.toLowerCase().includes(search.toLowerCase()) ||
      s.role.toLowerCase().includes(search.toLowerCase()) ||
      roleLabel(s.role).toLowerCase().includes(search.toLowerCase())
  );

  return (
    <section className="tab-panel">
      <header className="page-header-row">
        <div>
          <h1 className="page-header-title">Xodimlar</h1>
          <p className="page-header-desc">Hamshiralar va administratorlar ro'yxati hamda qavat birikmalari.</p>
        </div>
      </header>

      {isAdmin && (
        <div className="panel-card glass">
          <h3>
            <PlusIcon /> Yangi xodim qo'shish (faqat admin)
          </h3>
          <form className="inline-form" onSubmit={handleSubmit}>
            <input type="text" placeholder="Ism" required value={name} onChange={(e) => setName(e.target.value)} />
            <input
              type="email"
              placeholder="Email"
              required
              value={email}
              onChange={(e) => setEmail(e.target.value)}
            />
            <input
              type="password"
              placeholder="Parol"
              required
              value={password}
              onChange={(e) => setPassword(e.target.value)}
            />
            <select value={role} onChange={(e) => setRole(e.target.value as StaffRole)}>
              <option value="nurse">Hamshira</option>
              <option value="admin">Admin</option>
            </select>
            <input
              type="text"
              placeholder="Qavat (masalan: 1, 2 yoki 1-3 — bo'sh = barchasi)"
              value={floorsInput}
              onChange={(e) => setFloorsInput(e.target.value)}
            />
            <button type="submit" className="btn btn-primary" disabled={submitting}>
              {submitting ? '...' : "Qo'shish"}
            </button>
          </form>
          {error && <p className="form-error">{error}</p>}
        </div>
      )}

      {rowError && <p className="form-error">{rowError}</p>}

      {loadError ? (
        <div className="form-error">
          {loadError}{' '}
          <button type="button" className="btn btn-ghost btn-sm" onClick={() => load()}>
            Qayta urinish
          </button>
        </div>
      ) : (
        <div className="table-wrap glass">
          <div className="table-toolbar">
            <input
              type="text"
              className="table-search-input"
              placeholder="Ism, email yoki rol bo'yicha qidirish…"
              value={search}
              onChange={(e) => setSearch(e.target.value)}
            />
            <div style={{ display: 'flex', alignItems: 'center', gap: 12 }}>
              <span className="table-count-meta">{filteredStaff.length} ta xodim</span>
              <ColumnPicker
                columns={staffColumns}
                visibleCols={visibleCols}
                onToggle={toggleCol}
                onReset={resetCols}
              />
            </div>
          </div>
          <table>
            <thead>
              <tr>
                {visibleCols.name && <th>Ism</th>}
                {visibleCols.email && <th>Email</th>}
                {visibleCols.role && <th>Rol</th>}
                {visibleCols.floors && <th>Qavat</th>}
                {isAdmin && visibleCols.actions && <th>Amallar</th>}
              </tr>
            </thead>
            <tbody>
              {filteredStaff.map((s) =>
                editingId === s.id ? (
                  <tr key={s.id}>
                    {visibleCols.name && (
                      <td data-label="Ism">
                        <input
                          type="text"
                          className="table-input"
                          value={editName}
                          onChange={(e) => setEditName(e.target.value)}
                        />
                      </td>
                    )}
                    {visibleCols.email && (
                      <td data-label="Email">
                        <input
                          type="email"
                          className="table-input"
                          value={editEmail}
                          onChange={(e) => setEditEmail(e.target.value)}
                        />
                      </td>
                    )}
                    {visibleCols.role && (
                      <td data-label="Rol">
                        <select
                          className="bind-select"
                          value={editRole}
                          onChange={(e) => setEditRole(e.target.value as StaffRole)}
                        >
                          <option value="nurse">Hamshira</option>
                          <option value="admin">Admin</option>
                        </select>
                      </td>
                    )}
                    {visibleCols.floors && (
                      <td data-label="Qavat">
                        <input
                          type="text"
                          className="table-input"
                          placeholder="masalan: 1, 2"
                          value={editFloorsInput}
                          onChange={(e) => setEditFloorsInput(e.target.value)}
                        />
                      </td>
                    )}
                    {isAdmin && visibleCols.actions && (
                      <td data-label="Amallar">
                        <input
                          type="password"
                          className="table-input"
                          placeholder="Yangi parol (ixtiyoriy)"
                          value={editPassword}
                          onChange={(e) => setEditPassword(e.target.value)}
                        />
                        <div className="row-actions">
                          <button
                            className="btn btn-primary btn-sm"
                            onClick={() => saveEdit(s.id)}
                            disabled={editBusy}
                            type="button"
                          >
                            Saqlash
                          </button>
                          <button
                            className="btn btn-ghost btn-sm"
                            onClick={() => setEditingId(null)}
                            type="button"
                          >
                            Bekor
                          </button>
                        </div>
                        {editError && <p className="form-error">{editError}</p>}
                      </td>
                    )}
                  </tr>
                ) : (
                  <tr key={s.id}>
                    {visibleCols.name && <td data-label="Ism">{s.name}</td>}
                    {visibleCols.email && <td data-label="Email">{s.email}</td>}
                    {visibleCols.role && (
                      <td data-label="Rol">
                        <span className="role-pill">{roleLabel(s.role)}</span>
                      </td>
                    )}
                    {visibleCols.floors && <td data-label="Qavat">{formatFloors(s.floors)}</td>}
                    {isAdmin && visibleCols.actions && (
                      <td data-label="Amallar">
                        <div className="row-actions">
                          <button className="btn btn-ghost btn-sm" onClick={() => startEdit(s)} type="button">
                            Tahrirlash
                          </button>
                          <button className="btn btn-ghost btn-sm" onClick={() => remove(s)} type="button">
                            O'chirish
                          </button>
                        </div>
                      </td>
                    )}
                  </tr>
                )
              )}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}
