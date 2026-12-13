import { api, fmtDate, type IntegrationRow, type Runtime } from '../api'
import { useLoad } from '../useLoad'

const CHANNEL: Record<string, string> = {
  whatsapp: 'WhatsApp',
  email: 'Gmail',
  google_chat: 'Google Chat',
  teams: 'Teams',
  slack: 'Slack',
  google_meet: 'Google Meet',
}

export default function Integrations() {
  const runtime = useLoad(() => api<Runtime>('/runtime'))
  const { data, error } = useLoad(() => api<IntegrationRow[]>('/admin/integrations'))
  if (error) return <p className="error">{error}</p>
  const r = runtime.data
  return (
    <>
      {r && (
        <div className="tiles" style={{ marginBottom: 20 }}>
          <div className="tile">
            <div className="label">Modelo de texto</div>
            <div className="value" style={{ fontSize: 18 }}>{r.llm.model}</div>
            <div className="label">{r.llm.provider === 'claude' ? 'Claude' : 'open source'}</div>
          </div>
          <div className="tile">
            <div className="label">Inferência (voz, imagem, vídeo)</div>
            <div className="value" style={{ fontSize: 18 }}>{r.inference ? 'ligada' : 'desligada'}</div>
          </div>
          <div className="tile">
            <div className="label">Conectores</div>
            <div className="value" style={{ fontSize: 18 }}>{r.connectors ? 'cofre ativo' : 'sem chave do cofre'}</div>
          </div>
        </div>
      )}
      <table>
        <thead>
          <tr>
            <th>Pessoa</th><th>Canal</th><th>Status</th><th>Modo</th><th>Pendentes</th>
            <th>Enviadas</th><th>Última sync</th><th>Erro</th>
          </tr>
        </thead>
        <tbody>
          {data?.map((i) => (
            <tr key={i.id}>
              <td>{i.owner_email}</td>
              <td>{CHANNEL[i.channel] ?? i.channel}</td>
              <td><span className={`pill ${i.status === 'connected' ? 'verified' : 'pending'}`}>{i.status}</span></td>
              <td>{i.reply_mode === 'auto' ? 'automático' : 'rascunho'}</td>
              <td>{i.pending_drafts}</td>
              <td>{i.sent_drafts}</td>
              <td>{i.last_sync_at ? fmtDate(i.last_sync_at) : '-'}</td>
              <td className="muted">{i.last_error ?? '-'}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </>
  )
}
