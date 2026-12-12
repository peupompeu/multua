import { useState } from 'react'
import { api, fmtDate, type Verification } from '../api'
import { useLoad } from '../useLoad'

export default function Verifications() {
  const [status, setStatus] = useState('pending')
  const { data, error, reload } = useLoad(
    () => api<Verification[]>(`/admin/verifications${status ? `?status=${status}` : ''}`),
    [status],
  )
  const [actionError, setActionError] = useState<string | null>(null)

  const review = async (v: Verification, decision: 'verified' | 'rejected') => {
    const notes = window.prompt(
      decision === 'verified'
        ? `Aprovar a identidade de ${v.user_email}? Isso libera a geração de voz, imagem e vídeo dela. Observação (opcional):`
        : `Recusar a identidade de ${v.user_email}? Motivo:`,
    )
    if (notes === null) return
    setActionError(null)
    try {
      await api(`/admin/verifications/${v.id}`, { body: { decision, notes: notes || null } })
      await reload()
    } catch (e) {
      setActionError(e instanceof Error ? e.message : String(e))
    }
  }

  return (
    <>
      <div className="toolbar">
        <select value={status} onChange={(e) => setStatus(e.target.value)}>
          <option value="pending">Pendentes</option>
          <option value="verified">Aprovadas</option>
          <option value="rejected">Recusadas</option>
          <option value="">Todas</option>
        </select>
      </div>
      <p className="muted">
        Revisão manual nesta versão: confira o documento e a selfie enviados antes de aprovar. Depois entra um provedor de verificação automática.
      </p>
      {(error || actionError) && <p className="error">{error ?? actionError}</p>}
      <table>
        <thead>
          <tr><th>Pessoa</th><th>Evidências</th><th>Status</th><th>Enviada em</th><th>Notas</th><th></th></tr>
        </thead>
        <tbody>
          {data?.map((v) => (
            <tr key={v.id}>
              <td>{v.user_name}<div className="muted">{v.user_email}</div></td>
              <td><code>{JSON.stringify(v.evidence)}</code></td>
              <td><span className={`pill ${v.status}`}>{v.status}</span></td>
              <td>{fmtDate(v.created_at)}</td>
              <td>{v.notes ?? '-'}</td>
              <td className="actions">
                {v.status === 'pending' && (
                  <>
                    <button onClick={() => review(v, 'verified')}>Aprovar</button>
                    <button className="danger" onClick={() => review(v, 'rejected')}>Recusar</button>
                  </>
                )}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      {data?.length === 0 && <p className="muted">Nada por aqui.</p>}
    </>
  )
}
