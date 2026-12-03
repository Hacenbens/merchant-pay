# ---- build: static assets ----------------------------------------------------------------------
FROM node:24-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY . .
# Build-time: Vite inlines it. Must match the API's DEMO_TODAY or dashboard and alerts disagree.
ARG VITE_DEMO_TODAY=2026-11-20
ENV VITE_DEMO_TODAY=${VITE_DEMO_TODAY}
RUN npm run build

# ---- runtime: unprivileged nginx (listens on 8080, runs as uid 101) ----------------------------
FROM nginxinc/nginx-unprivileged:1.29-alpine
# Rendered by the image's entrypoint (envsubst) into /etc/nginx/conf.d/default.conf at start.
COPY nginx/default.conf.template /etc/nginx/templates/default.conf.template
COPY nginx/nginx.conf /etc/nginx/nginx.conf
COPY --from=build /app/dist /usr/share/nginx/html
# API_UPSTREAM: the API Service. ORIGIN_SECRET: header CloudFront adds; empty = not enforced (local).
ENV API_UPSTREAM=api:8000 \
    ORIGIN_SECRET="" \
    NGINX_ENVSUBST_FILTER="^(API_UPSTREAM|ORIGIN_SECRET)$"
EXPOSE 8080
