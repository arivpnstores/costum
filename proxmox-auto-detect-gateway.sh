#!/usr/bin/env bash
# Auto-detect router on vmbr0 using ARP, then apply matching static profile.
# Run as root from the local Proxmox console.

set -Eeuo pipefail

IFACE="vmbr0"
CONFIG="/etc/network/interfaces"

MEGA_GW="192.168.101.1"
MEGA_IP="192.168.101.2/24"
HOTSPOT_GW="192.168.0.1"
HOTSPOT_IP="192.168.0.2/24"

if [[ "$EUID" -ne 0 ]]; then
  echo "Run as root: bash $0"
  exit 1
fi

for cmd in arping ifreload python3 ip; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "Missing command: $cmd"
    if [[ "$cmd" == "arping" ]]; then
      echo "Install it with: apt update && apt install -y iputils-arping"
    fi
    exit 1
  }
done

[[ -f "$CONFIG" ]] || { echo "Missing $CONFIG"; exit 1; }
ip link show "$IFACE" >/dev/null 2>&1 || { echo "Interface $IFACE not found"; exit 1; }

echo "Checking which router is physically reachable on $IFACE..."
echo "  Testing Mega Data gateway  : $MEGA_GW"
MEGA_OK=0
if arping -c 2 -w 3 -I "$IFACE" "$MEGA_GW" >/dev/null 2>&1; then
  MEGA_OK=1
fi

echo "  Testing Hotspot gateway    : $HOTSPOT_GW"
HOTSPOT_OK=0
if arping -c 2 -w 3 -I "$IFACE" "$HOTSPOT_GW" >/dev/null 2>&1; then
  HOTSPOT_OK=1
fi

if [[ "$MEGA_OK" -eq 1 && "$HOTSPOT_OK" -eq 1 ]]; then
  echo "Both gateways answered ARP. Cannot safely choose a profile."
  echo "Check that vmbr0/nic0 is connected to only one router network."
  exit 1
elif [[ "$MEGA_OK" -eq 0 && "$HOTSPOT_OK" -eq 0 ]]; then
  echo "No known gateway answered ARP."
  echo "Check cable, router LAN port, and that the router uses one of the expected gateway IPs."
  exit 1
elif [[ "$MEGA_OK" -eq 1 ]]; then
  NEW_IP="$MEGA_IP"
  NEW_GW="$MEGA_GW"
  MODE="MEGA DATA"
else
  NEW_IP="$HOTSPOT_IP"
  NEW_GW="$HOTSPOT_GW"
  MODE="HOTSPOT TP-LINK"
fi

echo
echo "Detected: $MODE"
echo "Will configure $IFACE with IP $NEW_IP and gateway $NEW_GW"
echo "This will briefly interrupt network access."
echo "Run from local Proxmox console, not remote SSH/Tailscale."
read -rp "Apply detected profile? Type YA: " confirm
[[ "$confirm" == "YA" ]] || { echo "Cancelled."; exit 0; }

STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="${CONFIG}.backup-autodetect-${STAMP}"
cp -a "$CONFIG" "$BACKUP"

export NEW_IP NEW_GW
python3 <<'PY'
import os, re, sys
from pathlib import Path

p = Path("/etc/network/interfaces")
lines = p.read_text().splitlines()

start = None
end = len(lines)
for i, line in enumerate(lines):
    if re.match(r'^\s*iface\s+vmbr0\s+inet\s+static\s*$', line):
        start = i
        break

if start is None:
    print("Could not find 'iface vmbr0 inet static'. No changes made.")
    sys.exit(1)

for i in range(start + 1, len(lines)):
    if re.match(r'^(auto|allow-|hotplug|iface|source|mapping)\b', lines[i]):
        end = i
        break

block = lines[start:end]
new_block = []
address_seen = gateway_seen = False

for line in block:
    if re.match(r'^\s*address\s+', line):
        indent = re.match(r'^(\s*)', line).group(1)
        new_block.append(f"{indent}address {os.environ['NEW_IP']}")
        address_seen = True
    elif re.match(r'^\s*gateway\s+', line):
        indent = re.match(r'^(\s*)', line).group(1)
        new_block.append(f"{indent}gateway {os.environ['NEW_GW']}")
        gateway_seen = True
    else:
        new_block.append(line)

if not address_seen:
    new_block.append(f"    address {os.environ['NEW_IP']}")
if not gateway_seen:
    new_block.append(f"    gateway {os.environ['NEW_GW']}")

lines[start:end] = new_block
p.write_text("\n".join(lines) + "\n")
PY

echo "Applying network configuration..."
if ifreload -a; then
  sleep 3
  echo
  echo "Current interface:"
  ip -br addr show "$IFACE" || true
  echo
  ip route
  echo
  echo "Gateway test:"
  if ping -c 3 -W 2 "$NEW_GW"; then
    echo "Gateway reachable."
  else
    echo "WARNING: gateway did not respond. Backup: $BACKUP"
    echo "Restore with: cp -a '$BACKUP' '$CONFIG' && ifreload -a"
    exit 1
  fi
  echo
  echo "Internet test (ICMP may be blocked by the router):"
  ping -c 3 -W 2 1.1.1.1 || echo "Internet ping failed; check router WAN/internet."
  echo "Backup saved at: $BACKUP"
else
  echo "ifreload failed; restoring previous configuration..."
  cp -a "$BACKUP" "$CONFIG"
  ifreload -a || true
  exit 1
fi
