-- Onboarding por voz: o clone nasce no começo da conversa e só fica "pronto"
-- quando ela termina. Clones antigos já passaram pelo onboarding.
ALTER TABLE clones ADD COLUMN onboarded_at TIMESTAMPTZ;
UPDATE clones SET onboarded_at = created_at;
