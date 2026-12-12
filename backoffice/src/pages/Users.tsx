import { useState } from 'react'
import { api, fmtDate, type User } from '../api'
import { useLoad } from '../useLoad'

const IDENTITY: Record<User['identity_status'], string> = {
  none: 'Não enviada',
  pending: 'Em análise',
  verified: 'Verificada',
  rejected: 'Recusada',
}

export default function Users({ me }: { me: User }) {
  const [q, setQ] = useState('')
  const [query, setQuery] = useState('')
  const { data, error, reload } = useLoad(
    () => api<User[]>(`/admin/users?q=${encodeURIComponent(query)}`),
    [query],
  )
  const [actionError, setActionError] = useState<string | null>(null)

  const update = async (u: User, body: Partial<Pick<User, 'status' | 'role'>>, confirmText: string) => {
    if (!window.confirm(confirmText)) return
    setActionError(null)
    try {
      await api(`/admin/users/${u.id}`, { method: 'PATCH', body })
      await reload()
    } catch (e) {
      setActionError(e instanceof Error ? e.message : String(e))
    }
  }

  return (
    <>
      <form className="toolbar" onSubmit={(e) => { e.preventDefault(); setQuery(q) }}>
        <input placeholder="Buscar por nome ou email" value={q} onChange={(e) => setQ(e.target.value)} />
        <button>Buscar</button>
      </form>
      {(error || actionError) && <p className="error">{error ?? actionError}</p>}
      <table>
        <thead>
          <tr><th>Nome</th><th>Email</th><th>Papel</th><th>Status</th><th>Identidade</th><th>Criado em</th><th></th></tr>
        </thead>
        <tbody>
          {data?.map((u) => (
            <tr key={u.id}>
              <td>{u.name}</td>
              <td>{u.email}</td>
              <td>{u.role === 'admin' ? 'Admin' : 'Usuário'}</td>
              <td><span className={`pill ${u.status}`}>{u.status === 'active' ? 'Ativo' : 'Suspenso'}</span></td>
              <td><span className={`pill ${u.identity_status}`}>{IDENTITY[u.identity_status]}</span></td>
              <td>{fmtDate(u.created_at)}</td>
              <td className="actions">
                {u.id !== me.id && (u.status === 'active' ? (
                  <button className="danger" onClick={() => update(u, { status: 'suspended' }, `Suspender ${u.email}? A pessoa perde o acesso na hora.`)}>Suspender</button>
                ) : (
                  <button onClick={() => update(u, { status: 'active' }, `Reativar ${u.email}?`)}>Reativar</button>
                ))}
                {u.id !== me.id && (u.role === 'user' ? (
                  <button onClick={() => update(u, { role: 'admin' }, `Tornar ${u.email} administrador?`)}>Tornar admin</button>
                ) : (
                  <button onClick={() => update(u, { role: 'user' }, `Remover acesso de admin de ${u.email}?`)}>Remover admin</button>
                ))}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      {data?.length === 0 && <p className="muted">Nenhum usuário encontrado.</p>}
    </>
  )
}
