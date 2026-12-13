#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$(readlink -f "$0")")"
source /etc/os-release
[[ $EUID == 0 && $ID == ubuntu && $VERSION_ID == 24.04 && $(uname -m) == x86_64 ]] || { echo "Use sudo on Ubuntu 24.04 amd64"; exit 1; }
[[ -c /dev/net/tun && ! -e /etc/alex-server/.env && ! -e /etc/x-ui/x-ui.db && ! -e /etc/wireguard/wg-out.conf && ! -e /etc/wireguard/wg-clients.conf ]] || { echo "Fresh server with TUN required"; exit 1; }
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
ROOT=$PWD
[[ ! -e .env ]] || { echo "Existing .env, stopping"; exit 1; }
for port in 80 443 52667 2096 51820 54455 10808 10818 500 4500 1701; do
  [[ -z $(ss -Hlnut "sport = :$port") ]] || { echo "Busy port $port"; exit 1; }
done
apt-get update -qq
apt-get install -y wireguard-tools openssh-client jq curl nftables
[[ -z $(nft list tables) ]] || { echo "Existing firewall detected. Review before installing."; exit 1; }
ask() {
  local var=$1 prompt=$2 default=${3:-} value
  if [[ -n "$default" ]]; then read -r -p "$prompt [$default]: " value; value=${value:-$default}
  else read -r -p "$prompt: " value; fi
  [[ -n "$value" && "$value" != *[[:space:]]* ]] || { echo "Value is required and must not contain spaces."; exit 1; }
  printf -v "$var" '%s' "$value"
}
secret() {
  local var=$1 prompt=$2 value
  read -r -s -p "$prompt: " value; echo
  [[ -n "$value" && "$value" != *[[:space:]]* ]] || { echo "Value is required and must not contain spaces."; exit 1; }
  printf -v "$var" '%s' "$value"
}

echo "Alex Server easy installer"
echo "Values are stored only in the root-readable .env file."
echo
ask DOMAIN "Panel/VPN domain (A record already points here)"
ask ACME_EMAIL "Let's Encrypt email"
ask SHARE_ADDR "Address used in client configs" "$DOMAIN"
detected_ssh=$(ss -Hlntp 2>/dev/null | awk '/sshd/ {sub(/.*:/,"",$4); print $4; exit}' || true)
ask SSH_PORT "Current SSH port" "${detected_ssh:-22}"
ask PANEL_USER "3x-ui admin username" "admin"
secret PANEL_PASS "3x-ui admin password"
secret L2TP_PSK "L2TP/IPsec pre-shared key"

ask SE_HOST "Second server IPv4"
HETZ=0
if [[ -n ${RDNET_RELAY_FILE:-} ]]; then
  bash tools/install-relay check "$RDNET_RELAY_FILE" "$SE_HOST"
  HETZ=1
fi
python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "$SE_HOST"
secret TELEGRAM_BOT_TOKEN "Telegram bot token from BotFather"
[[ $TELEGRAM_BOT_TOKEN =~ ^[0-9]+:[a-zA-Z0-9_-]+$ ]]
umask 077
state=/etc/alex-server
install -d -m700 "$state" /var/lib/rdnet-se
[[ -s $state/egress.key ]] || wg genkey > "$state/egress.key"
for key in /var/lib/rdnet-se/key /etc/wireguard/se-backup; do
  [[ -s $key ]] || ssh-keygen -q -t ed25519 -N '' -f "$key"
done
echo "Run install-second.sh on the second host and paste this line:"
echo "$(wg pubkey < "$state/egress.key") $(awk '{print $2}' /var/lib/rdnet-se/key.pub) $(awk '{print $2}' /etc/wireguard/se-backup.pub)"
read -rp "Public reply from second host: " hostkey EGRESS_PEER_PUBKEY extra
[[ $hostkey =~ ^[A-Za-z0-9+/]{68}$ && $EGRESS_PEER_PUBKEY =~ ^[A-Za-z0-9+/]{43}=$ && -z $extra ]]
ask EXIT_IP "Expected public IPv4 after second gateway NAT" "$SE_HOST"
python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "$EXIT_IP"
echo "$SE_HOST ssh-ed25519 $hostkey" >/var/lib/rdnet-se/hosts
echo "[$SE_HOST]:443 ssh-ed25519 $hostkey" >/etc/wireguard/se.hosts
read -rsp "Private Reality pairing line (hidden): " pairing
echo
echo "$pairing" | base64 -d | jq -e --arg host "$SE_HOST" '
 select(.uuid and .pbk and .sid) |
 {inbounds:[{listen:"127.0.0.1",port:10818,protocol:"mixed",settings:{auth:"noauth"}}],
 outbounds:[{protocol:"vless",settings:{vnext:[{address:$host,port:2053,users:[{id:.uuid,encryption:"none"}]}]},
 streamSettings:{network:"tcp",security:"reality",realitySettings:{serverName:"www.microsoft.com",fingerprint:"chrome",publicKey:.pbk,shortId:.sid}}}]}' > "$state/sweden-backup.json"
echo '[Unit]
After=network-online.target
[Service]
ExecStart=/usr/bin/ssh -T -w 77:77 -p 443 -i /etc/wireguard/se-backup -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/etc/wireguard/se.hosts -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ConnectTimeout=8 root@'$SE_HOST' tunnel
ExecStartPost=/bin/sh -c '\''for i in $(seq 1 15); do if ip addr replace 10.204.71.2/30 dev tun77 2>/dev/null; then exec ip link set tun77 mtu 1350 up; fi; sleep 1; done; exit 1'\''
Restart=always
RestartSec=10
[Install]
WantedBy=multi-user.target' >/etc/systemd/system/rdnet-tun.service
systemctl enable --now rdnet-tun
mkdir -p /etc/systemd/system/wg-quick@wg-out.service.d
echo '[Unit]
Wants=rdnet-tun.service
After=rdnet-tun.service' >/etc/systemd/system/wg-quick@wg-out.service.d/order.conf
EGRESS_ENDPOINT=10.204.71.1:51830
EGRESS_ADDRESS=10.204.70.2/30
write_env() { printf '%s=%q\n' "$1" "$2"; }
{
  write_env DOMAIN "$DOMAIN"
  write_env ACME_EMAIL "$ACME_EMAIL"
  write_env SHARE_ADDR "$SHARE_ADDR"
  write_env INBOUND_REMARK Server
  write_env SSH_PORT "$SSH_PORT"
  write_env PANEL_PORT 52667
  write_env PANEL_USER "$PANEL_USER"
  write_env PANEL_PASS "$PANEL_PASS"
  write_env PANEL_PATH ""
  write_env SUB_PORT 2096
  write_env VLESS_PORT 443
  write_env REALITY_TARGET www.digikala.com
  write_env CLIENT_DNS 1.1.1.1
  write_env L2TP_PSK "$L2TP_PSK"
  write_env L2TP_NET 10.203.62
  write_env WG_PORT 51820
  write_env WG_NET 10.203.61
  write_env EGRESS_ENDPOINT "$EGRESS_ENDPOINT"
  write_env EGRESS_PEER_PUBKEY "$EGRESS_PEER_PUBKEY"
  write_env EGRESS_ADDRESS "$EGRESS_ADDRESS"
  write_env EGRESS_MTU 1280
  write_env EGRESS_LISTEN_PORT 54455
  write_env XUI_VERSION v3.10.2
  write_env XRAY_VERSION v26.3.27
  write_env ALLOW_PING yes
  write_env TELEGRAM_BOT_TOKEN "$TELEGRAM_BOT_TOKEN"
} > "$ROOT/.env"
chmod 600 "$ROOT/.env"

umask 022
bash "$ROOT/install.sh"
chown -R rdnet-bot:rdnet-bot /var/lib/rdnet-se
echo '["vless-list"]' | sudo -u rdnet-bot ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/var/lib/rdnet-se/hosts -i /var/lib/rdnet-se/key root@"$SE_HOST" | jq -e .users >/dev/null
install -m750 tools/rdnet-{link-status,panel-route,panel-failover} /usr/local/sbin/
install -m644 bot/rdnet-link.{service,timer} /etc/systemd/system/
printf 'RDNET_SE_HOST=%s\nRDNET_EXIT_IP=%s\nRDNET_HETZ=%s\n' "$SE_HOST" "$EXIT_IP" "$HETZ" >/etc/rdnet-link.env
mkdir -p /etc/systemd/system/rdnet-bot.service.d
echo '[Service]
EnvironmentFile=/etc/rdnet-link.env' >/etc/systemd/system/rdnet-bot.service.d/link.conf
echo '[Unit]
After=network-online.target x-ui.service
[Service]
ExecStart=/usr/local/x-ui/bin/xray-linux-amd64 run -c /etc/alex-server/sweden-backup.json
Restart=on-failure
NoNewPrivileges=yes
[Install]
WantedBy=multi-user.target' >/etc/systemd/system/rdnet-reality.service
echo '[Unit]
After=rdnet-reality.service x-ui.service
[Service]
Type=oneshot
EnvironmentFile=/etc/rdnet-link.env
ExecStart=/usr/local/sbin/rdnet-panel-failover' >/etc/systemd/system/rdnet-panel-check.service
echo '[Timer]
OnBootSec=45
OnUnitInactiveSec=45
AccuracySec=3
[Install]
WantedBy=timers.target' >/etc/systemd/system/rdnet-panel-check.timer
systemctl daemon-reload
systemctl enable --now rdnet-reality
if (( HETZ )); then
  bash tools/install-relay install "$RDNET_RELAY_FILE" "$SE_HOST"
fi
systemctl start rdnet-link
jq -e --arg h "$HETZ" '.wg and .reality and ($h=="0" or .hetz)' /run/rdnet-link.json
# Choose Reality once on first install. Subsequent checks keep a healthy route.
printf 'reality' > /var/lib/rdnet-bot/route-choice
chown rdnet-bot:rdnet-bot /var/lib/rdnet-bot/route-choice
systemctl enable --now rdnet-link.timer rdnet-panel-check.timer
systemctl restart rdnet-bot
systemctl start rdnet-panel-check
systemctl start rdnet-link
jq -e '.panel and .wg and .reality' /run/rdnet-link.json
curl -fsS -m15 -x socks5h://127.0.0.1:10808 -o /dev/null https://api.telegram.org
echo "Ready. Use /vpnadmin and /route in Telegram."
