# Build stages run on the build host's platform (no emulation); Go cross-compiles.
FROM --platform=$BUILDPLATFORM tonistiigi/xx AS xx

# Stage 0: Build frontend (static output, platform-independent)
FROM --platform=$BUILDPLATFORM node:25-alpine AS frontend
WORKDIR /app/frontend
COPY frontend/package*.json ./
RUN --mount=type=cache,target=/root/.npm npm ci --ignore-scripts
COPY frontend/ .
RUN npm run build

# Stage 1: Build the Flutter web app, served at /app/
FROM --platform=$BUILDPLATFORM debian:trixie-slim AS app
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl git unzip xz-utils \
    && rm -rf /var/lib/apt/lists/*
# Cloned, as Flutter publishes no Linux arm64 archive.
ARG FLUTTER_VERSION=3.44.8
RUN git clone --quiet --depth 1 --branch "$FLUTTER_VERSION" https://github.com/flutter/flutter.git /flutter
ENV PATH=/flutter/bin:$PATH
RUN flutter config --no-analytics && flutter precache --web
WORKDIR /app/mobile
COPY mobile/pubspec.yaml mobile/pubspec.lock ./
RUN flutter pub get --enforce-lockfile
COPY mobile/fonts/ fonts/
COPY mobile/web/ web/
COPY mobile/lib/ lib/
RUN flutter build web --release --base-href /app/ --no-web-resources-cdn

# Stage 2: Build Go binary
FROM --platform=$BUILDPLATFORM golang:1.25-alpine AS backend
ENV GOCACHE=/root/.cache/go-build
COPY --from=xx / /
ARG TARGETPLATFORM

# Add Maintainer Info
LABEL maintainer="William Floyd <github@notmy.space>"

# Set the Current Working Directory inside the container
WORKDIR /app
# cgo deps (go-sqlite3, chai2010/webp) vendor their C sources; only a target C toolchain is needed.
RUN apk add --no-cache clang lld
RUN xx-apk add --no-cache gcc musl-dev
COPY go.mod go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download
COPY main.go main.go
COPY backend/ backend/
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=1 xx-go build -ldflags="-extldflags -static" -o main . && xx-verify --static main && mkdir -p /tmp

# Stage 3: Final image
FROM scratch
WORKDIR /
COPY --from=backend /app/main /app/main
COPY --from=frontend /app/dist /dist
COPY --from=app /app/mobile/build/web /dist/app
# Go's multipart parser buffers uploads to /tmp; scratch has no /tmp
COPY --from=backend /tmp /tmp
ENTRYPOINT ["/app/main"]
