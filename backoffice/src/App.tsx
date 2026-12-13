import { useEffect, useState } from 'react'
import { api, ApiError, session, type User } from './api'
import Login from './pages/Login'
import Dashboard from './pages/Dashboard'
import Users from './pages/Users'
import Verifications from './pages/Verifications'
import Clones from './pages/Clones'
import MediaJobs from './pages/MediaJobs'
import Audit from './pages/Audit'
import Integrations from './pages/Integrations'
import Voices from './pages/Voices'

const PAGES = {
  dashboard: { label: 'Visão geral', el: Dashboard },
  users: { label: 'Usuários', el: Users },
  verifications: { label: 'Verificações', el: Verifications },
  clones: { label: 'Clones', el: Clones },
  voices: { label: 'Vozes', el: Voices },
  integrations: { label: 'Canais', el: Integrations },
  media: { label: 'Mídia', el: MediaJobs },
  audit: { label: 'Auditoria', el: Audit },
} as const
type PageKey = keyof typeof PAGES

function currentPage(): PageKey {
  const h = window.location.hash.replace('#/', '') as PageKey
  return h in PAGES ? h : 'dashboard'
}

export default function App() {
  const [me, setMe] = useState<User | null>(null)
  const [checking, setChecking] = useState(true)
  const [page, setPage] = useState<PageKey>(currentPage())

  useEffect(() => {
    const onHash = () => setPage(currentPage())
    window.addEventListener('hashchange', onHash)
    return () => window.removeEventListener('hashchange', onHash)
  }, [])

  useEffect(() => {
    if (!session.get()) {
      setChecking(false)
      return
    }
    api<User>('/me')
      .then((u) => (u.role === 'admin' ? setMe(u) : session.clear()))
      .catch((e) => {
        if (e instanceof ApiError && e.status === 401) session.clear()
      })
      .finally(() => setChecking(false))
  }, [])

  if (checking) return <div className="center">Carregando…</div>
  if (!me) return <Login onLogin={setMe} />

  const Page = PAGES[page].el
  const logout = async () => {
    await api('/auth/logout', { method: 'POST' }).catch(() => {})
    session.clear()
    setMe(null)
  }

  return (
    <div className="layout">
      <aside>
        <div className="brand">Multua</div>
        <nav>
          {(Object.keys(PAGES) as PageKey[]).map((k) => (
            <a key={k} href={`#/${k}`} className={k === page ? 'active' : ''}>
              {PAGES[k].label}
            </a>
          ))}
        </nav>
        <div className="me">
          <span>{me.email}</span>
          <button className="link" onClick={logout}>Sair</button>
        </div>
      </aside>
      <main>
        <h1>{PAGES[page].label}</h1>
        <Page me={me} />
      </main>
    </div>
  )
}
