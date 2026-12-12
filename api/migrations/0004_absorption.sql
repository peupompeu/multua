-- Aprendizado passivo: o clone absorve o que a pessoa já escreve e fala.

ALTER TABLE samples
    ADD COLUMN kind TEXT NOT NULL DEFAULT 'text' CHECK (kind IN ('text', 'speech')),
    ADD COLUMN external_id TEXT,
    ADD COLUMN contact TEXT,
    ADD COLUMN occurred_at TIMESTAMPTZ;
CREATE UNIQUE INDEX samples_external_idx ON samples(clone_id, source, external_id) WHERE external_id IS NOT NULL;
CREATE INDEX samples_recent_idx ON samples(clone_id, source, created_at DESC);

-- Fontes que a pessoa ligou, com o aceite dos termos (dados de voz e rosto são
-- dados pessoais sensíveis na LGPD: o consentimento é específico por fonte).
CREATE TABLE absorption_sources (
    clone_id        UUID NOT NULL REFERENCES clones(id) ON DELETE CASCADE,
    source          TEXT NOT NULL,
    enabled         BOOLEAN NOT NULL DEFAULT false,
    terms_version   TEXT,
    consented_at    TIMESTAMPTZ,
    items           INTEGER NOT NULL DEFAULT 0,
    last_run_at     TIMESTAMPTZ,
    last_error      TEXT,
    PRIMARY KEY (clone_id, source)
);

ALTER TABLE clones ADD COLUMN auto_train BOOLEAN NOT NULL DEFAULT true;

ALTER TABLE media_references
    ADD COLUMN source TEXT NOT NULL DEFAULT 'upload',
    ADD COLUMN external_id TEXT,
    ADD COLUMN meta JSONB NOT NULL DEFAULT '{}'::jsonb;
CREATE UNIQUE INDEX media_references_external_idx ON media_references(clone_id, source, external_id) WHERE external_id IS NOT NULL;

-- Vetores do rosto (128 dimensões) do escaneamento, usados para achar a pessoa nas fotos.
CREATE TABLE face_embeddings (
    id            UUID PRIMARY KEY,
    clone_id      UUID NOT NULL REFERENCES clones(id) ON DELETE CASCADE,
    reference_id  UUID NOT NULL REFERENCES media_references(id) ON DELETE CASCADE,
    vector        REAL[] NOT NULL,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX face_embeddings_clone_idx ON face_embeddings(clone_id);
