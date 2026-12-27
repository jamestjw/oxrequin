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
  printf '%s\n' "Copy deploy/config/config.example.yml to deploy/config/config.yml, then run this script again." >&2
  exit 1
fi

sudo install -d -m 0755 "$install_dir"
sudo cp -a "$repo_dir/." "$install_dir/"
sudo install -d -m 0755 "$install_dir/data"
if command -v restorecon >/dev/null 2>&1; then
  sudo restorecon -R "$install_dir"
fi
sudo chmod 0600 "$install_dir/deploy/.env"
sudo chmod 0600 "$install_dir/deploy/config/config.yml"
sudo install -m 0644 "$install_dir/deploy/oxrequin.service" /etc/systemd/system/oxrequin.service
sudo install -m 0644 "$install_dir/deploy/oxrequin-update.service" /etc/systemd/system/oxrequin-update.service
sudo install -m 0644 "$install_dir/deploy/oxrequin-update.timer" /etc/systemd/system/oxrequin-update.timer
sudo systemctl daemon-reload
sudo docker compose -f "$install_dir/deploy/compose.yaml" pull
sudo systemctl enable oxrequin.service
sudo systemctl enable --now oxrequin-update.timer
sudo systemctl restart oxrequin.service
printf '%s\n' "OxRequin is installed and enabled. A timer checks for a new image every 15 minutes and restarts the bot when one arrives."
