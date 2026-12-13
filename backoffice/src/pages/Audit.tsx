import { api, fmtDate, type AuditRow } from '../api'
import { useLoad } from '../useLoad'

export default function Audit() {
  const { data, error } = useLoad(() => api<AuditRow[]>('/admin/audit?limit=200'))
  if (error) return <p className="error">{error}</p>
  return (
    <table>
      <thead>
        <tr><th>Quando</th><th>Quem</th><th>Ação</th><th>Alvo</th><th>Detalhes</th></tr>
      </thead>
      <tbody>
        {data?.map((a) => (
          <tr key={a.id}>
            <td>{fmtDate(a.created_at)}</td>
            <td>{a.actor_email ?? '-'}</td>
            <td><code>{a.action}</code></td>
            <td className="muted">{a.target ?? '-'}</td>
            <td><code>{JSON.stringify(a.meta)}</code></td>
          </tr>
        ))}
      </tbody>
    </table>
  )
}
