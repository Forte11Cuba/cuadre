# Arquitectura del Sistema — Contabilidad (Bitride + Forte Envíos)

> **Fuente de verdad funcional y técnica.** Diseñado para mantener bajo acoplamiento, máxima claridad contable y fácil implementación por fases.

---

## 1. Objetivo y Alcance

Sistema contable y operativo privado para **2 usuarios** (`admin` fuera de Cuba y `partner` en Cuba) que controla el inventario y flujo de dinero **en Cuba** compartido entre dos negocios:

- **Bitride:** Renta semanal de motos en MN (CUP), alquiler a extranjeros (USD) con depósito de garantía, mantenimiento, inversión, compra y venta de motos.
- **Forte Envíos:** Entregas de remesas en Cuba (efectivo USD/CUP en La Habana y transferencias a tarjeta CUP / Tarjeta Clásica USD) y pago de mensajería al partner.
- **Tesorería compartida:** Fondeos enviados desde el exterior hacia Cuba y cambios entre cajas (swaps) en cualquier dirección registrando el **Precio de referencia** y el **Precio de cambio** (sin contar ganancia ni pérdida cambiaria).

**Fuera de alcance en v1:**
- Cuentas bancarias/cripto fuera de Cuba (solo se guarda un campo opcional `external_commission_usd` en remesas para fines estadísticos).
- Tabla de flota de motos individuales (`motorcycles`) — se deja para v2.
- Más de 2 usuarios (el diseño usa `role` extensible, pero v1 opera con 1 `admin` y 1 `partner`).

---

## 2. Stack Tecnológico

| Capa | Tecnología | Notas clave |
| :--- | :--- | :--- |
| **Base de Datos** | **PostgreSQL 16** | ACID estricto, `NUMERIC(14,2)` (nunca `float` para dinero), `JSONB` para metadata. |
| **Backend** | **Rust** (`axum`, `sqlx`, `tokio`, `rust_decimal`) | Tipado fuerte, compilación estática ligera (~25 MB Docker), `argon2` + `jsonwebtoken`, `rust_xlsxwriter` para Excel, `typst` o `printpdf` para PDF. |
| **Frontend** | **Flutter** (Web + Android APK) | `riverpod` (estado), `go_router` (rutas), `dio` (HTTP), `fl_chart` (gráficas), `image_picker` + `flutter_image_compress` (fotos), `firebase_messaging` + `flutter_local_notifications` (Silent FCM). |
| **Despliegue** | **Monorepo / 2 sistemas independientes** | `backend/` (Docker → GHCR), `frontend/` Web (Docker Nginx/Caddy → GHCR) y APK Android firmada (GitHub Releases). |

---

## 3. Cajas (Accounts) y Fórmulas de Saldo

En lugar de tablas separadas por divisa, todas las cajas viven en `accounts` y todos los movimientos en `operations` + `operation_legs`.

### Cajas iniciales (4)
| Código | Nombre | Moneda | Tipo |
| :--- | :--- | :---: | :---: |
| `usd_cash` | USD Efectivo | `USD` | `cash` |
| `usd_clasica` | USD Tarjeta Clásica | `USD` | `card` |
| `cup_cash` | CUP Efectivo | `CUP` | `cash` |
| `cup_card` | CUP Tarjeta (Bandec/BPA/Metro) | `CUP` | `card` |

### Definición exacta de saldos por caja (calculados, nunca editables a mano)

Cada operación tiene uno de 4 estados: `pending`, `held`, `completed`, `cancelled`.

| Métrica | Fórmula sobre `operation_legs` (`affects_balance = TRUE`) | Significado práctico |
| :--- | :--- | :--- |
| **Saldo Completado** (`completed_balance`) | `SUM(amount)` donde `status = 'completed'` | Dinero definitivo propio en caja. |
| **Retenido / Custodia** (`held_balance`) | `SUM(amount)` donde `status = 'held'` | Billetes físicos en caja que aún **no** son disponibles (reservas activas y depósitos de garantía). |
| **Saldo Físico** (`physical_balance`) | `completed_balance + held_balance` | **Conteo real de billetes/tarjeta hoy.** Siempre debe cuadrar con la caja física. |
| **Flotante Entrante** (`floating_in`) | `SUM(amount)` donde `status = 'pending' AND amount > 0` | `+ Por recibir` (fondeos en camino, reservas agendadas sin pagar, pata entrante de swap pendiente). |
| **Flotante Saliente** (`floating_out`) | `SUM(ABS(amount))` donde `status = 'pending' AND amount < 0` | `- Por entregar` (remesas y mensajerías pendientes, pata saliente de swap pendiente). |
| **Disponible Hoy** (`available_balance`) | `completed_balance - floating_out` | Lo que **de verdad** pueden gastar o entregar hoy. **Si `< 0` → Alerta roja de déficit.** |
| **Proyectado** (`projected_balance`) | `completed_balance + floating_in - floating_out` | Balance esperado al cerrarse todos los pendientes actuales. |

---

## 4. Catálogo Completo de Operaciones (`op_type`)

Todas las operaciones admiten:
- `comment` (texto inicial opcional)
- Hilo de comentarios posteriores (`operation_comments`)
- Fotos/comprobantes adjuntos (`attachments`, opcionales; cámara directa en APK)
- `idempotency_key` (UUID único generado por el cliente para evitar duplicados por mala señal en Cuba)

| `op_type` | Etiqueta UI | Negocio (`business_unit`) | Estado inicial típico | Regla contable clave |
| :--- | :--- | :--- | :---: | :--- |
| `remittance` | Remesa | `forte_envios` | `pending` | Salida (`-`) de cualquiera de las 4 cajas. Opcional: guarda `external_commission_usd` (solo stats). Switch por defecto ON para crear operación hija `partner_delivery_fee`. |
| `partner_delivery_fee` | Mensajería Partner | `forte_envios` | `pending` *(si vinculada)* o `completed` | Salida (`-`) de `usd_cash` o `cup_cash` (elegible al crear). Precarga tarifa del municipio de La Habana ($5/$6/$7 USD; si elige `cup_cash`, convierte usando tasa `yadio.io`, editable). Operación **aparte** enlazada vía `parent_operation_id`. |
| `funding` | Fondeo (Envío a Cuba) | `treasury` | `pending` | Entrada (`+`) a cualquiera de las 4 cajas. Entra a `floating_in` hasta que el partner confirme recepción. |
| `moto_rental_mn` | Renta Semanal MN | `bitride` | `completed` *(o `pending`)* | Entrada (`+`) a `cup_cash` o `cup_card`. Switch por defecto ON para crear operación hija `partner_commission` (20% por defecto, editable). |
| `partner_commission` | Pago % Partner | `bitride` | Igual al padre o `completed` | Salida (`-`) en caja elegida. Operación **aparte** enlazada vía `parent_operation_id`. |
| `moto_rental_foreign` | Alquiler Extranjeros | `bitride` | `pending` o `held` | Ciclo: `pending` (agendada) → `held` (pagada, reserva en curso) → `completed` (cerrada). Al cerrar, pasa a ingreso disponible real de Bitride. |
| `security_deposit` | Depósito de Garantía | `bitride` | `held` | Entrada (`+`) en custodia (`held`): suma a `physical_balance`, `0` efecto en `available_balance`. Al cerrar la reserva se liquida atómicamente (ver §5). |
| `deposit_refund` | Devolución de Garantía | `bitride` | `completed` | Hija de `security_deposit`. Salida (`-`) del efectivo devuelto al cliente (`refund_amount`). |
| `damage_charge` | Cobro de Seguro / Daños | `bitride` | `completed` | Hija de `security_deposit`. Reconocimiento de ingreso de Bitride (`damage_amount`) con `affects_balance = FALSE` porque el efectivo ya ingresó en `security_deposit` (evita doble conteo). |
| `swap` | Swap entre Cajas | `treasury` | `completed` o `pending` | 2 patas: `swap_out` (`-from_amount`) y `swap_in` (`+to_amount`) entre **cualquier par de cajas** y **cualquier dirección**. Muestra **Precio de referencia** (tasa Yadio/El Toque) y **Precio de cambio** pactado (`effective_fx_rate`), sin contar pérdida/ganancia cambiaria. |
| `maintenance` | Mantenimiento / Gasto | `bitride` | `completed` | Salida (`-`) operativa exclusiva de Bitride (mecánico, repuestos, aceite). |
| `investment` | Inversión | `bitride` | `completed` | Salida (`-`) de capital exclusiva de Bitride (equipamiento mayor, mejoras). |
| `moto_purchase` | Compra de Moto | `bitride` | `completed` *(o `pending`)* | Salida (`-`) de capital de flota Bitride. |
| `moto_sale` | Venta de Moto | `bitride` | `completed` *(o `pending`)* | Entrada (`+`) de capital de flota Bitride. |
| `generic_income` | Ingreso Genérico | Elegible (`bitride` / `forte_envios` / `general`) | `completed` o `pending` | Comodín de entrada con etiqueta libre en `metadata.label`. |
| `generic_expense` | Egreso Genérico | Elegible (`bitride` / `forte_envios` / `general`) | `completed` o `pending` | Comodín de salida con etiqueta libre en `metadata.label`. |
| `adjustment` | Reverso / Ajuste | Cualquiera | `completed` | Solo `admin`. Invierte las patas de una operación `completed` (`reverses_operation_id`) o cuadra arqueo físico sin borrar historial. |

---

## 5. Máquina de Estados y Reglas Especiales

### Transiciones válidas
```text
pending  ──► completed   (confirmar entrega / recepción / ejecución)
pending  ──► held        (solo moto_rental_foreign / security_deposit: cliente paga al recoger la moto)
pending  ──► cancelled   (cancelar con motivo obligatorio; libera saldo flotante)
held     ──► completed   (cerrar reserva / liquidar depósito)
held     ──► cancelled   (reserva cancelada devolviendo 100% antes de uso; requiere reverso si ya hubo entrega)
completed ──► [INMUTABLE] (nunca se edita ni se borra; correcciones solo vía op_type = 'adjustment')
```

### Liquidación atómica de Depósito de Garantía (`security_deposit`)
Supón depósito inicial `D = $200 USD` en `usd_cash` (`status = 'held'`):
1. Mientras dura la reserva: `usd_cash.physical_balance += 200`, `usd_cash.held_balance += 200`, `usd_cash.available_balance += 0`.
2. Al cerrar (`POST /api/operations/:id/settle-deposit`) con `damage_amount` (`0 <= damage <= D`) y `refund_amount = D - damage_amount`:
   - En **una sola transacción SQL**:
     1. El `security_deposit` padre pasa de `held` → `completed` (se consolida el ingreso histórico de `+$200` en la fecha original).
     2. Si `refund_amount > 0`: crea `deposit_refund` (`completed`, `parent_operation_id = deposit_id`, pata `usd_cash` `-refund_amount`, `affects_balance = TRUE`).
     3. Si `damage_amount > 0`: crea `damage_charge` (`completed`, `parent_operation_id = deposit_id`, pata `usd_cash` `+damage_amount`, **`affects_balance = FALSE`** — solo reconocimiento de ingreso para estadísticas de Bitride).
   - **Verificación matemática:**
     - Daño `$0` → `+200 - 200 = $0` neto en caja, `$0` ingreso Bitride.
     - Daño `$30` → `+200 - 170 = +$30` neto en caja, `+$30` ingreso Bitride (`damage_charge`).
     - Daño `$200` → `+200 - 0 = +$200` neto en caja, `+$200` ingreso Bitride (`damage_charge`).
     - El arqueo físico cuadra todos los días y nunca hay doble conteo.

### Operaciones vinculadas (`parent_operation_id`)
- Al crear una **Remesa** con mensajería activada: se crean 2 operaciones (`remittance` + `partner_delivery_fee`, ambas `pending`).
  - Al confirmar la remesa (`confirm`), el backend acepta `confirm_children: true` (default `true`) para confirmar la mensajería atómicamente en el mismo clic.
  - Al cancelar la remesa (`cancel`), cancela automáticamente las hijas `pending`.
- Al crear una **Renta Semanal MN** con 20% partner activado: se crean 2 operaciones (`moto_rental_mn` + `partner_commission`), ambas `completed` (o `pending` si se agenda).

### Tasa de referencia (`yadio.io`) y Precio de Cambio en Swaps
- El backend consulta `https://api.yadio.io/rate/CUP/USD`, aplica `ceil(rate)` (en Cuba no se usan centavos de CUP) y cachea el resultado en memoria + tabla `fx_rates` cada 15 minutos.
- En cada `swap` entre cajas se muestran únicamente dos valores neutros (sin contar ni mostrar ganancia/pérdida cambiaria en UI, Excel ni PDF):
  - **Precio de referencia:** tasa vigente Yadio/El Toque (`reference_fx_rate`, `1 USD = X CUP`).
  - **Precio de cambio:** tasa real pactada en la operación (`effective_fx_rate`, `1 USD = Y CUP` en cruces `USD↔CUP`).
- *(Nota técnica: el campo interno `fx_pnl_usd` puede permanecer almacenado en BD/API por compatibilidad, pero no se muestra ni se contabiliza en UI, reportes, Excel ni PDF).*

---

## 6. Matriz de Permisos (`admin` vs `partner`)

| Acción | `admin` (Tú) | `partner` (Cuba) |
| :--- | :---: | :---: |
| Ver cajas, saldos, pizarra, pendientes, estadísticas y exportar Excel/PDF | Sí | Sí |
| Crear `remittance` y `funding` | Sí | No *(configurable a futuro)* |
| Confirmar entrega de `remittance` / recepción de `funding` | Sí *(respaldo)* | Sí |
| Crear rentas, depósitos, mantenimiento, inversión, compra/venta moto, swaps, genéricas | Sí | Sí |
| Cerrar reserva (`moto_rental_foreign`) / liquidar depósito (`security_deposit`) | Sí | Sí *(queda sin revisar por Admin)* |
| Subir fotos/comprobantes y agregar comentarios | Sí | Sí |
| Marcar **Revisado / Visto bueno** (`reviewed_by`) | Sí *(solo ops de `partner`)* | Sí *(solo ops de `admin`)* |
| Cancelar operación `pending` | Sí *(cualquiera)* | Sí *(solo las creadas por él)* |
| Crear `adjustment` / Reverso sobre operación `completed` | Sí | No |
| Administrar cajas, tarifas de municipios y usuarios | Sí | No |

---

## 7. Notificaciones: Silent FCM (estilo Mostro) + SSE

### Flujo de notificación cuando la app está cerrada (Android APK)
1. Ocurre un evento relevante (ej. `admin` crea remesa `#142` o fondeo `#143`, o `partner` confirma entrega / cierra depósito / registra gasto).
2. El backend Rust inserta una fila en `notifications` para el otro usuario.
3. Si el otro usuario tiene una conexión **SSE** abierta → se empuja el evento en tiempo real a la UI.
4. Además, el backend Rust llama a **FCM HTTP v1** con un payload **data-only vacío** (Silent Push):
   ```json
   {
     "message": {
       "token": "<device_fcm_token>",
       "android": { "priority": "high" },
       "data": { "type": "sync", "notification_id": "<uuid>" }
     }
   }
   ```
   **Privacidad:** Ningún monto, nombre, municipio ni texto financiero pasa por servidores de Google.
5. En Android, el background handler de `firebase_messaging` despierta la app, consulta `GET /api/notifications/unread` a nuestro backend Rust (con JWT) y despliega una alerta nativa con `flutter_local_notifications`.
6. Al tocar la notificación, `go_router` navega directo a `/operations/:id`.

### Requisitos de configuración FCM (una sola vez)
- 1 proyecto gratuito en Firebase Console (plan Spark `$0/mes`).
- `google-services.json` (solo en build local / GitHub Secret en base64 para APK; **nunca** en Git).
- `service-account.json` (en el VPS como variable/archivo secreto `FCM_SERVICE_ACCOUNT_PATH`; si no está configurado en desarrollo, el backend usa `NoopPushNotifier` sin fallar).

---

## 8. Diseño Visual, Idioma y UX (Flutter Web + Android APK)

- **Regla estricta de idioma (100% Español en todo lo visible):**
  - El socio en Cuba no domina el inglés. **Ningún término en inglés** puede aparecer en pantallas, tablas, encabezados, botones, filtros, notificaciones, mensajes de error ni exportaciones Excel/PDF.
  - Traducciones obligatorias en UI y reportes:
    - `pending` → **Pendiente** · `held` → **Retenido** · `completed` → **Completada** · `cancelled` → **Cancelada**
    - `swap` → **Cambio** (o **Cambio entre cajas**) · `reference_fx_rate` → **Precio de referencia** · `effective_fx_rate` → **Precio de cambio**
    - `partner` → **Socio** · `partner_delivery_fee` → **Mensajería Socio** · `partner_commission` → **Pago % Socio**
    - `funding` → **Fondeo** · `remittance` → **Remesa** · `security_deposit` → **Depósito de garantía** · `deposit_refund` → **Devolución de garantía** · `damage_charge` → **Cobro de seguro / daños**
    - `physical_balance` → **Saldo físico** · `held_balance` → **Retenido** · `floating_in` → **Por recibir** · `floating_out` → **Por entregar** · `available_balance` → **Disponible** · `projected_balance` → **Proyectado**
  - Los identificadores internos en BD/API/código sí se mantienen en inglés, pero siempre se mapean a etiquetas en español en la UI y en los generadores de Excel/PDF.

- **Estilo:** Fintech moderno minimalista, alta legibilidad numérica, **Tema Dual (Oscuro por defecto + Claro para uso bajo sol en Cuba)** con interruptor en la barra superior.
- **Paleta base:**
  - Dark bg: `#0B0F17` · Surface/Card: `#131A26` · Border: `#232D3F` · Text: `#F1F5F9` / `#94A3B8`
  - Light bg: `#F8FAFC` · Surface/Card: `#FFFFFF` · Border: `#E2E8F0` · Text: `#0F172A` / `#475569`
- **Colores semánticos (invariables):**
  - Entradas / Completado / `+ Por recibir`: `#10B981` (Esmeralda)
  - Pendiente / `held` / `- Por entregar` / Badge `Sin prueba`: `#F59E0B` (Ámbar)
  - Salidas / Déficit (`Disponible < 0`) / Cancelada: `#EF4444` (Rojo coral)
  - Badge **Bitride**: `#F7931A` (Ámbar Bitcoin)
  - Badge **Forte Envíos**: `#0EA5E9` (Azul cian)
  - Badge **Tesorería**: `#8B5CF6` (Violeta)
- **Tipografía numérica:** Siempre `FontFeature.tabularFigures()` para alinear decimales y columnas.
- **Navegación responsive:**
  - Ancho `< 840px` (APK / móvil): `NavigationBar` inferior con 4 pestañas (**Cajas**, **Pendientes** con badge, **Pizarra**, **Reportes**) + FAB `+` para nueva operación.
  - Ancho `>= 840px` (Web / PC): `NavigationRail` lateral + tablas anchas con filtros en línea + panel lateral de detalle/foto.
- **Compresión de fotos (crítico para datos móviles en Cuba):**
  - En Flutter, antes de hacer `POST /api/operations/:id/attachments`, comprimir con `flutter_image_compress` (lado máximo `1280px`, JPEG calidad `75`, objetivo `< 250 KB`). El backend rechaza archivos `> 5 MB`.
