-- =========================================================
-- FOTOS DE PERFIL DE CLIENTES Y DESTINATARIOS
-- =========================================================

ALTER TABLE clients ADD COLUMN IF NOT EXISTS avatar_path TEXT;
ALTER TABLE recipients ADD COLUMN IF NOT EXISTS avatar_path TEXT;
