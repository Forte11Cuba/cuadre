# Etapa 1: Compilación de Flutter Web
FROM ghcr.io/cirruslabs/flutter:stable AS builder

ARG API_BASE_URL=http://127.0.0.1:8080

WORKDIR /app

COPY pubspec.* ./
RUN flutter pub get

COPY . .
RUN flutter analyze
RUN flutter build web --release --no-tree-shake-icons --pwa-strategy=none --dart-define=API_BASE_URL=${API_BASE_URL}

# Etapa 2: Servidor ligero Nginx con soporte SPA
FROM nginx:alpine

COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=builder /app/build/web /usr/share/nginx/html

EXPOSE 80

CMD ["nginx", "-g", "daemon off;"]
