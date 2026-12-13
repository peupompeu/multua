-- Conectores: credenciais criptografadas, conversas externas e fila de aprovação

ALTER TABLE integrations
    ADD COLUMN credentials         TEXT,          -- JSON criptografado (AES-256-GCM)
    ADD COLUMN external_account_id TEXT,          -- id da conta no canal (ex.: usuário do Slack, phone_number_id)
    ADD COLUMN cursor              JSONB NOT NULL DEFAULT '{}'::jsonb, -- posição da sincronização
    ADD COLUMN last_sync_at        TIMESTAMPTZ,
    ADD COLUMN last_error          TEXT;
CREATE INDEX integrations_account_idx ON integrations(channel, external_account_id);

ALTER TABLE conversations
    ADD COLUMN integration_id UUID REFERENCES integrations(id) ON DELETE CASCADE,
    ADD COLUMN external_id    TEXT,
    ADD COLUMN contact_name   TEXT;
CREATE UNIQUE INDEX conversations_external_idx ON conversations(integration_id, external_id) WHERE integration_id IS NOT NULL;

ALTER TABLE messages
    ADD COLUMN sender_name TEXT,
    ADD COLUMN external_id TEXT;
CREATE UNIQUE INDEX messages_external_idx ON messages(conversation_id, external_id) WHERE external_id IS NOT NULL;

-- Respostas sugeridas pelo clone esperando a aprovação da pessoa
CREATE TABLE drafts (
    id              UUID PRIMARY KEY,
    integration_id  UUID NOT NULL REFERENCES integrations(id) ON DELETE CASCADE,
    conversation_id UUID NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
    reply_to_id     UUID REFERENCES messages(id) ON DELETE SET NULL,
    context         JSONB NOT NULL DEFAULT '{}'::jsonb, -- dados para responder no canal (ex.: assunto do email)
    content         TEXT NOT NULL,
    status          TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'sent', 'discarded', 'failed')),
    error           TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    decided_at      TIMESTAMPTZ
);
CREATE INDEX drafts_pending_idx ON drafts(integration_id, status);

CREATE TABLE oauth_states (
    id          TEXT PRIMARY KEY,
    user_id     UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    clone_id    UUID NOT NULL REFERENCES clones(id) ON DELETE CASCADE,
    channel     TEXT NOT NULL,
    expires_at  TIMESTAMPTZ NOT NULL
);
