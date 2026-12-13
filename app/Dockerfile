# Build web do app Flutter. Da raiz: docker build -f app/Dockerfile --build-arg API_URL=... .
FROM ghcr.io/cirruslabs/flutter:stable AS build
# A imagem parou no Flutter 3.44 (Dart 3.12) e o app pede Dart 3.14+: troca o SDK da
# própria imagem para a mesma versão usada no Mac.
ARG FLUTTER_VERSION=3.50.1
RUN cd "$(dirname "$(dirname "$(command -v flutter)")")" \
    && git fetch --depth 1 origin "refs/tags/$FLUTTER_VERSION:refs/tags/$FLUTTER_VERSION" \
    && git checkout -q "$FLUTTER_VERSION" \
    && flutter --version
WORKDIR /app
COPY app/pubspec.* ./
RUN flutter pub get
COPY app/ ./
ARG API_URL
RUN flutter build web --release --no-web-resources-cdn --dart-define=API_URL=$API_URL

FROM nginx:1.29-alpine
COPY deploy/nginx-spa.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/build/web /usr/share/nginx/html
