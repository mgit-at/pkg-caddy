#!/bin/sh
# Builds Caddy's own release again and compares it with the published file.
# So our way of building is proven before we change the Go version and modules.
set -eu
cd "$(dirname "$0")"
version=$(sed 's/+.*//' VERSION)
release=https://github.com/caddyserver/caddy/releases/download/v$version
dir=$(mktemp -d)
trap 'chmod -R u+w "$dir"; rm -rf "$dir"' EXIT

for file in checksums.txt linux_amd64.tar.gz buildable-artifact.tar.gz; do
	curl -sSfL --retry 3 -o "$dir/caddy_${version}_$file" "$release/caddy_${version}_$file"
done
(cd "$dir" && sha512sum --ignore-missing --strict -c "caddy_${version}_checksums.txt")
mkdir "$dir/official"
tar xzf "$dir/caddy_${version}_linux_amd64.tar.gz" -C "$dir/official" caddy

# Caddy's release job builds in this directory of its git checkout, and Go notes the commit in the program.
git clone -q --depth 1 --branch "v$version" https://github.com/caddyserver/caddy "$dir/source"
mkdir "$dir/source/caddy-build"
tar xzf "$dir/caddy_${version}_buildable-artifact.tar.gz" -C "$dir/source/caddy-build"
toolchain=$(go version "$dir/official/caddy" | sed 's/.*: //')
cd "$dir/source/caddy-build"
GOTOOLCHAIN=$toolchain GOOS=linux GOARCH=amd64 GOAMD64=v1 CGO_ENABLED=0 \
	go build -trimpath -mod=readonly -tags nobadger,nomysql,nopgx -ldflags '-s -w' -o "$dir/ours" .
sha256sum "$dir/ours" "$dir/official/caddy"
cmp "$dir/ours" "$dir/official/caddy"
echo "Caddy $version, built with $toolchain: the same file."
