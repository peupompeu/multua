// Cliente da API do Multua para o backoffice.

const BASE = import.meta.env.VITE_API_URL ?? 'http://localhost:8787'
const TOKEN_KEY = 'multua_admin_token'

export class ApiError extends Error {
  status: number
  constructor(status: number, message: string) {
    super(message)
    this.status = status
  }
}

export const session = {
  get: () => localStorage.getItem(TOKEN_KEY),
  set: (t: string) => localStorage.setItem(TOKEN_KEY, t),
  clear: () => localStorage.removeItem(TOKEN_KEY),
}

export async function api<T>(path: string, init: { method?: string; body?: unknown } = {}): Promise<T> {
  const token = session.get()
  const res = await fetch(`${BASE}${path}`, {
    method: init.method ?? (init.body ? 'POST' : 'GET'),
    headers: {
      'Content-Type': 'application/json',
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    body: init.body ? JSON.stringify(init.body) : undefined,
  })
  const data = await res.json().catch(() => null)
  if (!res.ok) throw new ApiError(res.status, data?.error?.message ?? `erro ${res.status}`)
  return data as T
}

export type User = {
  id: string
  email: string
  name: string
  role: 'user' | 'admin'
  status: 'active' | 'suspended'
  identity_status: 'none' | 'pending' | 'verified' | 'rejected'
  created_at: string
}

export type Stats = {
  users: number
  users_last_7d: number
  clones: number
  clones_ready: number
  messages_last_24h: number
  pending_verifications: number
}

export type Verification = {
  id: string
  user_id: string
  user_email: string
  user_name: string
  method: string
  status: 'pending' | 'verified' | 'rejected'
  evidence: unknown
  notes: string | null
  reviewed_at: string | null
  created_at: string
}

export type CloneRow = {
  id: string
  owner_email: string
  display_name: string
  status: string
  samples: number
  conversations: number
  persona_updated_at: string | null
  created_at: string
}

export type MediaJobRow = {
  id: string
  owner_email: string
  modality: string
  status: string
  provider: string | null
  error: string | null
  created_at: string
}

export type AuditRow = {
  id: string
  actor_email: string | null
  action: string
  target: string | null
  meta: unknown
  created_at: string
}

export const fmtDate = (s: string | null) => (s ? new Date(s).toLocaleString('pt-BR') : '-')

export type IntegrationRow = {
  id: string
  owner_email: string
  channel: string
  status: string
  reply_mode: string
  last_sync_at: string | null
  last_error: string | null
  pending_drafts: number
  sent_drafts: number
  created_at: string
}

export type Runtime = {
  llm: { provider: string; model: string }
  inference: boolean
  connectors: boolean
}

export type VoiceProfileRow = {
  id: string
  owner_email: string
  name: string
  relation: string
  status: 'pending_consent' | 'collecting' | 'active' | 'revoked'
  consent_text: string
  consent_transcript: string | null
  consent_score: number | null
  consented_at: string | null
  has_consent_audio: boolean
  clips: number
  revoked_at: string | null
  created_at: string
}

/** Baixa um arquivo autenticado (ex.: áudio do consentimento) e devolve uma URL local. */
export async function blobUrl(path: string): Promise<string> {
  const token = session.get()
  const res = await fetch(`${BASE}${path}`, { headers: token ? { Authorization: `Bearer ${token}` } : {} })
  if (!res.ok) throw new ApiError(res.status, `erro ${res.status}`)
  return URL.createObjectURL(await res.blob())
}
