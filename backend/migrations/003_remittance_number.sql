-- =========================================================
-- NUMERO PROPIO DE REMESA (SECUENCIAL INDEPENDIENTE DEL FOLIO)
-- =========================================================

CREATE SEQUENCE IF NOT EXISTS remittance_number_seq;

ALTER TABLE operations
    ADD COLUMN IF NOT EXISTS remittance_number BIGINT UNIQUE;

ALTER SEQUENCE remittance_number_seq OWNED BY operations.remittance_number;

WITH ordered AS (
    SELECT id, nextval('remittance_number_seq') AS seq_num
    FROM (
        SELECT id
        FROM operations
        WHERE op_type = 'remittance'
          AND remittance_number IS NULL
        ORDER BY folio ASC
    ) s
)
UPDATE operations o
SET remittance_number = ordered.seq_num
FROM ordered
WHERE o.id = ordered.id;
