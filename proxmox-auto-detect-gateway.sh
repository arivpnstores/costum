
#!/usr/bin/env bash
# Proxmox Auto Gateway
# Auto installer + systemd timer every 60 seconds.

set -Eeuo pipefail

RAW_URL="https://raw.githubusercontent.com/arivpnstores/costum/main/proxmox-auto-detect-gateway.sh"

IFACE="vmbr0"
CONFIG="/etc/network/interfaces"
INSTALL_PATH="/usr/local/sbin/proxmox-auto-detect-gateway.sh"

SERVICE="proxmox-auto-network.service"
TIMER="proxmox-auto-network.timer"
LOCK="/run/proxmox-auto-network.lock"

MEGA_GW="192.168.101.1"
MEGA_IP="192.168.101.2/24"

HOTSPOT_GW="192.168.0.1"
HOTSPOT_IP="192.168.0.2/24"

log() {
    echo "[$(date '+%F %T')] $*"
}

root_check() {
    if [[ "$EUID" -ne 0 ]]; then
        echo "Please run as root."
        exit 1
    fi
}

install_mode() {
    root_check

    echo "=== PROXMOX AUTO NETWORK INSTALLER ==="

    apt-get update
    apt-get install -y curl iputils-arping

    echo "Downloading latest script..."
    curl -fsSL "$RAW_URL" -o "$INSTALL_PATH"
    chmod 755 "$INSTALL_PATH"

    cat > "/etc/systemd/system/$SERVICE" <<EOF
[Unit]
Description=Proxmox Auto Detect Gateway
Wants=networking.service
After=networking.service
ConditionPathExists=$INSTALL_PATH

[Service]
Type=oneshot
ExecStart=/bin/bash $INSTALL_PATH --check
TimeoutStartSec=90
EOF

    cat > "/etc/systemd/system/$TIMER" <<EOF
[Unit]
Description=Proxmox Gateway Check Every 60 Seconds

[Timer]
OnBootSec=60sec
OnUnitActiveSec=60sec
AccuracySec=5sec
Unit=$SERVICE

[Install]
WantedBy=timers.target
EOF

    systemctl daemon-reload
    systemctl enable --now "$TIMER"

    echo
    echo "Installation successful."
    echo "Gateway check interval: 60 seconds."
    echo

    systemctl start "$SERVICE" || true

    echo "Timer status:"
    systemctl status "$TIMER" --no-pager || true
}

check_mode() {
    root_check

    exec 9>"$LOCK"
    if ! flock -n 9; then
        log "SKIP: Another check is running."
        exit 0
    fi

    for cmd in arping ifreload python3 ip flock; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            log "SKIP: Missing command $cmd"
            exit 0
        fi
    done

    if [[ ! -f "$CONFIG" ]] || ! ip link show "$IFACE" >/dev/null 2>&1; then
        log "SKIP: Configuration or interface unavailable."
        exit 0
    fi

    log "Checking gateways on $IFACE..."

    MEGA_OK=0
    HOTSPOT_OK=0

    arping -c 2 -w 3 -I "$IFACE" "$MEGA_GW" >/dev/null 2>&1 && MEGA_OK=1 || true
    arping -c 2 -w 3 -I "$IFACE" "$HOTSPOT_GW" >/dev/null 2>&1 && HOTSPOT_OK=1 || true

    if [[ "$MEGA_OK" -eq 1 && "$HOTSPOT_OK" -eq 1 ]]; then
        log "SKIP: Both gateways detected. Cannot safely choose."
        exit 0
    fi

    if [[ "$MEGA_OK" -eq 0 && "$HOTSPOT_OK" -eq 0 ]]; then
        log "SKIP: No gateway detected. No changes made."
        exit 0
    fi

    if [[ "$MEGA_OK" -eq 1 ]]; then
        NEW_IP="$MEGA_IP"
        NEW_GW="$MEGA_GW"
        MODE="MEGA DATA"
    else
        NEW_IP="$HOTSPOT_IP"
        NEW_GW="$HOTSPOT_GW"
        MODE="HOTSPOT TP-LINK"
    fi

    export NEW_IP NEW_GW

    CURRENT="$(python3 <<'PY'
import re
from pathlib import Path

lines = Path("/etc/network/interfaces").read_text().splitlines()

start = next(
    (i for i, x in enumerate(lines)
     if re.match(r'^\s*iface\s+vmbr0\s+inet\s+static\s*$', x)),
    None
)

if start is None:
    print("UNKNOWN")
    raise SystemExit

end = next(
    (i for i in range(start + 1, len(lines))
     if re.match(r'^(auto|allow-|hotplug|iface|source|mapping)\b', lines[i])),
    len(lines)
)

block = lines[start:end]

addr = next(
    (re.sub(r'^\s*address\s+', '', x).strip()
     for x in block if re.match(r'^\s*address\s+', x)),
    ""
)

gw = next(
    (re.sub(r'^\s*gateway\s+', '', x).strip()
     for x in block if re.match(r'^\s*gateway\s+', x)),
    ""
)

print(f"{addr}|{gw}")
PY
)"

    if [[ "$CURRENT" == "$NEW_IP|$NEW_GW" ]]; then
        log "SKIP: $MODE already active."
        log "IP and gateway are unchanged."
        exit 0
    fi

    log "ISP CHANGE DETECTED: $MODE"
    log "Old: $CURRENT"
    log "New: $NEW_IP | $NEW_GW"

    STAMP="$(date +%Y%m%d-%H%M%S)"
    BACKUP="${CONFIG}.backup-autodetect-${STAMP}"

    cp -a "$CONFIG" "$BACKUP"

    if ! python3 <<'PY'
import os
import re
import sys
from pathlib import Path

p = Path("/etc/network/interfaces")
lines = p.read_text().splitlines()

start = next(
    (i for i, x in enumerate(lines)
     if re.match(r'^\s*iface\s+vmbr0\s+inet\s+static\s*$', x)),
    None
)

if start is None:
    sys.exit("ERROR: vmbr0 static stanza not found")

end = next(
    (i for i in range(start + 1, len(lines))
     if re.match(r'^(auto|allow-|hotplug|iface|source|mapping)\b', lines[i])),
    len(lines)
)

block = lines[start:end]
out = []
address_seen = False
gateway_seen = False

for line in block:
    if re.match(r'^\s*address\s+', line):
        indent = re.match(r'^(\s*)', line).group(1)
        out.append(f"{indent}address {os.environ['NEW_IP']}")
        address_seen = True

    elif re.match(r'^\s*gateway\s+', line):
        indent = re.match(r'^(\s*)', line).group(1)
        out.append(f"{indent}gateway {os.environ['NEW_GW']}")
        gateway_seen = True

    else:
        out.append(line)

if not address_seen:
    out.append(f"    address {os.environ['NEW_IP']}")

if not gateway_seen:
    out.append(f"    gateway {os.environ['NEW_GW']}")

lines[start:end] = out
p.write_text("\n".join(lines) + "\n")
PY
    then
        cp -a "$BACKUP" "$CONFIG"
        log "ERROR: Failed to edit configuration. Backup restored."
        exit 1
    fi

    log "Applying network configuration..."

    if ifreload -a; then
        sleep 3

        if arping -c 2 -w 3 -I "$IFACE" "$NEW_GW" >/dev/null 2>&1; then
            log "SUCCESS: $MODE configured."
            log "New IP: $NEW_IP"
            log "New gateway: $NEW_GW"
            log "Backup: $BACKUP"
        else
            log "ERROR: New gateway not reachable. Restoring backup."
            cp -a "$BACKUP" "$CONFIG"
            ifreload -a || true
            exit 1
        fi
    else
        log "ERROR: ifreload failed. Restoring backup."
        cp -a "$BACKUP" "$CONFIG"
        ifreload -a || true
        exit 1
    fi
}

root_check

if [[ "${1:-}" == "--check" ]]; then
    check_mode
else
    install_mode
fi
