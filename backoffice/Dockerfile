# Build a partir da raiz do repositório: docker build -f backoffice/Dockerfile --build-arg API_URL=... .
FROM node:22-slim AS build
WORKDIR /app
COPY backoffice/package*.json ./
RUN npm ci
COPY backoffice/ ./
ARG API_URL
ENV VITE_API_URL=$API_URL
RUN npm run build

FROM nginx:1.29-alpine
COPY deploy/nginx-spa.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/dist /usr/share/nginx/html
