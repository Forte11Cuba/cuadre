# Esquema de Base de Datos — PostgreSQL 16

> Este esquema está listo para copiarse directamente en `backend/migrations/001_init.sql`.
> Regla absoluta: **nunca usar `FLOAT`/`DOUBLE` para montos**, siempre `NUMERIC(14,2)` en SQL y `rust_decimal::Decimal` en Rust.

---

## 1. Migración Inicial (`001_init.sql`)

```sql
-- Extensiones
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- =========================================================
-- ENUMS
-- =========================================================

CREATE TYPE user_role AS ENUM ('admin', 'partner');

CREATE TYPE currency_code AS ENUM ('USD', 'CUP');

CREATE TYPE account_kind AS ENUM ('cash', 'card');

CREATE TYPE business_unit AS ENUM ('bitride', 'forte_envios', 'treasury', 'general');

CREATE TYPE op_status AS ENUM ('pending', 'held', 'completed', 'cancelled');

CREATE TYPE op_type AS ENUM (
    'remittance',           -- Entrega de remesa (Forte Envios)
    'partner_delivery_fee', -- Mensajeria pagada al partner (Forte Envios)
    'funding',              -- Envio/fondeo desde el exterior hacia Cuba (Treasury)
    'moto_rental_mn',       -- Renta semanal de motos en MN/CUP (Bitride)
    'partner_commission',   -- Pago % partner sobre renta (Bitride)
    'moto_rental_foreign',  -- Alquiler a extranjeros en USD (Bitride)
    'security_deposit',     -- Deposito de garantia en custodia (Bitride)
    'deposit_refund',       -- Devolucion de garantia al cerrar reserva (Bitride)
    'damage_charge',        -- Cobro de seguro/danos retenido del deposito (Bitride)
    'swap',                 -- Cambio entre dos cajas en cualquier direccion (Treasury)
    'maintenance',          -- Mantenimiento / gasto operativo (Bitride)
    'investment',           -- Inversion de capital (Bitride)
    'moto_purchase',        -- Compra de moto (Bitride)
    'moto_sale',            -- Venta de moto (Bitride)
    'generic_income',       -- Ingreso generico (negocio elegible)
    'generic_expense',      -- Egreso generico (negocio elegible)
    'adjustment'            -- Reverso o ajuste de cuadre (Solo admin)
);

CREATE TYPE leg_kind AS ENUM (
    'principal',
    'swap_out',
    'swap_in',
    'custody',
    'revenue_recognition',  -- Usado en damage_charge (affects_balance = FALSE)
    'adjustment'
);

CREATE TYPE audit_event_type AS ENUM (
    'created',
    'moved_to_held',
    'confirmed',
    'settled',
    'reviewed',
    'cancelled',
    'reversed',
    'attachment_added',
    'comment_added'
);

-- =========================================================
-- USUARIOS, SESIONES Y DISPOSITIVOS PUSH
-- =========================================================

CREATE TABLE users (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    username        TEXT NOT NULL UNIQUE,
    display_name    TEXT NOT NULL,
    role            user_role NOT NULL,
    password_hash   TEXT NOT NULL, -- Argon2id
    is_active       BOOLEAN NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE refresh_tokens (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id         UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    token_hash      TEXT NOT NULL UNIQUE, -- SHA-256 del token opaco
    device_label    TEXT,
    expires_at      TIMESTAMPTZ NOT NULL,
    revoked_at      TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_refresh_tokens_user ON refresh_tokens(user_id) WHERE revoked_at IS NULL;

CREATE TABLE device_tokens (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id         UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    platform        TEXT NOT NULL CHECK (platform IN ('android', 'web')),
    fcm_token       TEXT NOT NULL UNIQUE,
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_device_tokens_user ON device_tokens(user_id);

-- =========================================================
-- CAJAS, TARIFAS DE MENSAJERIA Y TASA DE CAMBIO (YADIO)
-- =========================================================

CREATE TABLE accounts (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    code            TEXT NOT NULL UNIQUE, -- usd_cash, usd_clasica, cup_cash, cup_card
    name            TEXT NOT NULL,
    currency        currency_code NOT NULL,
    kind            account_kind NOT NULL,
    is_active       BOOLEAN NOT NULL DEFAULT TRUE,
    sort_order      INT NOT NULL DEFAULT 0,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE delivery_zones (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    province        TEXT NOT NULL DEFAULT 'La Habana',
    municipality    TEXT NOT NULL,
    default_fee_usd NUMERIC(10,2) NOT NULL CHECK (default_fee_usd >= 0),
    is_active       BOOLEAN NOT NULL DEFAULT TRUE,
    UNIQUE (province, municipality)
);

CREATE TABLE fx_rates (
    id              BIGSERIAL PRIMARY KEY,
    source          TEXT NOT NULL DEFAULT 'yadio',
    cup_per_usd     NUMERIC(12,4) NOT NULL CHECK (cup_per_usd > 0),
    fetched_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_fx_rates_fetched ON fx_rates(fetched_at DESC);

-- =========================================================
-- OPERACIONES Y LIBRO MAYOR (LEDGER)
-- =========================================================

CREATE TABLE operations (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    folio                   BIGSERIAL NOT NULL UNIQUE,
    business_unit           business_unit NOT NULL,
    op_type                 op_type NOT NULL,
    status                  op_status NOT NULL,
    effective_at            TIMESTAMPTZ NOT NULL DEFAULT now(),

    -- Descripcion y notas
    description             TEXT NOT NULL DEFAULT '',
    comment                 TEXT,

    -- Vinculaciones entre operaciones
    parent_operation_id     UUID REFERENCES operations(id) ON DELETE RESTRICT,
    reverses_operation_id   UUID REFERENCES operations(id) ON DELETE RESTRICT,

    -- Campos financieros auxiliares (snapshots inmutables)
    reference_fx_rate       NUMERIC(12,4) CHECK (reference_fx_rate IS NULL OR reference_fx_rate > 0),
    effective_fx_rate       NUMERIC(12,4) CHECK (effective_fx_rate IS NULL OR effective_fx_rate > 0),
    fx_pnl_usd              NUMERIC(14,2), -- Ganancia (+) o perdida (-) cambiaria en swaps
    external_commission_usd NUMERIC(14,2) CHECK (external_commission_usd IS NULL OR external_commission_usd >= 0),

    -- Metadata extensible por tipo (ej. municipality, recipient, delivery_mode, label, damage_reason)
    metadata                JSONB NOT NULL DEFAULT '{}'::jsonb,

    -- Proteccion contra doble envio (mala senal en Cuba)
    idempotency_key         UUID UNIQUE,

    -- Firmas y auditoria
    created_by              UUID NOT NULL REFERENCES users(id),
    created_at              TIMESTAMPTZ NOT NULL DEFAULT now(),
    confirmed_by            UUID REFERENCES users(id),
    confirmed_at            TIMESTAMPTZ,
    reviewed_by             UUID REFERENCES users(id),
    reviewed_at             TIMESTAMPTZ,
    cancelled_by            UUID REFERENCES users(id),
    cancelled_at            TIMESTAMPTZ,
    cancel_reason           TEXT,

    -- Restricciones de integridad basica
    CHECK (status <> 'cancelled' OR (cancelled_by IS NOT NULL AND cancelled_at IS NOT NULL)),
    CHECK (reviewed_by IS NULL OR reviewed_by <> created_by)
);

-- Impide reversar dos veces la misma operacion
CREATE UNIQUE INDEX idx_operations_unique_reversal
    ON operations(reverses_operation_id)
    WHERE reverses_operation_id IS NOT NULL;

CREATE INDEX idx_operations_status ON operations(status);
CREATE INDEX idx_operations_type_date ON operations(op_type, effective_at DESC);
CREATE INDEX idx_operations_business_date ON operations(business_unit, effective_at DESC);
CREATE INDEX idx_operations_parent ON operations(parent_operation_id) WHERE parent_operation_id IS NOT NULL;
CREATE INDEX idx_operations_effective ON operations(effective_at DESC, folio DESC);
CREATE INDEX idx_operations_unreviewed ON operations(created_at DESC)
    WHERE status = 'completed' AND reviewed_by IS NULL;

CREATE TABLE operation_legs (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    operation_id    UUID NOT NULL REFERENCES operations(id) ON DELETE CASCADE,
    account_id      UUID NOT NULL REFERENCES accounts(id) ON DELETE RESTRICT,
    leg_kind        leg_kind NOT NULL DEFAULT 'principal',
    amount          NUMERIC(14,2) NOT NULL CHECK (amount <> 0), -- Positivo = entra, Negativo = sale
    currency        currency_code NOT NULL,
    affects_balance BOOLEAN NOT NULL DEFAULT TRUE, -- FALSE solo en damage_charge (reconocimiento de ingreso)
    note            TEXT
);

CREATE INDEX idx_legs_operation ON operation_legs(operation_id);
CREATE INDEX idx_legs_account ON operation_legs(account_id);

-- =========================================================
-- PRUEBAS (FOTOS), COMENTARIOS, AUDITORIA Y NOTIFICACIONES
-- =========================================================

CREATE TABLE attachments (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    operation_id    UUID NOT NULL REFERENCES operations(id) ON DELETE CASCADE,
    uploaded_by     UUID NOT NULL REFERENCES users(id),
    file_path       TEXT NOT NULL, -- Ruta relativa bajo UPLOADS_DIR
    original_name   TEXT NOT NULL,
    mime_type       TEXT NOT NULL,
    size_bytes      BIGINT NOT NULL CHECK (size_bytes > 0),
    sha256          TEXT NOT NULL,
    caption         TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_attachments_operation ON attachments(operation_id);

CREATE TABLE operation_comments (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    operation_id    UUID NOT NULL REFERENCES operations(id) ON DELETE CASCADE,
    author_id       UUID NOT NULL REFERENCES users(id),
    body            TEXT NOT NULL CHECK (length(trim(body)) > 0),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_comments_operation ON operation_comments(operation_id, created_at ASC);

CREATE TABLE audit_events (
    id              BIGSERIAL PRIMARY KEY,
    operation_id    UUID NOT NULL REFERENCES operations(id) ON DELETE CASCADE,
    actor_id        UUID NOT NULL REFERENCES users(id),
    event_type      audit_event_type NOT NULL,
    payload         JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_audit_operation ON audit_events(operation_id, created_at ASC);
CREATE INDEX idx_audit_created ON audit_events(created_at DESC);

CREATE TABLE notifications (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    recipient_id    UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    operation_id    UUID REFERENCES operations(id) ON DELETE CASCADE,
    title           TEXT NOT NULL,
    body            TEXT NOT NULL,
    kind            TEXT NOT NULL, -- remittance_pending, funding_pending, op_confirmed, deposit_settled, etc.
    read_at         TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_notifications_unread ON notifications(recipient_id, created_at DESC)
    WHERE read_at IS NULL;

-- =========================================================
-- VISTA DE SALDOS POR CAJA (FISICO, FLOTANTE, DISPONIBLE)
-- =========================================================

CREATE VIEW account_balances_v AS
SELECT
    a.id,
    a.code,
    a.name,
    a.currency,
    a.kind,
    a.sort_order,
    COALESCE(SUM(CASE
        WHEN o.status = 'completed' AND l.affects_balance THEN l.amount
        ELSE 0
    END), 0)::NUMERIC(14,2) AS completed_balance,

    COALESCE(SUM(CASE
        WHEN o.status = 'held' AND l.affects_balance THEN l.amount
        ELSE 0
    END), 0)::NUMERIC(14,2) AS held_balance,

    COALESCE(SUM(CASE
        WHEN o.status IN ('completed', 'held') AND l.affects_balance THEN l.amount
        ELSE 0
    END), 0)::NUMERIC(14,2) AS physical_balance,

    COALESCE(SUM(CASE
        WHEN o.status = 'pending' AND l.affects_balance AND l.amount > 0 THEN l.amount
        ELSE 0
    END), 0)::NUMERIC(14,2) AS floating_in,

    COALESCE(SUM(CASE
        WHEN o.status = 'pending' AND l.affects_balance AND l.amount < 0 THEN ABS(l.amount)
        ELSE 0
    END), 0)::NUMERIC(14,2) AS floating_out,

    (
        COALESCE(SUM(CASE
            WHEN o.status = 'completed' AND l.affects_balance THEN l.amount
            ELSE 0
        END), 0)
        -
        COALESCE(SUM(CASE
            WHEN o.status = 'pending' AND l.affects_balance AND l.amount < 0 THEN ABS(l.amount)
            ELSE 0
        END), 0)
    )::NUMERIC(14,2) AS available_balance,

    (
        COALESCE(SUM(CASE
            WHEN o.status = 'completed' AND l.affects_balance THEN l.amount
            ELSE 0
        END), 0)
        +
        COALESCE(SUM(CASE
            WHEN o.status = 'pending' AND l.affects_balance AND l.amount > 0 THEN l.amount
            ELSE 0
        END), 0)
        -
        COALESCE(SUM(CASE
            WHEN o.status = 'pending' AND l.affects_balance AND l.amount < 0 THEN ABS(l.amount)
            ELSE 0
        END), 0)
    )::NUMERIC(14,2) AS projected_balance
FROM accounts a
LEFT JOIN operation_legs l ON l.account_id = a.id
LEFT JOIN operations o ON o.id = l.operation_id
WHERE a.is_active = TRUE
GROUP BY a.id, a.code, a.name, a.currency, a.kind, a.sort_order
ORDER BY a.sort_order ASC;

-- =========================================================
-- DATOS SEMILLA (4 CAJAS + 15 MUNICIPIOS LA HABANA)
-- =========================================================

INSERT INTO accounts (code, name, currency, kind, sort_order) VALUES
    ('usd_cash',    'USD Efectivo',        'USD', 'cash', 1),
    ('usd_clasica', 'USD Tarjeta Clásica', 'USD', 'card', 2),
    ('cup_cash',    'CUP Efectivo',        'CUP', 'cash', 3),
    ('cup_card',    'CUP Tarjeta',         'CUP', 'card', 4);

INSERT INTO delivery_zones (province, municipality, default_fee_usd) VALUES
    ('La Habana', 'Centro Habana',          5.00),
    ('La Habana', 'La Habana Vieja',        5.00),
    ('La Habana', 'Plaza de la Revolución', 5.00),
    ('La Habana', 'Playa',                  5.00),
    ('La Habana', 'Arroyo Naranjo',         5.00),
    ('La Habana', 'Boyeros',                5.00),
    ('La Habana', 'Diez de Octubre',        5.00),
    ('La Habana', 'Marianao',               5.00),
    ('La Habana', 'Cerro',                  5.00),
    ('La Habana', 'La Lisa',                5.00),
    ('La Habana', 'San Miguel del Padrón',  5.00),
    ('La Habana', 'Cotorro',                6.00),
    ('La Habana', 'Regla',                  6.00),
    ('La Habana', 'Guanabacoa',             7.00),
    ('La Habana', 'La Habana del Este',     7.00);
```

---

## 2. Invariantes que el Backend Rust DEBE Validar (en cada transacción)

1. **Moneda coherente:** Toda pata `operation_legs` debe cumplir `leg.currency == account.currency`.
2. **Signos obligatorios por `op_type`:**
   - **Entradas (`amount > 0`):** `funding`, `moto_rental_mn`, `moto_rental_foreign`, `security_deposit`, `damage_charge`, `moto_sale`, `generic_income`.
   - **Salidas (`amount < 0`):** `remittance`, `partner_delivery_fee`, `partner_commission`, `deposit_refund`, `maintenance`, `investment`, `moto_purchase`, `generic_expense`.
   - **Swap (`swap`):** Exactamente 2 patas: una `swap_out` (`amount < 0`) en `from_account` y una `swap_in` (`amount > 0`) en `to_account`, con `from_account != to_account`.
   - **Reverso (`adjustment` con `reverses_operation_id`):** Copia exacta de todas las patas de la operación original con `amount = -orig.amount` y mismo `affects_balance`.
3. **Inmutabilidad:** Si `operation.status IN ('completed', 'cancelled')`, rechazar (`409 Conflict`) cualquier intento de cambiar monto, caja o estado.
4. **Liquidación de depósito (`settle-deposit`):**
   - Solo permitido si `op_type == 'security_deposit'` y `status == 'held'`.
   - Exige `0 <= damage_amount <= deposit_amount` y `refund_amount = deposit_amount - damage_amount`.
   - Ejecuta `SELECT ... FOR UPDATE` sobre la operación padre para evitar carreras concurrentes.
5. **Revisión cruzada:** `reviewed_by` nunca puede ser igual a `created_by` (también protegido con `CHECK` en SQL).
6. **Idempotencia:** Si llega un `POST` con un `idempotency_key` ya existente, devolver `200 OK` con la operación original en lugar de duplicarla.
7. **Semilla de usuarios iniciales:** Se ejecuta mediante un comando CLI/bootstrap en Rust (`cargo run --bin seed` o al arrancar si `users` está vacía leyendo `INIT_ADMIN_USER`, `INIT_ADMIN_PASS`, `INIT_PARTNER_USER`, `INIT_PARTNER_PASS` del entorno, hasheados con Argon2id).
