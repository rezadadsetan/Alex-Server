"""Import data fields only. Never run wg-quick hooks from a supplied profile."""
import base64
import configparser
import ipaddress as ip
import os
import socket
import stat
import sys
from pathlib import Path


def render(text):
    cfg = configparser.ConfigParser(interpolation=None, delimiters=('=',), inline_comment_prefixes=('#',))
    cfg.read_string(text)
    if set(cfg.sections()) != {'Interface', 'Peer'} or cfg.defaults():
        raise ValueError
    iface, peer = cfg['Interface'], cfg['Peer']
    if (set(iface) - {'address', 'privatekey', 'dns', 'mtu', 'table', 'fwmark', 'listenport'}
            or set(peer) - {'publickey', 'presharedkey', 'allowedips', 'endpoint', 'persistentkeepalive'}):
        raise ValueError

    def key(value):
        if len(base64.b64decode(value, validate=True)) != 32:
            raise ValueError
        return value

    nets = {str(ip.ip_network(n.strip())) for n in peer['allowedips'].split(',')}
    addresses = [ip.ip_interface(a.strip()) for a in iface['address'].split(',')]
    if '0.0.0.0/0' not in nets or not any(a.version == 4 for a in addresses):
        raise ValueError
    dual = '::/0' in nets and any(a.version == 6 for a in addresses)
    host, port = peer['endpoint'].rsplit(':', 1)
    if not 0 < int(port) <= 65535:
        raise ValueError
    endpoint = ip.IPv4Address(socket.gethostbyname(host))
    if not endpoint.is_global or endpoint.is_multicast:
        raise ValueError
    dns = ip.IPv4Address(iface.get('dns', '1.1.1.1').split(',')[0].strip())
    if dns.is_loopback or dns.is_unspecified or dns.is_multicast:
        raise ValueError
    lines = ['[Interface]', 'Table = off', 'FwMark = 51888', 'MTU = 1380',
             'PrivateKey = ' + key(iface['privatekey'])]
    lines.extend(f'Address = {a.ip}/{a.max_prefixlen}' for a in addresses if a.version == 4 or dual)
    lines += ['[Peer]', 'PublicKey = ' + key(peer['publickey']),
              'AllowedIPs = 0.0.0.0/0' + (', ::/0' if dual else ''),
              f'Endpoint = {endpoint}:{int(port)}', 'PersistentKeepalive = 25']
    if 'presharedkey' in peer:
        lines.append('PresharedKey = ' + key(peer['presharedkey']))
    return '\n'.join(lines) + '\n', str(dns)


if __name__ == '__main__':
    os.umask(0o077)
    try:
        path = Path(sys.argv[1])
        st = path.lstat()
        if not (path.is_absolute() and stat.S_ISREG(st.st_mode) and st.st_uid == 0
                and not st.st_mode & 0o077 and st.st_size < 65536):
            raise ValueError
        config, dns = render(path.read_text(encoding='utf-8-sig'))
        with open(sys.argv[2], 'x') as out:
            out.write(config)
        print(dns)
    except Exception:
        sys.exit('Invalid Windscribe profile. Use a private root-owned file, one peer and an IPv4 endpoint.')
