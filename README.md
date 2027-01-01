# pkg-caddy

Builds [Caddy](https://caddyserver.com) as the Debian package `mgit-caddy`, for Debian 13 on amd64.

Caddy itself is unchanged. What differs from its own release:

- It is built with the current Go version, and modules with a known hole are raised to the lowest version that fixes it.
- One more module lets Caddy use a TLS key that it never sees. The key is in a small service of its own, `caddy-key`.
- Both run in hardened systemd units without root.

The packages here are **not signed for apt**. GitHub only attests which commit and workflow a file comes from:

    gh attestation verify mgit-caddy_*.deb --repo mgit-at/pkg-caddy

## Use

| File | Content |
|---|---|
| `/etc/mgit-caddy/Caddyfile` | The config |
| `/etc/mgit-caddy/cert.pem` | The certificate with its chain |
| `/etc/mgit-caddy-key/key.pem` | The private key as PKCS #8, for root only |

    {
        admin off
        persist_config off
        auto_https off
        servers {
            protocols h1 h2
        }
    }
    https://example.org {
        tls {
            protocols tls1.3
            get_certificate mgit_key_service /etc/mgit-caddy/cert.pem /run/mgit-caddy-key/key.sock
        }
        respond "Hello"
    }

Then `systemctl enable --now mgit-caddy`. `systemctl reload` reads the Caddyfile and the certificate again. It fails and
keeps the old ones if the new ones are broken or the certificate does not fit the key. After a new key,
restart `mgit-caddy-key` as well.

Limits: TLS 1.3 only with the key service, TCP ports 80 and 443 only, no HTTP/3. Caddy sees no website directory until a
drop-in adds it with `BindReadOnlyPaths=`.

For PHP, add `/run/php` the same way and name the real socket, such as `/run/php/php8.4-fpm.sock`. `php-fpm.sock` is a link
through `/etc/alternatives`, which Caddy does not see either. PHP's pool has to let the group `mgit-caddy` use its socket.

## Build

    ./build.sh                 # needs Debian 13 with golang-go, python3 and ca-certificates
    test/run.sh                # installs the result in a container, needs Docker
    ./reproduce-official.sh    # builds Caddy's own release and compares it byte for byte
    ./update.py                # moves to the versions that should be shipped now

The test updates from the last release if `PREVIOUS=` names a directory with its package. It checks the sandbox, TLS, a renewed
certificate, files, PHP, a program behind a Unix socket, a crash, a reboot and the removal. Nothing is published before it passes.

The same commit always gives the same package, so anyone can check ours.

## Updates

A workflow runs `update.py` every four hours. If the result passes all tests, it goes to `main` and is published without a
person. That covers patch versions of Go and Caddy and modules with a fixed hole. Caddy releases without a security fix wait
three days. New lines such as Caddy 2.12 or Go 1.28 need a person.

## Licence

Apache 2.0, like Caddy. The licences of all modules are in `/usr/share/doc/mgit-caddy/copyright`.
