# Debian with systemd, so that the units run as they do on a server.
FROM debian:13
RUN apt-get update && apt-get install -y --no-install-recommends systemd systemd-sysv dbus openssl curl ca-certificates python3 util-linux
CMD ["/sbin/init"]
