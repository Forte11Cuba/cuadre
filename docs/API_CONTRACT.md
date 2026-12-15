# Contrato de API — Backend Rust ↔ Frontend Flutter

> **Convenciones obligatorias:**
> - Base URL: `/api`
> - **Montos y tasas en JSON siempre como string decimal** (ej. `"100.00"`, `"49000.00"`, `"490.00"`) para evitar pérdida de precisión en Flutter Web (JS floats). En Rust usar `rust_decimal::Decimal` con `serde-with-str`.
> - Fechas en ISO-8601 UTC (`"2026-12-14T23:00:00Z"`).
> - Autenticación: `Authorization: Bearer <access_token>` (JWT HS256/EdDSA, TTL `15 min`) + `refresh_token` opaco (TTL `30 días`, rotado en cada refresh).
> - Error estándar:
>   ```json
>   { "error": { "code": "INVALID_TRANSITION", "message": "La operación ya está completada." } }
>   ```

---

## 1. Salud y Autenticación

### `GET /api/health` *(público)*
```json
{ "status": "ok", "version": "0.1.0", "db": "ok" }
```

### `POST /api/auth/login` *(público)*
Request:
```json
{ "username": "partner", "password": "...", "device_label": "Xiaomi Redmi Cuba" }
```
Response `200`:
```json
{
  "access_token": "eyJ...",
  "refresh_token": "rt_...",
  "expires_in_secs": 900,
  "user": { "id": "uuid", "username": "partner", "display_name": "Socio Cuba", "role": "partner" }
}
```

### `POST /api/auth/refresh` *(público)*
Request: `{ "refresh_token": "rt_..." }` → Response `200` igual a `/login` (revoca el token anterior y emite uno nuevo).

### `POST /api/auth/logout` *(autenticado)*
Request: `{ "refresh_token": "rt_...", "fcm_token": "opcional" }` → `204 No Content`.

### `GET /api/auth/me` *(autenticado)*
Devuelve `{ "id", "username", "display_name", "role" }`.

---

## 2. Cajas, Tasa Yadio y Municipios

### `GET /api/accounts/balances`
Devuelve las 4 cajas (desde `account_balances_v`) + resumen global equivalente en USD usando la tasa `yadio` vigente:
```json
{
  "fx_rate": { "cup_per_usd": "490.00", "source": "yadio", "fetched_at": "2026-12-14T23:00:00Z", "stale": false },
  "accounts": [
    {
      "id": "uuid",
      "code": "usd_cash",
      "name": "USD Efectivo",
      "currency": "USD",
      "kind": "cash",
      "completed_balance": "500.00",
      "held_balance": "320.00",
      "physical_balance": "820.00",
      "floating_in": "300.00",
      "floating_out": "105.00",
      "available_balance": "395.00",
      "projected_balance": "695.00",
      "has_deficit": false
    }
  ],
  "totals_usd_equiv": {
    "physical_usd": "1420.50",
    "available_usd": "995.50",
    "projected_usd": "1295.50",
    "held_usd": "320.00"
  }
}
```

### `GET /api/fx/latest`
Devuelve la tasa actual cacheada de `yadio.io` (`POST /api/fx/refresh` fuerza refresco manual si hace falta).

### `GET /api/delivery-zones`
Lista de municipios activos de La Habana con su `default_fee_usd` (`5.00`, `6.00`, `7.00`).
`PATCH /api/delivery-zones/:id` *(solo `admin`)* permite editar la tarifa por defecto.

---

## 3. Operaciones (Pizarra de Eventos y Creación)

### `GET /api/operations` (Pizarra de Eventos con filtros combinables)
Query params (todos opcionales):
- `status`: `pending,held,completed,cancelled` (acepta múltiples separados por coma)
- `account_code`: `usd_cash` | `usd_clasica` | `cup_cash` | `cup_card`
- `business_unit`: `bitride` | `forte_envios` | `treasury` | `general`
- `op_type`: uno o varios separados por coma
- `unreviewed_only`: `true` (operaciones `completed` con `reviewed_by IS NULL` creadas por el otro usuario)
- `missing_proof_only`: `true` (remesas/entregas completadas con `attachments_count == 0`)
- `from` / `to`: ISO-8601 (`effective_at >= from AND effective_at <= to`)
- `q`: búsqueda de texto en `folio`, `description`, `comment` y `metadata`
- `limit` (default `30`, max `100`) y `offset` (default `0`)

Response `200`:
```json
{
  "items": [
    {
      "id": "uuid",
      "folio": 142,
      "business_unit": "forte_envios",
      "op_type": "remittance",
      "status": "pending",
      "effective_at": "2026-12-14T23:05:00Z",
      "description": "Remesa USD Efectivo · Playa",
      "comment": "Entregar a María en calle 42",
      "parent_operation_id": null,
      "reverses_operation_id": null,
      "reference_fx_rate": "490.00",
      "effective_fx_rate": null,
      "fx_pnl_usd": null,
      "external_commission_usd": "10.00",
      "metadata": { "municipality": "Playa", "delivery_mode": "efectivo" },
      "legs": [
        { "account_code": "usd_cash", "account_name": "USD Efectivo", "leg_kind": "principal", "amount": "-100.00", "currency": "USD", "affects_balance": true }
      ],
      "children_summary": [
        { "id": "uuid-2", "folio": 143, "op_type": "partner_delivery_fee", "status": "pending", "amount": "-5.00", "currency": "USD", "account_code": "usd_cash" }
      ],
      "attachments_count": 0,
      "comments_count": 1,
      "created_by": { "id": "uuid", "display_name": "Admin", "role": "admin" },
      "created_at": "2026-12-14T23:05:00Z",
      "confirmed_by": null,
      "confirmed_at": null,
      "reviewed_by": null,
      "reviewed_at": null
    }
  ],
  "total": 1
}
```

### `GET /api/operations/:id`
Devuelve el objeto completo de la operación + listas completas de `attachments`, `comments`, `children` y `audit_events`.

### `POST /api/operations` (Creación atómica por tipo)
Siempre acepta `idempotency_key` (UUID generado por Flutter). El cuerpo es un objeto discriminado por `op_type`:

1. **Remesa (`remittance`) — *solo `admin`*:**
   ```json
   {
     "op_type": "remittance",
     "idempotency_key": "uuid",
     "account_code": "usd_cash",
     "amount": "100.00",
     "municipality": "Playa",
     "recipient": "María Pérez",
     "external_commission_usd": "10.00",
     "comment": "Entregar hoy antes de las 5pm",
     "delivery_fee": {
       "enabled": true,
       "account_code": "usd_cash",
       "amount": "5.00"
     }
   }
   ```
   *(Si `delivery_fee.enabled == true`, crea atómicamente la operación hija `partner_delivery_fee` en `delivery_fee.account_code` — `usd_cash` o `cup_cash` — con `status = 'pending'`).*

2. **Fondeo (`funding`) — *solo `admin`*:**
   ```json
   { "op_type": "funding", "idempotency_key": "uuid", "account_code": "usd_clasica", "amount": "500.00", "comment": "Envío para remesas de la semana" }
   ```

3. **Renta Semanal MN (`moto_rental_mn`):**
   ```json
   {
     "op_type": "moto_rental_mn",
     "idempotency_key": "uuid",
     "account_code": "cup_cash",
     "amount": "20000.00",
     "status": "completed",
     "comment": "Semana 50 moto MN #1",
     "partner_commission": {
       "enabled": true,
       "pct": "20.00",
       "amount": "4000.00",
       "account_code": "cup_cash"
     }
   }
   ```

4. **Alquiler Extranjeros (`moto_rental_foreign`) + Depósito opcional:**
   ```json
   {
     "op_type": "moto_rental_foreign",
     "idempotency_key": "uuid",
     "account_code": "usd_cash",
     "amount": "120.00",
     "status": "held",
     "comment": "Reserva 3 días turista alemán",
     "security_deposit": {
       "enabled": true,
       "account_code": "usd_cash",
       "amount": "200.00"
     }
   }
   ```
   *(Crea `moto_rental_foreign` en `pending` o `held`, y si `security_deposit.enabled`, crea la operación hija `security_deposit` en `held` si la renta ya se pagó o en `pending` si está agendada).*

5. **Swap (`swap`) — cualquier dirección:**
   ```json
   {
     "op_type": "swap",
     "idempotency_key": "uuid",
     "from_account_code": "usd_cash",
     "from_amount": "200.00",
     "to_account_code": "cup_cash",
     "to_amount": "100000.00",
     "status": "completed",
     "comment": "Cambio en la calle a 500"
   }
   ```
   *(El backend calcula automáticamente `reference_fx_rate` desde `yadio.io`, `effective_fx_rate` y `fx_pnl_usd`).*

6. **Bitride Capital / Operación (`maintenance`, `investment`, `moto_purchase`, `moto_sale`):**
   ```json
   { "op_type": "maintenance", "idempotency_key": "uuid", "account_code": "cup_cash", "amount": "8000.00", "status": "completed", "comment": "Cambio de aceite y frenos" }
   ```

7. **Genéricas y Pagos Sueltos (`generic_income`, `generic_expense`, `partner_delivery_fee`, `partner_commission`, `security_deposit`):**
   ```json
   {
     "op_type": "generic_expense",
     "idempotency_key": "uuid",
     "business_unit": "general",
     "account_code": "usd_cash",
     "amount": "25.00",
     "status": "completed",
     "label": "Préstamo mecánico",
     "comment": "Devuelve el viernes"
   }
   ```

---

## 4. Acciones de Ciclo de Vida (Transiciones)

| Endpoint | Quién | Acción |
| :--- | :--- | :--- |
| `POST /api/operations/:id/hold` | Ambos | `pending → held` (cuando el turista llega y paga renta + depósito). |
| `POST /api/operations/:id/confirm` | Ambos | `pending/held → completed`. Body: `{ "confirm_children": true, "to_amount_override": null, "comment": "..." }` (`to_amount_override` permite ajustar el monto final de un swap que nació `pending`). |
| `POST /api/operations/:id/settle-deposit` | Ambos | Liquida un `security_deposit` en `held`. Body: `{ "damage_amount": "30.00", "refund_account_code": "usd_cash", "damage_reason": "Espejo roto" }`. Crea `deposit_refund` (`-170`) y `damage_charge` (`+30`, `affects_balance=false`) atómicamente. |
| `POST /api/operations/:id/review` | El otro usuario | Marca `reviewed_by = current_user`, `reviewed_at = now()`. Falla `400` si intenta auto-revisar su propia operación. |
| `POST /api/operations/:id/cancel` | `admin` cualquiera; `partner` solo suyas | `pending/held → cancelled`. Body: `{ "reason": "..." }` (obligatorio). Cancela hijas `pending`. |
| `POST /api/operations/:id/reverse` | Solo `admin` | Crea operación `adjustment` (`completed`) con `reverses_operation_id = :id` e invierte todas las patas. Body: `{ "reason": "..." }`. |
| `POST /api/operations/adjustment` | Solo `admin` | Ajuste manual de cuadre de caja (`account_code`, `signed_amount`, `business_unit`, `reason`). |

---

## 5. Pruebas (Fotos) y Comentarios

- `POST /api/operations/:id/attachments` — `multipart/form-data` (`file` máx. `5 MB`, JPEG/PNG/WebP/PDF + `caption` opcional). Calcula `sha256`, guarda en `UPLOADS_DIR/YYYY/MM/<uuid>.<ext>` y registra `audit_event`.
- `GET /api/attachments/:id` — Descarga autenticada con header `Authorization: Bearer ...` (en Flutter se muestra usando caché con token).
- `POST /api/operations/:id/comments` — Body: `{ "body": "Texto del comentario" }`.

---

## 6. Notificaciones (SSE + Silent FCM)

- `POST /api/devices/token` — Registra/actualiza token FCM del dispositivo actual: `{ "platform": "android", "fcm_token": "..." }`.
- `GET /api/notifications?unread_only=true&limit=50` — Lista de notificaciones del usuario actual (usado tanto por la campanita como por el background handler de Silent FCM en Android).
- `POST /api/notifications/:id/read` y `POST /api/notifications/read-all`.
- `GET /api/events/stream` — **Server-Sent Events (SSE)** autenticado. Emite eventos JSON ligeros (`operation_created`, `operation_updated`, `balance_changed`, `notification_created`) para refrescar la UI en vivo en Web y APK abierta.

---

## 7. Estadísticas y Exportaciones

### `GET /api/stats/summary?from=ISO&to=ISO`
Devuelve métricas exactas del período:
- **`bitride_operating`:** rentas MN brutas (CUP y equiv. USD), rentas extranjeros (USD), cobros de daños (`damage_charge`), pagos % partner, mantenimiento, **utilidad operativa neta**.
- **`bitride_capital`:** compras de moto, ventas de moto, inversiones, **flujo neto de capital**.
- **`forte_envios`:** volumen total entregado en USD y en CUP (y equiv. USD), total mensajería pagada al partner, total `external_commission_usd` (informativo), cantidad de remesas y conteo `sin_prueba`.
- **`treasury`:** total fondeos recibidos del exterior, volumen de swaps y **ganancia/pérdida cambiaria acumulada (`fx_pnl_usd`)**.
- **`partner_earnings`:** total cobrado por el partner desglosado en `partner_commission` (Bitride) + `partner_delivery_fee` (Forte Envíos).

### `GET /api/stats/timeseries?from=ISO&to=ISO&bucket=day|week|month`
Series temporales listas para graficar en `fl_chart` (ingresos Bitride, gastos Bitride, volumen Forte Envíos, fondeos, PnL swaps).

### `GET /api/exports/excel?from=ISO&to=ISO&...`
Genera y descarga `estado-cuenta-YYYYMMDD.xlsx` (`rust_xlsxwriter`) con 4 hojas:
1. `Resumen Cajas`
2. `Pizarra Operaciones` (respeta los mismos filtros que `GET /api/operations`)
3. `Bitride` (Operación vs Capital)
4. `Forte Envios y Partner`

### `GET /api/exports/pdf?from=ISO&to=ISO&...`
Genera y descarga `estado-cuenta-YYYYMMDD.pdf` con encabezado del período, tabla de saldos por caja (Físico, Retenido, Flotante, Disponible), resumen por negocio y tabla de movimientos firmados.
