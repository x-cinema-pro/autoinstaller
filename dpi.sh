#!/bin/bash

# ============================================================
#  Outline DPI Workaround
#  Moves Outline onto DPI-friendly ports so it works from
#  networks that block/throttle odd high ports (e.g. Myanmar):
#    - VPN data (new shadowsocks keys)  -> :443
#    - Management API (socat passthrough) -> :8443
#  Run AFTER Outline is installed (install.sh done).
#  Usage: sudo bash <(curl -s https://raw.githubusercontent.com/x-cinema-pro/autoinstaller/main/dpi.sh)
# ============================================================

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
ok(){   echo -e "  ${GREEN}\xe2\x9c\x94 $1${NC}"; }
err(){  echo -e "  ${RED}\xe2\x9c\x96 $1${NC}"; }
step(){ echo ""; echo -e "${YELLOW}${BOLD}\xe2\x96\xb6 $1${NC}"; }

[[ $EUID -ne 0 ]] && { echo -e "${RED}Run as root: sudo bash dpi.sh${NC}"; exit 1; }

ACCESS="/opt/outline/access.txt"
[[ -f "$ACCESS" ]] || { err "Outline not found ($ACCESS missing) — install Outline first."; exit 1; }

API_URL=$(grep -oP 'apiUrl:\K\S+' "$ACCESS")
CERT=$(grep -oP 'certSha256:\K\S+' "$ACCESS")
[[ -z "$API_URL" ]] && { err "Could not read apiUrl from $ACCESS"; exit 1; }
MGMT_PORT=$(echo "$API_URL" | sed -E 's|https?://[^:]+:([0-9]+)/.*|\1|')
[[ -z "$MGMT_PORT" ]] && { err "Could not parse management port from $API_URL"; exit 1; }

# --- 1. socat management passthrough 8443 -> 127.0.0.1:MGMT_PORT ---
step "Installing socat..."
apt-get update -qq >/dev/null 2>&1
apt-get install -y socat -qq >/dev/null 2>&1
command -v socat >/dev/null || { err "socat install failed"; exit 1; }
ok "socat ready"

step "Setting up management passthrough :8443 -> 127.0.0.1:${MGMT_PORT} ..."
cat > /etc/systemd/system/outline-passthrough.service <<UNIT
[Unit]
Description=Outline management API TCP passthrough 8443 -> ${MGMT_PORT} (DPI workaround)
After=network.target docker.service

[Service]
# L4 passthrough: self-signed cert flows through untouched so certSha256 stays valid
ExecStart=/usr/bin/socat TCP-LISTEN:8443,fork,reuseaddr TCP:127.0.0.1:${MGMT_PORT}
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now outline-passthrough.service >/dev/null 2>&1
sleep 1
systemctl is-active --quiet outline-passthrough.service && ok "management now on :8443" || err "socat service not active"

# --- 2. Move VPN data (new keys) to :443 ---
step "Moving VPN data (new shadowsocks keys) to :443 ..."
CODE=$(curl -sk -o /dev/null -w '%{http_code}' -X PUT "${API_URL}/server/port-for-new-access-keys" \
        -H 'Content-Type: application/json' -d '{"port":443}')
[[ "$CODE" == "204" ]] && ok "server default port for new keys = 443" || err "port change returned HTTP ${CODE}"

# Create one key so outline-ss-server actually binds :443
# ponytail: makes a new key each run; delete duplicates in Outline Manager if you re-run
NEWKEY=$(curl -sk -X POST "${API_URL}/access-keys")
KEY_URL=$(echo "$NEWKEY" | grep -oP '"accessUrl":"\K[^"]+')
ss -tlnp 2>/dev/null | grep -q ':443 ' && ok "shadowsocks now listening on :443" || err ":443 not listening yet"

# --- Output ---
PUB_MGMT=$(echo "$API_URL" | sed -E "s|:${MGMT_PORT}/|:8443/|")
echo ""
echo -e "${GREEN}${BOLD}DPI workaround applied.${NC}"
echo ""
echo -e "  ${BOLD}Outline Manager import string${NC} (management on :8443):"
echo -e "  ${CYAN}{\"apiUrl\":\"${PUB_MGMT}\",\"certSha256\":\"${CERT}\"}${NC}"
echo ""
echo -e "  ${BOLD}New VPN key${NC} (on :443, use this on mobile):"
echo -e "  ${CYAN}${KEY_URL:-see Outline Manager}${NC}"
echo ""
echo -e "  ${YELLOW}Old keys on port ${MGMT_PORT}/40048 stay DPI-blocked — recreate or delete them in Outline Manager.${NC}"
echo ""
