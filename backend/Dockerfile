# syntax=docker/dockerfile:1

FROM rust:1-slim-bookworm AS builder

WORKDIR /app

# Cache dependencies before copying full source
COPY Cargo.toml Cargo.lock* ./
RUN mkdir -p src migrations \
    && echo "pub fn _placeholder() {}" > src/lib.rs \
    && echo "fn main() {}" > src/main.rs \
    && cargo build --release \
    && rm -rf src

COPY src ./src
COPY migrations ./migrations

RUN touch src/lib.rs src/main.rs && cargo build --release

FROM debian:bookworm-slim AS runtime

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates tzdata \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --system app \
    && useradd --system --gid app --home /app --shell /usr/sbin/nologin app

WORKDIR /app

COPY --from=builder /app/target/release/contabilidad-backend /app/contabilidad-backend
COPY --from=builder /app/migrations /app/migrations

RUN mkdir -p /data/uploads && chown -R app:app /app /data/uploads

USER app

ENV BIND_ADDR=0.0.0.0:8080
ENV UPLOADS_DIR=/data/uploads

EXPOSE 8080

CMD ["/app/contabilidad-backend"]
