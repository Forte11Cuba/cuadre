# Roadmap de Implementación y Despliegue (CI/CD)

> Guía paso a paso pensada para ejecutar cada sprint con tareas pequeñas, verificables y mínimo consumo de contexto.
> **Regla de trabajo por tarea:** Antes de codificar una tarea, leer solo la sección relevante de `DATABASE.md` y `API_CONTRACT.md`, implementar, y pasar el comando de verificación antes de seguir.

---

## Estructura Objetivo del Monorepo

```text
contabilidad/
├── docs/
│   ├── ARCHITECTURE.md
│   ├── DATABASE.md
│   ├── API_CONTRACT.md
│   └── ROADMAP.md
├── backend/
│   ├── Cargo.toml
│   ├── Dockerfile
│   ├── migrations/
│   │   └── 001_init.sql
│   ├── src/
│   │   ├── main.rs
│   │   ├── config.rs
│   │   ├── error.rs
│   │   ├── auth/            # Argon2id, JWT, refresh tokens, middleware UserRole
│   │   ├── accounts/        # Balances view, delivery_zones
│   │   ├── fx/              # Cliente yadio.io + cache DB/memoria + calculo fx_pnl_usd
│   │   ├── operations/      # Motor ledger, transiciones, settle-deposit, reversos, filtros
│   │   ├── attachments/     # Upload multipart + sha256 + descarga autenticada
│   │   ├── notifications/   # Tabla notifications + SSE broadcast + trait PushNotifier (FCM / Noop)
│   │   ├── stats/           # Summary + timeseries SQL
│   │   └── exports/         # Excel (rust_xlsxwriter) + PDF (typst / printpdf)
│   └── tests/               # Tests de integracion contables contra PostgreSQL real
├── frontend/
│   ├── pubspec.yaml
│   ├── Dockerfile           # Nginx/Caddy sirviendo build/web (~15 MB)
│   ├── lib/
│   │   ├── main.dart
│   │   ├── core/            # Theme Dual (Dark/Light), Dio + interceptor refresh, SSE, FCM
│   │   ├── models/          # DTOs sincronizados 1:1 con API_CONTRACT.md
│   │   ├── features/
│   │   │   ├── auth/        # Login + persistencia segura de tokens
│   │   │   ├── dashboard/   # 4 tarjetas de caja (Fisico/Retenido/Flotante/Disponible) + acciones rapidas
│   │   │   ├── pending/     # Bandeja de pendientes + "Por revisar" + cierre rapido de remesa/deposito
│   │   │   ├── ledger/      # Pizarra de eventos, filtros, detalle, comentarios, camara/foto
│   │   │   ├── forms/       # Formularios guiados por op_type (Remesa+Mensajeria, Renta+20%, Swap, etc.)
│   │   │   └── reports/     # Graficas fl_chart + descarga Excel/PDF
│   └── android/             # Config APK + firebase_messaging + flutter_local_notifications
├── deploy/
│   ├── docker-compose.yml   # postgres + backend (+ frontend-web opcional) + caddy
│   ├── Caddyfile
│   ├── .env.example
│   └── backup.sh            # Cron diario pg_dump comprimido
└── .github/
    └── workflows/
        ├── backend-docker.yml
        ├── frontend-web.yml
        └── frontend-apk.yml
```

---

## Sprint 1 — Cimientos Backend Rust + Motor Contable (PostgreSQL)

**Crates recomendados (`backend/Cargo.toml`):**
`axum`, `tokio`, `sqlx` (`postgres`, `runtime-tokio`, `uuid`, `chrono`, `rust_decimal`, `migrate`), `rust_decimal` (`serde-with-str`), `serde`, `serde_json`, `uuid`, `chrono`, `argon2`, `jsonwebtoken`, `sha2`, `tower-http` (`cors`, `trace`, `limit`), `reqwest`, `tracing`, `tracing-subscriber`.

**Tareas:**
- [ ] **1.1** Crear `deploy/docker-compose.dev.yml` (solo PostgreSQL 16 local) y `deploy/.env.example`.
- [ ] **1.2** Inicializar `backend/` en Rust, copiar `001_init.sql` de `docs/DATABASE.md`, correr migraciones al iniciar y crear bootstrap de los 2 usuarios (`admin` y `partner`) desde env vars.
- [ ] **1.3** Implementar módulo `auth/` (`/login`, `/refresh`, `/logout`, `/me`, extractor `AuthUser` y guard `RequireAdmin`).
- [ ] **1.4** Implementar módulo `fx/` (cliente `https://api.yadio.io/rate/CUP/USD` con `ceil`, caché 15 min, fallback DB) y `accounts/` (`GET /api/accounts/balances`, `GET /api/delivery-zones`).
- [ ] **1.5** Implementar módulo `operations/` — creación atómica de todos los `op_type` (incluyendo hijas vinculadas `remittance + partner_delivery_fee`, `moto_rental_mn + partner_commission`, `moto_rental_foreign + security_deposit`, `swap` con `fx_pnl_usd`, e `idempotency_key`).
- [ ] **1.6** Implementar ciclo de vida: `/hold`, `/confirm`, `/settle-deposit`, `/review`, `/cancel`, `/reverse`, `/adjustment`.
- [ ] **1.7** **Suite obligatoria de tests de integración (`cargo test`):**
  1. Remesa + Mensajería en USD y en CUP → valida `floating_out` → confirmar → valida `physical_balance` y `available_balance`.
  2. Fondeo `pending` → `floating_in` → confirmar → `completed`.
  3. Renta semanal MN + 20% partner → dos operaciones separadas, efecto neto correcto.
  4. Reserva extranjera (`held`) + Depósito de garantía (`held`) → liquidación con daño `$0`, parcial `$30`, total `$200` → verificar cero doble conteo y arqueo físico exacto.
  5. Swap USD→CUP, CUP→USD, USD→Clásica → verificar `fx_pnl_usd`.
  6. Idempotencia (mismo `idempotency_key` no duplica) + bloqueo de doble reverso + bloqueo de auto-revisión + permisos `partner` vs `admin`.

**Criterio de cierre Sprint 1:** `cargo test` 100% verde + `cargo clippy -- -D warnings` limpio.

---

## Sprint 2 — Pruebas (Fotos), Pizarra, Notificaciones (SSE + Silent FCM), Stats y Exports

**Crates adicionales:** `rust_xlsxwriter`, `printpdf` (o `typst`), `tokio-stream`, `async-trait`, `yup-oauth2` (o firma JWT RS256 directa para FCM HTTP v1).

**Tareas:**
- [ ] **2.1** Implementar `GET /api/operations` con todos los filtros combinables y `GET /api/operations/:id` completo.
- [ ] **2.2** Implementar `attachments/` (`POST` multipart máx 5 MB + `sha256`, `GET` autenticado) y `comments/` (`POST /comments`).
- [ ] **2.3** Implementar `notifications/`: tabla `notifications`, canal SSE (`GET /api/events/stream`), `POST /api/devices/token` y trait `PushNotifier` con `FcmSilentNotifier` (payload vacío estilo Mostro) + `NoopPushNotifier` para dev.
- [ ] **2.4** Implementar `stats/` (`/summary` y `/timeseries`) con separación estricta: Bitride Operación vs Bitride Capital vs Forte Envíos vs Tesorería (Swaps PnL) vs Partner Earnings.
- [ ] **2.5** Implementar `exports/` (`GET /api/exports/excel` con 4 hojas y `GET /api/exports/pdf` estado de cuenta).
- [ ] **2.6** Tests de integración de filtros, subida de foto, stats y descarga válida de `.xlsx` y `.pdf`.

**Criterio de cierre Sprint 2:** API 100% completa y verificada con `cargo test`.

---

## Sprint 3 — Frontend Flutter (Web + Android APK Operativa)

**Paquetes recomendados (`frontend/pubspec.yaml`):**
`flutter_riverpod`, `go_router`, `dio`, `flutter_secure_storage`, `intl`, `uuid`, `image_picker`, `flutter_image_compress`, `fl_chart`, `firebase_core`, `firebase_messaging`, `flutter_local_notifications`, `path_provider`, `share_plus` / descarga web.

**Tareas:**
- [ ] **3.1** Inicializar `frontend/` con arquitectura por features, **Tema Dual (Oscuro/Claro)** según `ARCHITECTURE.md` (con `tabularFigures()`), y shell responsive (`NavigationBar` móvil / `NavigationRail` web).
- [ ] **3.2** Login + cliente `Dio` con interceptor automático de refresh token + guardado seguro + generación automática de `idempotency_key` en cada formulario.
- [ ] **3.3** Pantalla **Cajas (Inicio)**: 4 tarjetas con Físico / Retenido / `+ Por recibir` / `- Por entregar` / Disponible (alerta roja si `< 0`), tasa `yadio.io` visible y accesos rápidos.
- [ ] **3.4** **Formularios guiados** por concepto:
  - Remesa (municipio La Habana → precarga tarifa, switch mensajería ON por defecto, selector `USD Efectivo` / `CUP Efectivo` con conversión en vivo).
  - Renta Semanal MN (switch 20% Partner ON por defecto).
  - Reserva Extranjeros + switch Depósito de Garantía.
  - Swap (cualquier caja → cualquier caja, muestra ganancia/pérdida cambiaria en vivo vs tasa `yadio`).
  - Fondeo, Mantenimiento, Inversión, Compra/Venta Moto, Ingreso/Egreso Genérico.
- [ ] **3.5** Pantalla **Pendientes**: pendientes de acción + pestaña *Por revisar*. Flujo de **Confirmar Entrega** con cámara directa + compresión `< 250 KB` (opcional, con badge `Sin prueba`) y modal **Cerrar Depósito** (monto de daños + devolución calculada).
- [ ] **3.6** Pantalla **Pizarra de Eventos**: lista filtrable por estado, caja, negocio, concepto, fechas, `Sin prueba` y `Sin revisar`, + pantalla de detalle con fotos, firmas (`creó / confirmó / revisó`), comentarios y botón Reversar (solo `admin`).
- [ ] **3.7** Conectar **SSE en tiempo real** (campanita in-app + auto-refresco) y **Silent FCM** en Android (`firebase_messaging` background handler → fetch `/api/notifications?unread_only=true` → `flutter_local_notifications`).

**Criterio de cierre Sprint 3:** `flutter analyze` sin warnings, build funcional tanto en `flutter build web` como en `flutter build apk --release`.

---

## Sprint 4 — Reportes UI, Docker y GitHub Actions (CI/CD Privado)

**Tareas:**
- [ ] **4.1** Pantalla **Reportes**: selector de período, KPIs Bitride (Operación vs Capital), Forte Envíos, Swaps PnL, Ganancias Partner, gráficas `fl_chart`, y botones **Exportar Excel** y **Exportar PDF** (Web descarga directa, APK abre/comparte archivo).
- [ ] **4.2** Crear `backend/Dockerfile` (multi-stage `rust:1-slim` → `debian:bookworm-slim` con usuario no-root, ~25 MB) y `frontend/Dockerfile` (build Flutter Web → `nginx:alpine`, ~15 MB).
- [ ] **4.3** Crear `deploy/docker-compose.yml` (PostgreSQL 16 + backend + frontend-web + Caddy con HTTPS automático) y `deploy/backup.sh` (`pg_dump` diario rotativo).
- [ ] **4.4** Crear los **3 workflows independientes de GitHub Actions** en `.github/workflows/`:

### Diseño de los 3 Workflows en GitHub Actions

1. **`.github/workflows/backend-docker.yml`**
   - **Trigger:** `push` a `main` solo si cambia `backend/**` (o `workflow_dispatch`).
   - **Pasos:** Levanta servicio `postgres:16` → `cargo test` → `docker/build-push-action` sobre `backend/Dockerfile` → publica en `ghcr.io/<owner>/contabilidad-backend:latest` y `:<sha>`.

2. **`.github/workflows/frontend-web.yml`**
   - **Trigger:** `push` a `main` solo si cambia `frontend/**` (o `workflow_dispatch`).
   - **Pasos:** `flutter analyze` → `flutter build web --release --dart-define=API_BASE_URL=${{ secrets.API_BASE_URL }}` → construye `frontend/Dockerfile` → publica en `ghcr.io/<owner>/contabilidad-web:latest` y `:<sha>`.

3. **`.github/workflows/frontend-apk.yml`**
   - **Trigger:** `push` de tag `v*` (ej. `v1.0.0`) o ejecución manual (`workflow_dispatch`).
   - **Pasos:**
     1. Decodifica desde GitHub Secrets (base64): `GOOGLE_SERVICES_JSON_B64`, `ANDROID_KEYSTORE_B64`, `ANDROID_KEY_PROPERTIES_B64`.
     2. Ejecuta `flutter build apk --release --dart-define=API_BASE_URL=${{ secrets.API_BASE_URL }}`.
     3. Crea un **GitHub Release** privado y adjunta `contabilidad-<version>.apk` listo para descargar e instalar en Android.

---

## Variables de Entorno y Secretos Necesarios (Checklist antes de Producción)

### Backend (`deploy/.env` en el VPS — nunca en Git)
- `DATABASE_URL=postgres://...`
- `JWT_SECRET=<64+ chars aleatorios>`
- `UPLOADS_DIR=/data/uploads`
- `CORS_ALLOWED_ORIGINS=https://tu-dominio.com`
- `INIT_ADMIN_USER`, `INIT_ADMIN_PASS`, `INIT_PARTNER_USER`, `INIT_PARTNER_PASS` *(solo primer arranque)*
- `FCM_PROJECT_ID`, `FCM_SERVICE_ACCOUNT_PATH=/secrets/service-account.json` *(opcional en dev; activa Silent FCM en prod)*

### GitHub Secrets (Repo Privado)
- `API_BASE_URL` (ej. `https://api.tu-dominio.com`)
- `GOOGLE_SERVICES_JSON_B64` *(para compilar la APK con Silent FCM)*
- `ANDROID_KEYSTORE_B64` y `ANDROID_KEY_PROPERTIES_B64` *(para firmar la APK release y permitir actualizar sin desinstalar)*
