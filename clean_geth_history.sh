#!/bin/bash
# shellcheck source=exports.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/exports.sh"

# Offline prune of geth's pre-merge history (see docs/GETH_DISK_PRUNE.md).
# Stops eth1, runs `geth prune-history --history.chain postmerge` as the eth
# user, pins the flag in eth1.service, then restarts geth. Run in screen/tmux
# (e.g. `screen -S geth-prune ./clean_geth_history.sh`): geth downtime means
# missed attestations until it catches up, and the prune is one-way.

set -euo pipefail

# Avoid /root/.ethereum when sudoed; derive the datadir from LOGIN_UNAME.
if [[ "${EUID:-$(id -u)}" -eq 0 && -z "${GETH_DATADIR:-}" ]]; then
    GETH_DATADIR="/home/${LOGIN_UNAME}/.ethereum"
    echo "NOTE: running as root — using GETH_DATADIR=$GETH_DATADIR (from LOGIN_UNAME=$LOGIN_UNAME)"
    echo "      Override with: GETH_DATADIR=/custom/path $0"
fi
GETH_DATADIR="${GETH_DATADIR:-$HOME/.ethereum}"
SERVICE_FILE="/etc/systemd/system/eth1.service"

echo "=== disk BEFORE ==="
df -hT /
du -sh "$GETH_DATADIR/geth/chaindata/ancient" 2>/dev/null || true

echo "=== stopping geth (eth1) - validator will miss attestations until restart ==="
sudo systemctl stop eth1

echo "=== pruning pre-merge history from the freezer (this takes a while) ==="
# NOTE: run as the eth user (no sudo) so it uses the eth-owned datadir.
geth prune-history --history.chain postmerge --datadir "$GETH_DATADIR"

echo "=== patching $SERVICE_FILE to keep history pruned (--history.chain postmerge) ==="
if ! grep -q -- '--history.chain' "$SERVICE_FILE"; then
  sudo sed -i -E 's#(ExecStart\s*=\s*/usr/bin/geth)#\1 --history.chain postmerge#' "$SERVICE_FILE"
  sudo systemctl daemon-reload
  echo "added --history.chain postmerge to ExecStart"
else
  echo "--history.chain already present, leaving service file as-is"
fi

echo "=== restarting geth (eth1) ==="
sudo systemctl start eth1

echo "=== disk AFTER ==="
df -hT /
du -sh "$GETH_DATADIR/geth/chaindata/ancient" 2>/dev/null || true

echo "Done. Tail geth with: sudo journalctl -fu eth1"
echo "Confirm CL reconnects to EL once geth finishes catching up the gap."
