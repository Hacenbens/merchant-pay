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
# Security updates published since the base image was built (the Trivy gate fails on fixable
# CRITICAL issues, and the base image lags behind Alpine's fixes).
USER root
RUN apk upgrade --no-cache
# Rendered by the image's entrypoint (envsubst) into /etc/nginx/conf.d/default.conf at start.
COPY nginx/default.conf.template /etc/nginx/templates/default.conf.template
COPY nginx/nginx.conf /etc/nginx/nginx.conf
COPY --from=build /app/dist /usr/share/nginx/html
# Defaults for API_UPSTREAM / ORIGIN_SECRET are set at start by this script (sourced by the
# image's entrypoint), so no secret-looking variable is baked into the image.
COPY --chmod=0755 nginx/10-defaults.envsh /docker-entrypoint.d/10-defaults.envsh
ENV NGINX_ENVSUBST_FILTER="^(API_UPSTREAM|ORIGIN_SECRET)$"
USER 101
EXPOSE 8080
