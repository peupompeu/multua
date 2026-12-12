# Build web do app Flutter. Da raiz: docker build -f app/Dockerfile --build-arg API_URL=... .
FROM ghcr.io/cirruslabs/flutter:stable AS build
WORKDIR /app
COPY app/pubspec.* ./
RUN flutter pub get
COPY app/ ./
ARG API_URL
RUN flutter build web --release --no-web-resources-cdn --dart-define=API_URL=$API_URL

FROM nginx:1.29-alpine
COPY deploy/nginx-spa.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/build/web /usr/share/nginx/html
