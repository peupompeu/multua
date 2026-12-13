-- Letra à mão: nova modalidade, amostras (páginas escritas e fotos de papel) e o
-- relatório de cada geração (caracteres improvisados, comparação com a amostra).
ALTER TABLE consents DROP CONSTRAINT IF EXISTS consents_modality_check;
ALTER TABLE consents ADD CONSTRAINT consents_modality_check
    CHECK (modality IN ('voice', 'image', 'video', 'handwriting'));

ALTER TABLE media_jobs DROP CONSTRAINT IF EXISTS media_jobs_modality_check;
ALTER TABLE media_jobs ADD CONSTRAINT media_jobs_modality_check
    CHECK (modality IN ('voice', 'image', 'video', 'handwriting'));
ALTER TABLE media_jobs ADD COLUMN options JSONB NOT NULL DEFAULT '{}';
ALTER TABLE media_jobs ADD COLUMN report JSONB;

ALTER TABLE media_references DROP CONSTRAINT IF EXISTS media_references_kind_check;
ALTER TABLE media_references ADD CONSTRAINT media_references_kind_check
    CHECK (kind IN ('voice', 'face', 'handwriting', 'paper'));
