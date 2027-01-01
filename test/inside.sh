#!/bin/bash
# Runs inside the test container as root. Every check that something is refused has a control that it works elsewhere.
set -euo pipefail
trap 'echo "FAILED in line $LINENO"; systemctl --no-pager status "mgit-caddy*" || true; journalctl --no-pager -n 40 -u "mgit-caddy*"' ERR

ok() { echo "ok: $*"; }
get() { curl -sS --fail --max-time 5 --cacert /etc/mgit-caddy/cert.pem --resolve test.example:443:127.0.0.1 "$@" https://test.example/; }
wait_for() { for _ in $(seq 50); do [ "$(get 2>/dev/null)" = "$1" ] && return; sleep 0.1; done; return 1; }
pid() { systemctl show -P MainPID "$1"; }
# Looks for a part of the private key in the memory of a process.
in_memory() { python3 /test/find_key.py "$(pid "$1")" /etc/mgit-caddy-key/key.pem; }

DEBIAN_FRONTEND=noninteractive apt-get install -y /out/*.deb >/dev/null
for unit in mgit-caddy mgit-caddy-key; do
	[ "$(systemctl is-active $unit)" = inactive ]
done
ok "the package starts nothing by itself"

mkdir -p /etc/mgit-caddy
install -d -m 700 /etc/mgit-caddy-key
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 -subj /CN=test.example -addext subjectAltName=DNS:test.example \
	-keyout /etc/mgit-caddy-key/key.pem -out /etc/mgit-caddy/cert.pem 2>/dev/null
site() {
	# A new file and a rename, as most editors do it.
	cat > /etc/mgit-caddy/new <<-CONFIG
	{
		admin off
		auto_https off
		persist_config off
		servers {
			protocols h1 h2
		}
	}
	https://test.example {
		tls {
			protocols tls1.3
			get_certificate mgit_key_service /etc/mgit-caddy/cert.pem /run/mgit-caddy-key/key.sock
		}
		$1
	}
	CONFIG
	mv /etc/mgit-caddy/new /etc/mgit-caddy/Caddyfile
}
site 'respond one'
systemctl enable --now mgit-caddy 2>/dev/null
wait_for one
[ "$(get -o /dev/null -w '%{http_version}')" = 2 ]
ok "serves HTTPS with HTTP/2, and its unit started the key service"

in_memory mgit-caddy-key
if in_memory mgit-caddy; then false; fi
ok "the key is in the memory of the key service and not in Caddy's"
test -r /etc/mgit-caddy-key/key.pem
if test -e /proc/"$(pid mgit-caddy)"/root/etc/mgit-caddy-key; then false; fi
test -e /proc/"$(pid mgit-caddy)"/root/etc/mgit-caddy/Caddyfile
ok "Caddy does not see the key file"
[ "$(stat -c %U /proc/"$(pid mgit-caddy)")" = mgit-caddy ]
[ "$(stat -c %U /proc/"$(pid mgit-caddy-key)")" = mgit-caddy-key ]
ok "two users, none of them root"

before=$(pid mgit-caddy)
site 'respond two'
systemctl reload mgit-caddy
wait_for two
ok "a reload takes the new config"
site 'nonsense'
systemctl reload mgit-caddy
sleep 1
[ "$(get)" = two ]
[ "$(pid mgit-caddy)" = "$before" ]
ok "a broken config changes nothing"
site 'respond two'

systemctl restart mgit-caddy-key
wait_for two
systemctl kill -s KILL mgit-caddy-key
sleep 2
wait_for two
ok "Caddy finds the key service again after a restart and a crash"

before=$(pid mgit-caddy)
DEBIAN_FRONTEND=noninteractive apt-get install -y --reinstall /out/*.deb >/dev/null
wait_for two
[ "$(pid mgit-caddy)" != "$before" ]
ok "an update restarts what runs"

apt-get remove -y mgit-caddy >/dev/null
[ "$(systemctl is-active mgit-caddy)" != active ]
if pgrep -f /usr/lib/mgit-caddy; then false; fi
test -e /etc/mgit-caddy/Caddyfile
ok "removing it stops both and keeps the config"
