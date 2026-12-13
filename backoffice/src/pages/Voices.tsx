import { Fragment, useState } from 'react'
import { api, blobUrl, fmtDate, type VoiceProfileRow } from '../api'
import { useLoad } from '../useLoad'

const STATUS: Record<VoiceProfileRow['status'], string> = {
  pending_consent: 'sem consentimento',
  collecting: 'gravando',
  active: 'ativa',
  revoked: 'apagada',
}

/** Vozes de outras pessoas nas contas, com o registro do consentimento gravado. */
export default function Voices() {
  const { data, error } = useLoad(() => api<VoiceProfileRow[]>('/admin/voice-profiles'))
  const [audio, setAudio] = useState<Record<string, string>>({})
  const [open, setOpen] = useState<string | null>(null)
  if (error) return <p className="error">{error}</p>

  const listen = async (id: string) => {
    if (!audio[id]) setAudio({ ...audio, [id]: await blobUrl(`/admin/voice-profiles/${id}/consent-audio`) })
  }

  return (
    <>
      <p style={{ color: 'var(--muted)' }}>
        Vozes de terceiros servem só para conversa e demonstração dentro do app (nunca nos canais externos).
        Ouvir o consentimento fica registrado na auditoria.
      </p>
      <table>
        <thead>
          <tr><th>Voz de</th><th>Conta</th><th>Relação</th><th>Status</th><th>Gravações</th><th>Consentimento</th><th>Nota</th><th></th></tr>
        </thead>
        <tbody>
          {data?.map((v) => (
            <Fragment key={v.id}>
              <tr>
                <td>{v.name}</td>
                <td>{v.owner_email}</td>
                <td>{v.relation}</td>
                <td><span className={`pill ${v.status}`}>{STATUS[v.status]}</span></td>
                <td>{v.clips}</td>
                <td>{v.revoked_at ? `apagada ${fmtDate(v.revoked_at)}` : fmtDate(v.consented_at)}</td>
                <td>{v.consent_score == null ? '-' : `${Math.round(v.consent_score * 100)}%`}</td>
                <td>
                  {v.consented_at && (
                    <button onClick={() => setOpen(open === v.id ? null : v.id)}>
                      {open === v.id ? 'Fechar' : 'Ver'}
                    </button>
                  )}
                </td>
              </tr>
              {open === v.id && (
                <tr>
                  <td colSpan={8}>
                    <p><strong>Texto pedido:</strong> {v.consent_text}</p>
                    <p><strong>Ouvido:</strong> {v.consent_transcript ?? '-'}</p>
                    {v.has_consent_audio ? (
                      audio[v.id] ? <audio controls src={audio[v.id]} /> : <button onClick={() => listen(v.id)}>Ouvir a gravação</button>
                    ) : (
                      <p style={{ color: 'var(--muted)' }}>Áudio apagado junto com a voz.</p>
                    )}
                  </td>
                </tr>
              )}
            </Fragment>
          ))}
        </tbody>
      </table>
    </>
  )
}
