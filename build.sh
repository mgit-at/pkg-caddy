#!/bin/sh
# Builds out/mgit-caddy_VERSION_amd64.deb. The same commit always gives the same file.
# Needs Debian 13 with golang-go, python3 and ca-certificates. Go fetches the version that go.mod names.
set -eu
cd "$(dirname "$0")"
umask 022
version=$(cat VERSION)
root=out/root
rm -rf out
mkdir -p $root/DEBIAN $root/usr/lib/mgit-caddy $root/usr/lib/systemd/system $root/usr/lib/sysusers.d $root/usr/share/doc/mgit-caddy

export GOOS=linux GOARCH=amd64 GOAMD64=v1 CGO_ENABLED=0 GOTOOLCHAIN=auto GOFLAGS=-mod=readonly
# The tags are those of Caddy's own release.
go build -trimpath -buildvcs=false -tags nobadger,nomysql,nopgx -ldflags '-s -w' \
	-o $root/usr/lib/mgit-caddy/ ./cmd/caddy ./cmd/caddy-key

cp package/systemd/*.service $root/usr/lib/systemd/system/
cp package/sysusers/*.conf $root/usr/lib/sysusers.d/
# The list of modules comes from the program itself, so it holds what is really in there.
GOOS= GOARCH= GOAMD64= GOTOOLCHAIN=$(go env GOVERSION) go run github.com/CycloneDX/cyclonedx-gomod/cmd/cyclonedx-gomod@v1.12.0 \
	bin -json -noserial -std -version "$version" -output out/raw.json $root/usr/lib/mgit-caddy/caddy
# The time, the hash of the tool and a random serial number would differ with each build.
# GitHub's attestation needs a serial number, so it comes from the content.
python3 - out/raw.json > out/mgit-caddy.cdx.json <<'SBOM'
import json, sys, uuid
bom = json.load(open(sys.argv[1]))
del bom["metadata"]["timestamp"], bom["metadata"]["tools"]
bom["serialNumber"] = uuid.uuid5(uuid.NAMESPACE_URL, json.dumps(bom, sort_keys=True)).urn
print(json.dumps(bom, indent=1))
SBOM
rm out/raw.json
cp out/mgit-caddy.cdx.json $root/usr/share/doc/mgit-caddy/sbom.cdx.json
# The licences ask for their text beside the program.
{
	printf '==== pkg-caddy\n\n'
	cat LICENSE
	printf '\n\n==== Go\n\n'
	cat "$(go env GOROOT)/LICENSE"
	go list -deps -tags nobadger,nomysql,nopgx -f '{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}} {{.Dir}}{{end}}{{end}}' ./cmd/caddy ./cmd/caddy-key |
		sort -u | while read -r module number dir; do
		found=$(find "$dir" -maxdepth 1 -type f \( -iname 'license*' -o -iname 'copying*' -o -iname 'notice*' \) | sort)
		[ -n "$found" ] || { echo "no licence in $module" >&2; exit 1; }
		for file in $found; do
			printf '\n\n==== %s %s, %s\n\n' "$module" "$number" "${file##*/}"
			cat "$file"
		done
	done
} > $root/usr/share/doc/mgit-caddy/copyright
sed "s/@VERSION@/$version/" package/control > $root/DEBIAN/control
install -m 755 package/postinst package/prerm $root/DEBIAN/
chmod -R u=rwX,go=rX $root

# One fixed time and a named compression, because the defaults differ between systems.
export SOURCE_DATE_EPOCH=1767225600
find $root -exec touch -h -d @$SOURCE_DATE_EPOCH {} +
dpkg-deb --root-owner-group -Zxz -z6 --threads-max=1 --build $root "out/mgit-caddy_${version}_amd64.deb"
cd out
sha256sum ./*.deb
