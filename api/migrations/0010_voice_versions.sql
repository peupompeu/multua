-- Versões do perfil da voz do dono: de quais trechos sai o timbre. A mais nova é a
-- que está em uso; as anteriores contam a evolução no Estúdio.
CREATE TABLE voice_versions (
    id          UUID PRIMARY KEY,
    clone_id    UUID NOT NULL REFERENCES clones(id) ON DELETE CASCADE,
    clip_ids    UUID[] NOT NULL,
    seconds     REAL NOT NULL,
    -- Semelhança com a voz real, medida com as mesmas frases e os mesmos trechos:
    -- a do perfil anterior e a deste.
    before      REAL NOT NULL,
    similarity  REAL NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX voice_versions_clone_idx ON voice_versions(clone_id, created_at DESC);
