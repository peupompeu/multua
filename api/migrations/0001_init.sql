-- Multua: esquema inicial

CREATE TABLE users (
    id              UUID PRIMARY KEY,
    email           TEXT NOT NULL UNIQUE,
    name            TEXT NOT NULL,
    password_hash   TEXT NOT NULL,
    role            TEXT NOT NULL DEFAULT 'user' CHECK (role IN ('user', 'admin')),
    status          TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'suspended')),
    -- Verificação de identidade: exigida antes de gerar voz, imagem ou vídeo da pessoa
    identity_status TEXT NOT NULL DEFAULT 'none' CHECK (identity_status IN ('none', 'pending', 'verified', 'rejected')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE sessions (
    id          UUID PRIMARY KEY,
    user_id     UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    token_hash  TEXT NOT NULL UNIQUE,
    expires_at  TIMESTAMPTZ NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX sessions_user_idx ON sessions(user_id);

-- Um usuário pode ter um clone de si mesmo (o clone representa o dono da conta)
CREATE TABLE clones (
    id                  UUID PRIMARY KEY,
    owner_id            UUID NOT NULL UNIQUE REFERENCES users(id) ON DELETE CASCADE,
    display_name        TEXT NOT NULL,
    bio                 TEXT NOT NULL DEFAULT '',
    questionnaire       JSONB NOT NULL DEFAULT '{}'::jsonb,
    persona             JSONB,
    persona_updated_at  TIMESTAMPTZ,
    status              TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'training', 'ready')),
    created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Amostras de como a pessoa escreve/fala: digitadas no app ou importadas dos canais
CREATE TABLE samples (
    id          UUID PRIMARY KEY,
    clone_id    UUID NOT NULL REFERENCES clones(id) ON DELETE CASCADE,
    source      TEXT NOT NULL,
    content     TEXT NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX samples_clone_idx ON samples(clone_id);

CREATE TABLE conversations (
    id          UUID PRIMARY KEY,
    clone_id    UUID NOT NULL REFERENCES clones(id) ON DELETE CASCADE,
    channel     TEXT NOT NULL DEFAULT 'app',
    title       TEXT NOT NULL DEFAULT 'Nova conversa',
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX conversations_clone_idx ON conversations(clone_id);

CREATE TABLE messages (
    id              UUID PRIMARY KEY,
    conversation_id UUID NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
    role            TEXT NOT NULL CHECK (role IN ('user', 'clone')),
    content         TEXT NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX messages_conversation_idx ON messages(conversation_id, created_at);

-- Consentimento explícito por modalidade (voz, imagem, vídeo), revogável
CREATE TABLE consents (
    id              UUID PRIMARY KEY,
    user_id         UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    clone_id        UUID NOT NULL REFERENCES clones(id) ON DELETE CASCADE,
    modality        TEXT NOT NULL CHECK (modality IN ('voice', 'image', 'video')),
    terms_version   TEXT NOT NULL,
    granted_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    revoked_at      TIMESTAMPTZ
);
CREATE UNIQUE INDEX consents_active_idx ON consents(clone_id, modality) WHERE revoked_at IS NULL;

CREATE TABLE identity_verifications (
    id          UUID PRIMARY KEY,
    user_id     UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    method      TEXT NOT NULL DEFAULT 'manual_review',
    status      TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'verified', 'rejected')),
    evidence    JSONB NOT NULL DEFAULT '{}'::jsonb,
    reviewed_by UUID REFERENCES users(id),
    reviewed_at TIMESTAMPTZ,
    notes       TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE media_jobs (
    id              UUID PRIMARY KEY,
    clone_id        UUID NOT NULL REFERENCES clones(id) ON DELETE CASCADE,
    requested_by    UUID NOT NULL REFERENCES users(id),
    modality        TEXT NOT NULL CHECK (modality IN ('voice', 'image', 'video')),
    prompt          TEXT NOT NULL,
    status          TEXT NOT NULL CHECK (status IN ('queued', 'running', 'done', 'failed', 'blocked')),
    provider        TEXT,
    result_url      TEXT,
    error           TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Canais conectados ao clone (WhatsApp, email, Slack...)
CREATE TABLE integrations (
    id          UUID PRIMARY KEY,
    clone_id    UUID NOT NULL REFERENCES clones(id) ON DELETE CASCADE,
    channel     TEXT NOT NULL,
    status      TEXT NOT NULL DEFAULT 'pending_auth' CHECK (status IN ('pending_auth', 'connected', 'disabled')),
    -- draft: o clone só sugere respostas, a pessoa aprova. auto: o clone responde sozinho.
    reply_mode  TEXT NOT NULL DEFAULT 'draft' CHECK (reply_mode IN ('draft', 'auto')),
    config      JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (clone_id, channel)
);

CREATE TABLE audit_log (
    id          UUID PRIMARY KEY,
    actor_id    UUID REFERENCES users(id) ON DELETE SET NULL,
    action      TEXT NOT NULL,
    target      TEXT,
    meta        JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
