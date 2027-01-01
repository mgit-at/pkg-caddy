"""Usage: find_key.py PID KEYFILE. Exit code 0 if the private key is in the memory of the process, 1 if not."""

import re
import subprocess
import sys

pid, file = sys.argv[1:]
text = subprocess.run(["openssl", "pkey", "-in", file, "-noout", "-text"], capture_output=True, text=True, check=True).stdout
secret = bytes.fromhex(re.sub(r"[\s:]", "", re.search(r"priv:(.*?)pub:", text, re.S)[1])).lstrip(b"\0")
# Go may hold the number in either byte order.
needles = secret, secret[::-1]
read = 0
with open(f"/proc/{pid}/maps") as maps, open(f"/proc/{pid}/mem", "rb", 0) as memory:
    for entry in maps:
        start, end = (int(n, 16) for n in entry.split()[0].split("-"))
        if "r" not in entry.split()[1] or "[v" in entry:
            continue
        memory.seek(start)
        try:
            data = memory.read(end - start)
        except OSError:
            continue
        read += len(data)
        if any(n in data for n in needles):
            sys.exit(0)
if read < 1_000_000:
    sys.exit(f"only {read} bytes could be read")
sys.exit(1)
