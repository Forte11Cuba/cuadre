-- =========================================================
-- DETALLES DE CONTACTOS: AVATAR EMOJI Y CARNET DE IDENTIDAD
-- =========================================================

ALTER TABLE clients ADD COLUMN IF NOT EXISTS avatar_emoji TEXT;
ALTER TABLE recipients ADD COLUMN IF NOT EXISTS avatar_emoji TEXT;
ALTER TABLE recipients ADD COLUMN IF NOT EXISTS id_card TEXT;
