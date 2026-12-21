#!/bin/sh
set -eu

compose_file=/opt/oxrequin/deploy/compose.yaml
image=ghcr.io/jamestjw/oxrequin:latest

image_id() {
  docker image inspect --format '{{.Id}}' "$image" 2>/dev/null || true
}

before=$(image_id)
docker compose -f "$compose_file" pull --quiet
after=$(image_id)

if [ "$before" != "$after" ]; then
  printf '%s\n' "New image $after found. Restarting oxrequin."
  systemctl restart oxrequin.service
fi
