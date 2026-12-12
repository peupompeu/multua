-- Referências da pessoa para gerar mídia: amostras de voz e fotos do rosto.
CREATE TABLE media_references (
    id          UUID PRIMARY KEY,
    clone_id    UUID NOT NULL REFERENCES clones(id) ON DELETE CASCADE,
    kind        TEXT NOT NULL CHECK (kind IN ('voice', 'face')),
    mime        TEXT NOT NULL,
    data        BYTEA NOT NULL,
    -- Transcrição do áudio de referência (melhora a clonagem de voz).
    transcript  TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX media_references_clone_idx ON media_references(clone_id, kind);

ALTER TABLE media_jobs
    ADD COLUMN result_mime TEXT,
    ADD COLUMN result BYTEA,
    ADD COLUMN started_at TIMESTAMPTZ,
    ADD COLUMN finished_at TIMESTAMPTZ;
