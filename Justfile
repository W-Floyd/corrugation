# Build locally, ship over ssh, recreate only the given service.
image-deploy remote compose image='ghcr.io/w-floyd/corrugation:latest' platform='linux/amd64' service='corrugation':
    #!/usr/bin/env bash
    set -euo pipefail
    docker buildx build --platform "{{ platform }}" --load -t "{{ image }}" .
    docker save "{{ image }}" \
      | { command -v pigz >/dev/null 2>&1 && pigz || gzip; } \
      | ssh "{{ remote }}" "{ command -v unpigz >/dev/null 2>&1 && unpigz || gunzip; } | docker load \
          && docker compose -f {{ compose }} up -d --pull never --force-recreate --no-deps {{ service }}"
