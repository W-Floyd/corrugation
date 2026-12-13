# Build stages run on the build host's platform (no emulation); Go cross-compiles.
FROM --platform=$BUILDPLATFORM tonistiigi/xx AS xx

# Stage 0: Build frontend (static output, platform-independent)
FROM --platform=$BUILDPLATFORM node:25-alpine AS frontend
WORKDIR /app/frontend
COPY frontend/package*.json ./
RUN --mount=type=cache,target=/root/.npm npm ci --ignore-scripts
COPY frontend/ .
RUN npm run build

# Stage 1: Build Go binary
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

# Stage 2: Final image
FROM scratch
WORKDIR /
COPY --from=backend /app/main /app/main
COPY --from=frontend /app/dist /dist
# Go's multipart parser buffers uploads to /tmp; scratch has no /tmp
COPY --from=backend /tmp /tmp
ENTRYPOINT ["/app/main"]
