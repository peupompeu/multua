import { useState, type FormEvent } from 'react'
import { api, session, type User } from '../api'

export default function Login({ onLogin }: { onLogin: (u: User) => void }) {
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  const submit = async (e: FormEvent) => {
    e.preventDefault()
    setBusy(true)
    setError(null)
    try {
      const r = await api<{ token: string; user: User }>('/auth/login', { body: { email, password } })
      if (r.user.role !== 'admin') {
        setError('Esta conta não é de administrador.')
        return
      }
      session.set(r.token)
      onLogin(r.user)
    } catch (err) {
      setError(err instanceof Error && err.message !== 'não autenticado' ? err.message : 'Email ou senha incorretos.')
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="center">
      <form className="card login" onSubmit={submit}>
        <h2>Multua Backoffice</h2>
        <label>Email<input type="email" value={email} onChange={(e) => setEmail(e.target.value)} required /></label>
        <label>Senha<input type="password" value={password} onChange={(e) => setPassword(e.target.value)} required /></label>
        {error && <p className="error">{error}</p>}
        <button disabled={busy}>{busy ? 'Entrando…' : 'Entrar'}</button>
      </form>
    </div>
  )
}
