import { api, type Stats } from '../api'
import { useLoad } from '../useLoad'

const LABELS: [keyof Stats, string][] = [
  ['users', 'Usuários'],
  ['users_last_7d', 'Novos em 7 dias'],
  ['clones', 'Clones'],
  ['clones_ready', 'Clones treinados'],
  ['messages_last_24h', 'Mensagens em 24h'],
  ['pending_verifications', 'Verificações pendentes'],
]

export default function Dashboard() {
  const { data, error } = useLoad(() => api<Stats>('/admin/stats'))
  if (error) return <p className="error">{error}</p>
  if (!data) return <p>Carregando…</p>
  return (
    <div className="tiles">
      {LABELS.map(([k, label]) => (
        <div className="tile" key={k}>
          <div className="value">{data[k].toLocaleString('pt-BR')}</div>
          <div className="label">{label}</div>
        </div>
      ))}
    </div>
  )
}
