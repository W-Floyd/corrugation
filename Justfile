remote := '192.168.1.2'
compose := '/home/william/Documents/newDocker/docker-compose.yml'
image := 'ghcr.io/w-floyd/corrugation:latest'

# Build locally, ship over ssh, recreate only the corrugation service.
deploy remote=remote compose=compose image=image platform='linux/amd64':
    #!/usr/bin/env bash
    set -euo pipefail
    docker buildx build --platform "{{ platform }}" --load -t "{{ image }}" .
    docker save "{{ image }}" \
      | { command -v pigz >/dev/null 2>&1 && pigz || gzip; } \
      | ssh "{{ remote }}" "{ command -v unpigz >/dev/null 2>&1 && unpigz || gunzip; } | docker load \
          && docker compose -f {{ compose }} up -d --pull never --force-recreate --no-deps corrugation"
