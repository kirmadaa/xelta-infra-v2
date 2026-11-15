#!/usr/bin/env python3
"""Remove region-specific keys from an env file, so it can be the base for another region.

  env-strip.py FILE [--drop KEY]... [--drop-internal PREFIX]... > out.env

  --drop KEY             remove KEY (a trailing * matches a prefix, e.g. NOTIF_REDIS_*)
  --drop-internal PREFIX remove every PREFIX* key when PREFIX + "HOST" points at this
                         region's own infra (*.k3s.internal or valkey.platform*): env-sync
                         re-adds them with the target region's values. A PREFIX*HOST
                         elsewhere (e.g. a managed Redis) is kept as is.

Lines are copied unchanged otherwise. Values are never printed to stderr.
"""
import argparse
import sys

INTERNAL = (".k3s.internal", "valkey.platform")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("file")
    ap.add_argument("--drop", action="append", default=[])
    ap.add_argument("--drop-internal", action="append", default=[])
    a = ap.parse_args()

    try:
        with open(a.file, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except FileNotFoundError:
        return

    def key_of(line):
        s = line.strip()
        if not s or s.startswith("#"):
            return None
        if s.startswith("export "):
            s = s[len("export "):].lstrip()
        return s.partition("=")[0].strip()

    values = {}
    for line in lines:
        k = key_of(line)
        if k:
            values[k] = line.partition("=")[2].strip().strip("\"'")

    drop_prefixes = [d[:-1] for d in a.drop if d.endswith("*")]
    drop_keys = {d for d in a.drop if not d.endswith("*")}
    for p in a.drop_internal:
        host = values.get(p + "HOST", "")
        if any(m in host for m in INTERNAL):
            drop_prefixes.append(p)

    for line in lines:
        k = key_of(line)
        if k and (k in drop_keys or any(k.startswith(p) for p in drop_prefixes)):
            continue
        sys.stdout.write(line + "\n")


if __name__ == "__main__":
    main()
