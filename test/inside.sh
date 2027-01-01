#!/bin/bash
# Runs inside the test container as root. Every check that something is refused has a control that it works elsewhere.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
trap 'echo "FAILED in line $LINENO"; systemctl --no-pager status "mgit-caddy*" || true; journalctl --no-pager -n 40 -u "mgit-caddy*"' ERR

CONFIG=/etc/mgit-caddy
KEY=/etc/mgit-caddy-key/key.pem

ok() { echo "ok: $*"; }
get() { curl -sS --fail --max-time 5 --cacert $CONFIG/cert.pem --resolve test.example:443:127.0.0.1 --resolve test.example:80:127.0.0.1 "${@:2}" "https://test.example$1"; }
status() { get "$1" -o /dev/null -w '%{http_code}' "${@:2}" 2>/dev/null || true; }
wait_for() { for _ in $(seq 50); do [ "$(get "$1" 2>/dev/null)" = "$2" ] && return; sleep 0.1; done; return 1; }
pid() { systemctl show -P MainPID "$1"; }
# Looks for a part of the private key in the memory of a process.
in_memory() { python3 /test/find_key.py "$(pid "$1")" $KEY; }
served() { openssl s_client -connect 127.0.0.1:443 -servername test.example </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256; }
on_disk() { openssl x509 -in $CONFIG/cert.pem -noout -fingerprint -sha256; }

# certificate NEW_KEY_OPTIONS...
certificate() {
	openssl req -x509 "$@" -days 2 -subj /CN=test.example -addext subjectAltName=DNS:test.example -out $CONFIG/cert.new 2>/dev/null
	mv $CONFIG/cert.new $CONFIG/cert.pem
}
new_key() { certificate -newkey "$@" -nodes -keyout $KEY; }

# site DIRECTIVES: a new file and a rename, as most editors do it.
site() {
	cat > $CONFIG/new <<-END
	{
		admin off
		auto_https off
		persist_config off
		servers {
			protocols h1 h2
		}
	}
	http://test.example {
		redir https://{host}{uri}
	}
	https://test.example {
		tls {
			protocols tls1.3
			get_certificate mgit_key_service $CONFIG/cert.pem /run/mgit-caddy-key/key.sock
		}
		$1
	}
	END
	mv $CONFIG/new $CONFIG/Caddyfile
}

if [ "$1" = after-reboot ]; then
	wait_for / full
	wait_for /hello.php "PHP says hello"
	in_memory mgit-caddy-key
	ok "after a reboot everything serves again"

	apt-get remove -y mgit-caddy >/dev/null
	[ "$(systemctl is-active mgit-caddy)" != active ]
	if pgrep -f /usr/lib/mgit-caddy; then false; fi
	test -e $CONFIG/Caddyfile
	ok "removing it stops both and keeps the config"
	exit
fi

# The last release first, and then the update to the new package.
apt-get install -y /previous/*.deb >/dev/null
for unit in mgit-caddy mgit-caddy-key; do
	[ "$(systemctl is-active $unit)" = inactive ]
done
ok "the package starts nothing by itself"
mkdir -p $CONFIG
install -d -m 700 "$(dirname $KEY)"
new_key ec -pkeyopt ec_paramgen_curve:P-256
site 'respond one'
systemctl enable --now mgit-caddy 2>/dev/null
wait_for / one
ok "the last release serves ($(dpkg-query -W -f '${Version}' mgit-caddy))"

before=$(pid mgit-caddy)
apt-get install -y --reinstall --allow-downgrades /out/*.deb >/dev/null
wait_for / one
[ "$(pid mgit-caddy)" != "$before" ]
for program in caddy caddy-key; do
	unit=mgit-$program
	cmp "/proc/$(pid "$unit")/exe" /usr/lib/mgit-caddy/$program
	dpkg-deb --fsys-tarfile /out/*.deb | tar -xO ./usr/lib/mgit-caddy/$program | cmp - /usr/lib/mgit-caddy/$program
done
[ "$(dpkg-query -W -f '${Version}' mgit-caddy)" = "$(dpkg-deb -f /out/*.deb Version)" ]
ok "the update to $(dpkg-query -W -f '${Version}' mgit-caddy) restarts what runs, with the same config and key"

[ "$(get / -o /dev/null -w '%{http_version}')" = 2 ]
[ "$(get / --http1.1)" = one ]
curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' --resolve test.example:80:127.0.0.1 'http://test.example/a?b=c' | grep -qx '301 https://test.example/a?b=c\|302 https://test.example/a?b=c'
ok "HTTP/2, HTTP/1.1 and the redirect from HTTP"
openssl s_client -connect 127.0.0.1:443 -servername test.example -tls1_3 </dev/null >/dev/null 2>&1
if openssl s_client -connect 127.0.0.1:443 -servername test.example -tls1_2 </dev/null >/dev/null 2>&1; then false; fi
ok "TLS 1.3 works and TLS 1.2 is refused"

in_memory mgit-caddy-key
if in_memory mgit-caddy; then false; fi
ok "the key is in the memory of the key service and not in Caddy's"
test -r $KEY
if test -e /proc/"$(pid mgit-caddy)"/root"$(dirname $KEY)"; then false; fi
test -e /proc/"$(pid mgit-caddy)"/root$CONFIG/Caddyfile
ok "Caddy does not see the key file"
[ "$(stat -c %U /proc/"$(pid mgit-caddy)")" = mgit-caddy ]
[ "$(stat -c %U /proc/"$(pid mgit-caddy-key)")" = mgit-caddy-key ]
# CAP_NET_BIND_SERVICE is bit 10.
grep -qx 'CapEff:	0000000000000400' /proc/"$(pid mgit-caddy)"/status
grep -qx 'CapEff:	0000000000000000' /proc/"$(pid mgit-caddy-key)"/status
ok "two users without root, and only Caddy may open the low ports"

before=$(pid mgit-caddy)
site 'respond two'
systemctl reload mgit-caddy
wait_for / two
ok "a reload takes the new config"
site 'nonsense'
if systemctl reload mgit-caddy 2>/dev/null; then false; fi
[ "$(get /)" = two ]
[ "$(pid mgit-caddy)" = "$before" ]
ok "a reload with a broken config fails and changes nothing"

site 'respond two'
old=$(served)
certificate -key $KEY
[ "$(served)" = "$old" ]
systemctl reload mgit-caddy
for _ in $(seq 50); do [ "$(served)" = "$old" ] || break; sleep 0.1; done
[ "$(served)" = "$(on_disk)" ]
[ "$(get /)" = two ]
[ "$(pid mgit-caddy)" = "$before" ]
ok "a reload takes a renewed certificate for the same key"
cp $CONFIG/cert.pem /root/cert.pem
certificate -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout /dev/null
if systemctl reload mgit-caddy 2>/dev/null; then false; fi
cp /root/cert.pem $CONFIG/cert.pem
[ "$(get /)" = two ]
[ "$(pid mgit-caddy)" = "$before" ]
ok "a reload with a certificate for another key fails and changes nothing"
new_key rsa:2048
systemctl restart mgit-caddy-key
systemctl reload mgit-caddy
wait_for / two
[ "$(served)" = "$(on_disk)" ]
ok "a new key of another kind works after a restart of the key service"
new_key ec -pkeyopt ec_paramgen_curve:P-384
systemctl restart mgit-caddy-key
systemctl reload mgit-caddy
wait_for / two

systemctl kill -s KILL mgit-caddy-key
sleep 2
wait_for / two
systemctl kill -s KILL mgit-caddy
sleep 2
wait_for / two
ok "both come back after a crash"

# What a real site needs: files, PHP and a program behind a socket.
mkdir -p /srv/site /srv/other /etc/systemd/system/mgit-caddy.service.d
echo "a file" > /srv/site/file.txt
echo "secret" > /srv/other/secret.txt
ln -s /srv/other/secret.txt /srv/site/link.txt
cat > /srv/site/hello.php <<'END'
<?php
if ($_SERVER['REQUEST_METHOD'] === 'POST') { echo strlen(file_get_contents('php://input')); return; }
if (isset($_GET['server'])) { echo $_SERVER['HTTPS'] . ' ' . $_SERVER['REMOTE_ADDR'] . ' ' . ($_COOKIE['b'] ?? ''); return; }
echo 'PHP says hello';
END
pool=$(echo /etc/php/*/fpm/pool.d/www.conf)
sed -i 's/^listen.group = .*/listen.group = mgit-caddy/' "$pool"
# Not php-fpm.sock, that is a link through /etc/alternatives, which Caddy does not see.
php=$(sed -n 's/^listen = //p' "$pool")
fpm=$(basename "$(echo /usr/lib/systemd/system/php*-fpm.service)")
systemctl enable "$fpm" 2>/dev/null
systemctl restart "$fpm"
cat > /etc/systemd/system/test-app.service <<'END'
[Service]
ExecStart=/usr/bin/python3 /test/app.py /run/test-app/app.sock
RuntimeDirectory=test-app
[Install]
WantedBy=multi-user.target
END
# The sockets have to be there first, because the unit mounts their directories.
cat > /etc/systemd/system/mgit-caddy.service.d/site.conf <<END
[Unit]
Wants=$fpm test-app.service
After=$fpm test-app.service
[Service]
BindReadOnlyPaths=/srv/site /run/php /run/test-app
END
systemctl daemon-reload
systemctl enable --now test-app 2>/dev/null
site "root * /srv/site
	php_fastcgi unix/$php
	reverse_proxy /app/* unix//run/test-app/app.sock
	respond / full
	file_server"
systemctl restart mgit-caddy
wait_for / full
wait_for /file.txt "a file"
[ "$(status /missing.txt)" = 404 ]
[ "$(get /file.txt -r 2-5)" = file ]
ok "serves files"
test -r /srv/site/link.txt
[ "$(status /link.txt)" = 404 ]
ok "a link to files outside the site leads nowhere"
wait_for /hello.php "PHP says hello"
[ "$(get '/hello.php?server' -H 'Cookie: a=1; b=2')" = "on 127.0.0.1 2" ]
head -c 5000000 /dev/zero > /tmp/body
[ "$(get /hello.php --data-binary @/tmp/body)" = 5000000 ]
ok "PHP gets the address, the cookies and a big upload"
[ "$(get /app/x -H 'X-Forwarded-For: 192.0.2.1')" = "/app/x test.example 127.0.0.1" ]
ok "a program behind a socket gets the real address of the visitor"

if journalctl -u mgit-caddy -u mgit-caddy-key --since "-1min" | grep -i 'panic\|segfault'; then false; fi
ok "nothing crashed"
