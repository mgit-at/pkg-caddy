# Debian with systemd, so that the units run as they do on a server.
# Only what the tests need themselves. The package has to bring its own dependencies.
FROM debian:13
RUN apt-get update && apt-get install -y --no-install-recommends systemd systemd-sysv dbus openssl curl ca-certificates python3 php-fpm
CMD ["/sbin/init"]
