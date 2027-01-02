#!/usr/bin/env bash
set -euo pipefail

APP_DIR=/opt/redfruittracker/server
VENV_DIR=/opt/redfruittracker/venv
DATA_DIR=/var/lib/redfruittracker

sudo apt-get update
sudo apt-get install -y python3-venv python3-pip
sudo useradd --system --home /opt/redfruittracker --shell /usr/sbin/nologin redfruit 2>/dev/null || true
sudo mkdir -p "$APP_DIR" "$DATA_DIR" /etc/redfruittracker
sudo cp -R . "$APP_DIR/"
sudo python3 -m venv "$VENV_DIR"
sudo "$VENV_DIR/bin/pip" install --no-cache-dir -r "$APP_DIR/requirements.txt"
sudo chown -R redfruit:redfruit /opt/redfruittracker "$DATA_DIR"
sudo install -m 0644 deploy/redfruittracker.service /etc/systemd/system/redfruittracker.service
sudo install -m 0644 deploy/rft-sync.service deploy/rft-sync.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now redfruittracker.service rft-sync.timer
sudo systemctl --no-pager --full status redfruittracker.service
