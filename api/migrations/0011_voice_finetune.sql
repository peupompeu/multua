-- Treino fino da voz no Mac: a variante que a pessoa escolheu depois de comparar
-- (0.6b-lora, 0.6b-full, 1.7b-lora ou 1.7b-full). NULL: a voz de sempre, pela referência.
ALTER TABLE clones ADD COLUMN voice_tuned TEXT;
