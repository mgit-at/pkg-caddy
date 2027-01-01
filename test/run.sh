#!/bin/sh
# Installs the package from out/ in a container with systemd and runs test/inside.sh there.
# PREVIOUS names a directory with the package of the last release, to test the update from it.
# IMAGE names an existing image, otherwise test/Dockerfile is built.
set -eu
cd "$(dirname "$0")/.."
if [ -z "${IMAGE:-}" ]; then
	IMAGE=mgit-caddy-test
	docker build -q -t $IMAGE - < test/Dockerfile
fi
# The units need their own mounts and namespaces, which a normal container may not create.
name=$(docker run -d --privileged --cgroupns=private -v "$PWD/out:/out:ro" -v "$PWD/test:/test:ro" \
	-v "$(realpath "${PREVIOUS:-out}"):/previous:ro" --entrypoint /bin/bash "$IMAGE" \
	-c 'umount /sys/fs/cgroup; mount -t cgroup2 none /sys/fs/cgroup; mount --make-rshared /; exec /sbin/init')
trap 'docker rm -f "$name" >/dev/null' EXIT
booted() {
	docker exec "$name" sh -c 'for i in $(seq 60); do systemctl is-system-running 2>/dev/null | grep -qE "running|degraded" && exit; sleep 0.5; done; exit 1'
}
booted
docker exec "$name" bash /test/inside.sh before-reboot
docker restart -t 20 "$name" >/dev/null
booted
docker exec "$name" bash /test/inside.sh after-reboot
