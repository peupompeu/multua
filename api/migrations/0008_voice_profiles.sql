-- Vozes de outras pessoas (amigos, namorada, família) na conta de quem usa o app.
--
-- A voz do próprio dono continua em media_references (sem perfil). Cada voz de
-- terceiro é um perfil com amostras próprias e só fica ativa depois que a própria
-- pessoa grava, na voz dela, a frase de consentimento (com nomes, data e um
-- código que muda a cada perfil, para não valer uma gravação antiga).
--
-- Escopo: vozes de terceiros servem só para conversa e demonstração dentro do
-- app. Nunca saem pelos canais externos (WhatsApp, email, Slack...).
CREATE TABLE voice_profiles (
    id                  UUID PRIMARY KEY,
    clone_id            UUID NOT NULL REFERENCES clones(id) ON DELETE CASCADE,
    owner_id            UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name                TEXT NOT NULL,
    relation            TEXT NOT NULL DEFAULT 'amigo'
                        CHECK (relation IN ('amigo', 'namorada', 'namorado', 'familia', 'colega', 'outro')),
    -- pending_consent: falta a pessoa gravar o consentimento
    -- collecting: consentiu, faltam amostras
    -- active: pronta para usar
    -- revoked: desativada (consentimento retirado); amostras apagadas
    status              TEXT NOT NULL DEFAULT 'pending_consent'
                        CHECK (status IN ('pending_consent', 'collecting', 'active', 'revoked')),
    scope               TEXT NOT NULL DEFAULT 'in_app_demo' CHECK (scope IN ('in_app_demo')),
    consent_code        TEXT NOT NULL,
    consent_text        TEXT NOT NULL,
    consent_terms_version TEXT NOT NULL,
    consent_audio       BYTEA,
    consent_transcript  TEXT,
    consent_score       REAL,
    consented_at        TIMESTAMPTZ,
    revoked_at          TIMESTAMPTZ,
    revoke_reason       TEXT,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX voice_profiles_clone_idx ON voice_profiles(clone_id, created_at);

CREATE TABLE voice_profile_samples (
    id          UUID PRIMARY KEY,
    profile_id  UUID NOT NULL REFERENCES voice_profiles(id) ON DELETE CASCADE,
    -- consent: a própria frase de consentimento (também serve de referência)
    -- reading: frases da leitura guiada
    kind        TEXT NOT NULL CHECK (kind IN ('consent', 'reading')),
    phrase_id   TEXT,
    mime        TEXT NOT NULL,
    data        BYTEA NOT NULL,
    transcript  TEXT,
    seconds     REAL NOT NULL DEFAULT 0,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX voice_profile_samples_idx ON voice_profile_samples(profile_id, created_at DESC);
CREATE UNIQUE INDEX voice_profile_samples_phrase_idx ON voice_profile_samples(profile_id, phrase_id) WHERE phrase_id IS NOT NULL;

-- Qual voz cada geração do Estúdio usou (NULL = a voz do dono).
ALTER TABLE media_jobs ADD COLUMN voice_profile_id UUID REFERENCES voice_profiles(id) ON DELETE CASCADE;
