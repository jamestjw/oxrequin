#!/bin/sh
set -eu

if [ "$(id -u)" -eq 0 ]; then
  printf '%s\n' "Run this script as your regular user; it will use sudo where needed." >&2
  exit 1
fi

sudo systemctl disable --now oxrequin-update.timer oxrequin.service
sudo rm -f /etc/systemd/system/oxrequin.service /etc/systemd/system/oxrequin-update.service /etc/systemd/system/oxrequin-update.timer
sudo systemctl daemon-reload
sudo systemctl reset-failed oxrequin.service
printf '%s\n' "Removed the OxRequin systemd service and update timer. Kept the checkout and token configuration in /opt/oxrequin."
