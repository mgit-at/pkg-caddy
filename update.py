#!/usr/bin/env python3
"""Moves go.mod, go.sum and VERSION to the versions that we should ship now.

It starts from scratch each time: the newest patch version of Caddy, with the module versions
that Caddy's release names, and the newest patch version of Go. Only modules with a known hole
go further, to the lowest version that fixes it. New lines such as Caddy 2.12 or Go 1.28 are
only reported, a person has to change them.

With the argument "check" it changes nothing and fails if a module has a hole that is already fixed.

GOVULNDB names another vulnerability database than https://vuln.go.dev.
"""

import datetime
import json
import os
import re
import subprocess
import sys
import urllib.request
from pathlib import Path

CADDY = "github.com/caddyserver/caddy/v2"
GOVULNCHECK = "golang.org/x/vuln/cmd/govulncheck@v1.11.0"
TAGS = "nobadger,nomysql,nopgx"
PROXY = "https://proxy.golang.org"
# A Caddy release without a security fix waits, so that a hijacked one has time to be noticed.
WAIT = datetime.timedelta(days=3)


def run(*command, ok=(0,)):
    done = subprocess.run(command, stdout=subprocess.PIPE, text=True)
    if done.returncode not in ok:
        raise SystemExit(f"{' '.join(command)}: exit {done.returncode}\n{done.stdout[-3000:]}")
    return done.stdout


def fetch(address):
    with urllib.request.urlopen(address, timeout=60) as answer:
        return answer.read().decode()


def key(version):
    """Sorts versions. A pre-release such as 1.2.3-0.2026... comes before 1.2.3."""
    numbers, _, pre = version.removeprefix("v").removesuffix("+incompatible").partition("-")
    return [int(n) for n in numbers.split(".")], not pre, pre


def line(version):
    return version.rsplit(".", 1)[0]


def newest(current, versions):
    """The newest patch version, and newer lines if there are any."""
    final = sorted((v for v in versions if re.fullmatch(r"\d+\.\d+\.\d+", v)), key=key)
    for other in sorted({line(v) for v in final if key(v) > key(current) and line(v) != line(current)}):
        print(f"::warning::There is a new line, {other}, and {current} is used. A person has to change it.")
    return [v for v in final if line(v) == line(current) and key(v) >= key(current)]


def holes():
    """Modules with a known hole, and the lowest version that fixes all of them."""
    # Without -test, and also holes in code that Caddy cannot reach. Exit code 0 in JSON mode, also with holes.
    text = run("go", "run", GOVULNCHECK, "-db", os.environ.get("GOVULNDB", "https://vuln.go.dev"), "-tags", TAGS, "-format", "json", "./...")
    found, decoder, at = {}, json.JSONDecoder(), 0
    while at < len(text.rstrip()):
        entry, at = decoder.raw_decode(text, at + len(text[at:]) - len(text[at:].lstrip()))
        finding = entry.get("finding")
        if finding and finding.get("fixed_version"):
            module = finding["trace"][0]["module"]
            found[module] = max(found.get(module, "v0.0.0"), finding["fixed_version"], key=key)
    return found


def main():
    os.chdir(Path(__file__).resolve().parent)
    if sys.argv[1:] == ["check"]:
        found = holes()
        sys.exit(f"Known holes with a fix: {found}" if found else None)
    old = Path("VERSION").read_text().strip()
    caddy, go, revision = re.fullmatch(r"([\d.]+)\+go([\d.]+)-(\d+)", old).groups()
    before = Path("go.mod").read_text()

    # Go's toolchains are a module as well, so the proxy knows them.
    toolchains = re.findall(r"-go([\d.]+)\.linux-amd64$", fetch(f"{PROXY}/golang.org/toolchain/@v/list"), re.M)
    new_go = newest(go, toolchains)[-1]

    new_caddy = caddy
    for version in newest(caddy, [v.removeprefix("v") for v in fetch(f"{PROXY}/{CADDY}/@v/list").split()]):
        released = datetime.datetime.fromisoformat(json.loads(fetch(f"{PROXY}/{CADDY}/@v/v{version}.info"))["Time"])
        if version == caddy or datetime.datetime.now(datetime.timezone.utc) - released >= WAIT:
            new_caddy = version

    def pin(version):
        Path("go.mod").write_text(f"module github.com/mgit-at/pkg-caddy\n\ngo 1.26.0\n\ntoolchain go{new_go}\n\nrequire {CADDY} v{version}\n")
        Path("go.sum").unlink(missing_ok=True)
        run("go", "mod", "tidy")

    pin(new_caddy)
    for _ in range(10):
        found = holes()
        if "stdlib" in found:
            print(f"::warning::Go {new_go} has a known hole, fixed in {found.pop('stdlib')}.")
        if CADDY in found:
            new_caddy = found.pop(CADDY).removeprefix("v")
            if line(new_caddy) != line(caddy):
                raise SystemExit(f"Caddy {caddy} has a hole that only {new_caddy} fixes. A person has to change the line.")
            pin(new_caddy)
            continue
        if not found:
            break
        for module, version in found.items():
            run("go", "mod", "edit", f"-require={module}@{version}")
        run("go", "mod", "tidy")
    else:
        raise SystemExit(f"These holes stay open: {found}")

    if (new_caddy, new_go) != (caddy, go):
        revision = 1
    elif Path("go.mod").read_text() != before:
        revision = int(revision) + 1
    new = f"{new_caddy}+go{new_go}-{revision}"
    Path("VERSION").write_text(new + "\n")
    print(f"{old} -> {new}" if new != old else f"{old} is current")


main()
