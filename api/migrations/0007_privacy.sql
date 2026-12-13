-- Autorização única de privacidade: com ela, tudo fica liberado por padrão
-- (mídias e fontes de aprendizado, inclusive as que surgirem depois); a pessoa
-- desliga item por item em Privacidade.
ALTER TABLE clones ADD COLUMN privacy_consented_at TIMESTAMPTZ;
