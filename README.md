# Contabilidad — Bitride & Forte Envíos

Sistema interno de tesorería y contabilidad operativa que unifica el flujo de caja en Cuba entre **Bitride** (renta de motos) y **Forte Envíos** (remesas a Cuba), accesible desde **Web** y **Android APK**.

## Estructura del Repositorio

```text
contabilidad/
├── docs/                  # Especificaciones técnicas completas (fuente de verdad)
│   ├── ARCHITECTURE.md    # Reglas de negocio, estados, permisos, notificaciones y UI
│   ├── DATABASE.md        # Esquema SQL PostgreSQL, vistas de saldo e invariantes ACID
│   ├── API_CONTRACT.md    # Endpoints REST, DTOs JSON, SSE y Silent FCM
│   └── ROADMAP.md         # Plan de implementación por sprints y workflows CI/CD
├── backend/               # Sistema 1: API en Rust (Axum + SQLx + PostgreSQL)
├── frontend/              # Sistema 2: App en Flutter (Web + Android APK)
├── deploy/                # Docker Compose, Caddy (HTTPS) y backups automáticos
└── .github/workflows/     # CI/CD independiente: Docker backend, Docker web y APK release
```

## Guía Rápida para Implementación

Lee los documentos en este orden antes de escribir código:

1. [ARCHITECTURE.md](docs/ARCHITECTURE.md) — Dominio, catálogo de operaciones, permisos, notificaciones (Silent FCM + SSE) y estilo visual.
2. [DATABASE.md](docs/DATABASE.md) — Esquema SQL completo listo para migración `001_init.sql` y fórmulas exactas de saldos.
3. [API_CONTRACT.md](docs/API_CONTRACT.md) — Contrato exacto entre Rust y Flutter (endpoints, payloads, filtros y reportes).
4. [ROADMAP.md](docs/ROADMAP.md) — Checklist ejecutable por sprints y configuración de GitHub Actions / Docker.
