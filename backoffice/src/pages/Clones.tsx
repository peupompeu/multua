import { api, fmtDate, type CloneRow } from '../api'
import { useLoad } from '../useLoad'

export default function Clones() {
  const { data, error } = useLoad(() => api<CloneRow[]>('/admin/clones'))
  if (error) return <p className="error">{error}</p>
  return (
    <table>
      <thead>
        <tr><th>Clone</th><th>Dono</th><th>Status</th><th>Amostras</th><th>Conversas</th><th>Persona atualizada</th><th>Criado em</th></tr>
      </thead>
      <tbody>
        {data?.map((c) => (
          <tr key={c.id}>
            <td>{c.display_name}</td>
            <td>{c.owner_email}</td>
            <td><span className={`pill ${c.status}`}>{c.status}</span></td>
            <td>{c.samples}</td>
            <td>{c.conversations}</td>
            <td>{fmtDate(c.persona_updated_at)}</td>
            <td>{fmtDate(c.created_at)}</td>
          </tr>
        ))}
      </tbody>
    </table>
  )
}
