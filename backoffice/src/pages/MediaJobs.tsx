import { api, fmtDate, type MediaJobRow } from '../api'
import { useLoad } from '../useLoad'

const MODALITY: Record<string, string> = { voice: 'Voz', image: 'Imagem', video: 'Vídeo' }

export default function MediaJobs() {
  const { data, error } = useLoad(() => api<MediaJobRow[]>('/admin/media-jobs'))
  if (error) return <p className="error">{error}</p>
  return (
    <table>
      <thead>
        <tr><th>Pessoa</th><th>Tipo</th><th>Status</th><th>Provedor</th><th>Erro</th><th>Pedido em</th></tr>
      </thead>
      <tbody>
        {data?.map((m) => (
          <tr key={m.id}>
            <td>{m.owner_email}</td>
            <td>{MODALITY[m.modality] ?? m.modality}</td>
            <td><span className={`pill ${m.status}`}>{m.status}</span></td>
            <td>{m.provider ?? '-'}</td>
            <td>{m.error ?? '-'}</td>
            <td>{fmtDate(m.created_at)}</td>
          </tr>
        ))}
      </tbody>
    </table>
  )
}
