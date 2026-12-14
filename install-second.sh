#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$(readlink -f "$0")")"
source /etc/os-release
[[ $EUID == 0 && $ID == ubuntu && $VERSION_ID == 24.04 && $(uname -m) == x86_64 ]] || { echo "Use sudo on Ubuntu 24.04 amd64"; exit 1; }
[[ -c /dev/net/tun && ! -e /etc/alex-server/.env && ! -e /etc/x-ui/x-ui.db && ! -e /etc/wireguard/wg-out.conf && ! -e /etc/wireguard/wg-clients.conf ]] || { echo "Fresh server with TUN required"; exit 1; }
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
for port in 443 2053 20530 2096 51820 51830 500 4500 1701; do
  [[ -z $(ss -Hlnut "sport = :$port") ]] || { echo "Busy port $port"; exit 1; }
done
read -rp "Public IPv4 of this server: " SHARE_ADDR
python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "$SHARE_ADDR"
read -rp "Paste pairing line from Iran: " peer botkey tunnel extra
for key in "$botkey" "$tunnel"; do
  [[ $key =~ ^[A-Za-z0-9+/]{68}$ ]]
  ssh-keygen -lf - <<<"ssh-ed25519 $key" >/dev/null
done
[[ $peer =~ ^[A-Za-z0-9+/]{43}=$ && -z $extra ]]
wan=$(ip -4 route get 1.1.1.1 | awk '{for(i=1;i<NF;i++) if($i=="dev") print $(i+1)}')
[[ $wan =~ ^[a-zA-Z0-9_.-]+$ ]]
tmp=$(mktemp -d)
trap 'rm -f "$tmp/panel.tgz" "$tmp/wg-exit.conf"; rmdir "$tmp"' EXIT
source tools/install-windscribe
egress=$wan
read -rp "Optional Windscribe WireGuard file (absolute path, Enter to skip): " profile
if [[ -n "$profile" ]]; then
  for f in /etc/wireguard/wg-exit.conf /etc/rdnet-egress /sys/class/net/wg-exit /etc/systemd/system/rdnet-exit.service /usr/local/sbin/rdnet-exit; do
    [[ ! -e $f ]] || { echo "Existing configuration: $f"; exit 1; }
  done
  exit_dns=$(python3 tools/windscribe-config.py "$profile" "$tmp/wg-exit.conf")
fi
apt-get update -qq
apt-get install -y wireguard-tools nftables qrencode strongswan xl2tpd ppp jq curl openssl
curl -fLSs --retry 3 https://github.com/MHSanaei/3x-ui/releases/download/v3.12.0/x-ui-linux-amd64.tar.gz -o "$tmp/panel.tgz"
echo "1ec662ba9339c97e827e8f6ddf6f3487421203dc95151bb587f68399416bafd2  $tmp/panel.tgz" | sha256sum -c
if [[ -n "$profile" ]]; then prepare_exit; fi
tar xzf "$tmp/panel.tgz" -C /usr/local
XUI_DIR=/usr/local/x-ui
XRAY_BIN=xray-linux-amd64
install -d -m700 /etc/alex-server/wg-clients /etc/x-ui /var/log/x-ui
groupadd -f rdnet-bot
install -m755 tools/{wg-user,l2tp-user} /usr/local/sbin/
install -m700 bot/rdnet-vpn-helper.py /usr/local/sbin/rdnet-vpn-helper
install -m700 tools/rdnet-se /usr/local/sbin/
WG_NET=10.204.61
WG_PORT=51820
L2TP_NET=10.204.62
CLIENT_DNS=1.1.1.1
STATE=/etc/alex-server
umask 077
printf 'DOMAIN=%s\nWG_NET=%s\n' "$SHARE_ADDR" "$WG_NET" > "$STATE/.env"
L2TP_PSK=$(openssl rand -hex 20)
cat >/etc/rdnet-se.nft <<EOF
table inet rdnet_se
delete table inet rdnet_se
table inet rdnet_se {
 chain input { type filter hook input priority -10; policy accept;
 udp dport 1701 meta ipsec missing drop
 iifname { "wg-clients", "ppp*" } drop
 iifname != "lo" tcp dport { 20530,2096 } drop
 }
 chain forward { type filter hook forward priority -10; policy drop;
 iifname { "wg-clients", "wg-tehran", "ppp*" } oifname != "$egress" drop
 oifname "$egress" tcp flags syn tcp option maxseg size set rt mtu
 iifname "ppp*" tcp flags syn tcp option maxseg size > 1210 tcp option maxseg size set 1210
 oifname "ppp*" tcp flags syn tcp option maxseg size > 1210 tcp option maxseg size set 1210
 ct state established,related accept
 ip daddr { 10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,169.254.0.0/16 } drop
 iifname "wg-tehran" ip saddr 10.204.70.2 oifname "$egress" accept
 iifname "wg-clients" ip saddr 10.204.61.0/24 oifname "$egress" accept
 iifname "ppp*" ip saddr 10.204.62.0/24 oifname "$egress" accept
 }
 chain nat { type nat hook postrouting priority srcnat;
 ip saddr { 10.204.61.0/24,10.204.62.0/24,10.204.70.2 } oifname "$egress" masquerade
 }
}
EOF
nft -c -f /etc/rdnet-se.nft
nft -f /etc/rdnet-se.nft
echo 'include "/etc/rdnet-se.nft"' >>/etc/nftables.conf
nft -c -f /etc/nftables.conf
systemctl enable nftables
echo net.ipv4.ip_forward=1 >/etc/sysctl.d/85-rdnet.conf
sysctl -p /etc/sysctl.d/85-rdnet.conf
[[ -s $STATE/wg-clients.key ]] || (umask 077; wg genkey > "$STATE/wg-clients.key")
if [[ ! -f /etc/wireguard/wg-clients.conf ]]; then
  umask 077
  cat > /etc/wireguard/wg-clients.conf <<EOF
[Interface]
PrivateKey = $(cat "$STATE/wg-clients.key")
Address = $WG_NET.1/24
ListenPort = $WG_PORT

EOF
  umask 022
fi
systemctl enable wg-quick@wg-clients >/dev/null
systemctl restart wg-quick@wg-clients

# ---------- 5. L2TP/IPsec ------------------------------------
echo "L2TP/IPsec (strongSwan + xl2tpd)"
cat > /etc/ipsec.conf <<'EOF'
config setup
    uniqueids=no

conn l2tp-ipsec
    keyexchange=ikev1
    authby=secret
    type=transport
    left=%defaultroute
    leftprotoport=17/1701
    right=%any
    rightprotoport=17/%any
    auto=add
    dpdaction=clear
EOF
umask 077
printf '%%any %%any : PSK "%s"\n' "$L2TP_PSK" > /etc/ipsec.secrets
umask 022
cat > /etc/xl2tpd/xl2tpd.conf <<EOF
[global]
port = 1701

[lns default]
ip range = $L2TP_NET.10-$L2TP_NET.99
local ip = $L2TP_NET.1
require authentication = yes
name = l2tpd
pppoptfile = /etc/ppp/options.xl2tpd
length bit = yes
EOF
cat > /etc/ppp/options.xl2tpd <<EOF
require-mschap-v2
refuse-pap
refuse-chap
refuse-mschap
auth
noccp
nodefaultroute
name l2tpd
ms-dns $CLIENT_DNS
lcp-echo-interval 30
lcp-echo-failure 4
mtu 1250
mru 1250
EOF
[[ -f /etc/ppp/chap-secrets ]] || install -m 600 /dev/null /etc/ppp/chap-secrets
chmod 600 /etc/ppp/chap-secrets
systemctl enable strongswan-starter xl2tpd >/dev/null
systemctl restart strongswan-starter xl2tpd
umask 077
cat >/etc/wireguard/wg-tehran.conf <<EOF
[Interface]
Address = 10.204.70.1/30
ListenPort = 51830
MTU = 1280
PrivateKey = $(wg genkey)
[Peer]
PublicKey = $peer
AllowedIPs = 10.204.70.2/32
EOF
systemctl enable --now wg-quick@wg-tehran
install -d -m700 /root/.ssh
echo 'restrict,command="/usr/local/sbin/rdnet-se" ssh-ed25519 ' "$botkey" >>/root/.ssh/authorized_keys
echo 'restrict,tunnel="77",command="/usr/local/sbin/rdnet-tun" ssh-ed25519 ' "$tunnel" >/etc/ssh/rdnet-tun.keys
echo '#!/bin/sh
set -e
ip addr replace 10.204.71.1/30 dev tun77
ip link set tun77 mtu 1350 up
exec sleep infinity' >/usr/local/sbin/rdnet-tun
chmod 700 /usr/local/sbin/rdnet-tun
echo 'Port 443
PidFile /run/rdnet-tun.pid
HostKey /etc/ssh/ssh_host_ed25519_key
AuthorizedKeysFile /etc/ssh/rdnet-tun.keys
PermitRootLogin forced-commands-only
AllowUsers root
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitTunnel point-to-point
AllowTcpForwarding no
ClientAliveInterval 15
ClientAliveCountMax 3' >/etc/ssh/rdnet-tun.conf
/usr/sbin/sshd -t -f /etc/ssh/rdnet-tun.conf
echo '[Unit]
After=network.target
[Service]
ExecStart=/usr/sbin/sshd -D -f /etc/ssh/rdnet-tun.conf
Restart=on-failure
[Install]
WantedBy=multi-user.target' >/etc/systemd/system/rdnet-tun.service
systemctl enable --now rdnet-tun
recovery=/var/lib/rdnet-xui-recovery
install -d -m700 "$recovery"
python3 -I -c 'import hashlib,runpy,sys
with open(sys.argv[1],"rb") as f:
    if hashlib.file_digest(f,"sha256").hexdigest()!=runpy.run_path("tools/rdnet-xui-recovery.py")["HASH"]:
        sys.exit("Unexpected panel build")' "$XUI_DIR/x-ui"
install -m600 "$XUI_DIR/x-ui" "$recovery/verified"
install -m600 tools/rdnet-xui-recovery.py "$recovery/guard.py"
install -m644 tools/rdnet-xui-recovery.{service,timer} /etc/systemd/system/
cd "$XUI_DIR"
chmod +x x-ui bin/"$XRAY_BIN"
openssl rand -hex 20 >/root/rdnet-panel-password
./x-ui setting -username rdnet -password "$(cat /root/rdnet-panel-password)" -port 20530 -listenIP 127.0.0.1 -webBasePath /rdnet/ >/root/rdnet-panel-setup
./x-ui setting -getApiToken >/root/se-api
install -m644 x-ui.service.debian /etc/systemd/system/x-ui.service
systemctl enable --now x-ui
sleep 4
api(){ curl -fsS -H "Authorization: Bearer $(awk '{print $NF}' /root/se-api)" "http://127.0.0.1:20530/rdnet/panel/api/inbounds/$1" "${@:2}"; }

VLESS_PORT=2053
INBOUND_REMARK=RDNET-SE
REALITY_TARGET=www.microsoft.com
die(){ echo "$*" >&2; exit 1; }
  keys=$("$XUI_DIR/bin/$XRAY_BIN" x25519)
  PRIV=$(awk -F': *' 'tolower($1) ~ /private/ {print $2; exit}' <<<"$keys")
  PUB=$(awk -F': *' 'tolower($1) ~ /public|password/ {print $2; exit}' <<<"$keys")
  [[ -n "$PRIV" && -n "$PUB" ]] || die "could not generate Reality keys"
  SID=$(openssl rand -hex 8)
  DEMO_UUID=$(cat /proc/sys/kernel/random/uuid)
  DEMO_SUB=$(openssl rand -hex 8)
  body=$(jq -n --arg remark "$INBOUND_REMARK" --argjson port "$VLESS_PORT" --arg share "$SHARE_ADDR" \
    --arg target "$REALITY_TARGET" --arg priv "$PRIV" --arg pub "$PUB" --arg sid "$SID" \
    --arg uuid "$DEMO_UUID" --arg sub "$DEMO_SUB" '{
      up:0, down:0, total:0, remark:$remark, enable:true, expiryTime:0, listen:"", port:$port,
      protocol:"vless", tag:("inbound-"+($port|tostring)), excludeFromSub:false,
      shareAddrStrategy:"custom", shareAddr:$share,
      settings:{clients:[{id:$uuid, email:"tehran-backup", flow:"", enable:true, limitIp:0, totalGB:0,
                          expiryTime:0, subId:$sub, tgId:0, reset:0, security:"auto"}],
                decryption:"none", fallbacks:[]},
      streamSettings:{network:"tcp", security:"reality",
        realitySettings:{show:false, target:($target+":443"), xver:0, serverNames:[$target],
          privateKey:$priv, shortIds:[$sid],
          settings:{publicKey:$pub, fingerprint:"chrome", serverName:"", spiderX:"/"}},
        tcpSettings:{acceptProxyProtocol:false, header:{type:"none"}}},
      sniffing:{enabled:true, destOverride:["http","tls","quic"], metadataOnly:false, routeOnly:false}}')
api add -H 'Content-Type: application/json' -d "$body" | jq -e .success
echo '["vless-list"]' | /usr/local/sbin/rdnet-se | jq -e '.users|index("tehran-backup")!=null'
if [[ -n "$profile" ]]; then activate_exit; fi
systemctl enable --now rdnet-xui-recovery.timer
echo "Return this public pairing line to Iran:"
echo "$(awk '{print $2}' /etc/ssh/ssh_host_ed25519_key.pub) $(wg show wg-tehran public-key)"
echo "Local panel /rdnet/ port 20530, user rdnet, password /root/rdnet-panel-password"
echo "Private Reality pairing line for Iran only (keep secret):"
jq -cn --arg uuid "$DEMO_UUID" --arg pbk "$PUB" --arg sid "$SID" '{uuid:$uuid,pbk:$pbk,sid:$sid}' | base64 -w0
echo
