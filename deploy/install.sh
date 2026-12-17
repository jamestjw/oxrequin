#!/bin/sh
set -eu

repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
install_dir=/opt/oxrequin

if [ "$(id -u)" -eq 0 ]; then
  printf '%s\n' "Run this script as your regular user; it will use sudo where needed." >&2
  exit 1
fi

if [ ! -f "$repo_dir/deploy/.env" ]; then
  printf '%s\n' "Create deploy/.env from deploy/.env.example and set LICHESS_BOT_TOKEN first." >&2
  exit 1
fi
if [ ! -f "$repo_dir/deploy/config/config.yml" ]; then
  printf '%s\n' "Create deploy/config/config.yml by copying deploy/config/config.example.yml, then run this script again." >&2
  exit 1
fi

sudo install -d -m 0755 "$install_dir"
sudo cp -a "$repo_dir/." "$install_dir/"
sudo install -d -m 0755 "$install_dir/data"
sudo chmod 0600 "$install_dir/deploy/.env"
sudo chmod 0600 "$install_dir/deploy/config/config.yml"
sudo install -m 0644 "$install_dir/deploy/oxrequin.service" /etc/systemd/system/oxrequin.service
sudo systemctl daemon-reload
sudo docker compose -f "$install_dir/deploy/compose.yaml" pull
sudo systemctl enable oxrequin.service
sudo systemctl restart oxrequin.service
printf '%s\n' "OxRequin is installed and enabled. Run 'sudo systemctl restart oxrequin' to pull and run the latest image."
