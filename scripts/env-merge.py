#!/usr/bin/env python3
"""Merge KEY=VALUE env files into one, for ECS environmentFiles / kubectl --from-env-file.

  env-merge.py [--base FILE]... [--default FILE]... [--force FILE]... > out.env

  --base     later files override earlier ones (the app's own .env)
  --default  sets a key only if no base file set it (e.g. PMT_REDIS_* fallbacks)
  --force    always wins (infra-owned values such as REDIS_URL)

Comments, blank lines and a leading "export " are dropped. Matching surrounding
quotes are stripped: neither ECS nor kubectl unquotes values. Missing or empty
files are fine. Values are never printed to stderr.
"""
import argparse
import re
import sys

KEY = re.compile(r"^[A-Za-z_][A-Za-z0-9_.-]*$")


def parse(path):
    out = {}
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except FileNotFoundError:
        return out
    for n, raw in enumerate(lines, 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export "):].lstrip()
        key, sep, value = line.partition("=")
        key = key.strip()
        if not sep or not KEY.match(key):
            # don't echo the line: it may be a value
            sys.exit(f"{path}:{n}: not a KEY=VALUE line")
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        if "\n" in value or "\r" in value:
            sys.exit(f"{path}:{n}: multi-line values are not supported ({key})")
        out[key] = value
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", action="append", default=[])
    ap.add_argument("--default", action="append", default=[])
    ap.add_argument("--force", action="append", default=[])
    a = ap.parse_args()

    env = {}
    for f in a.base:
        env.update(parse(f))
    for f in a.default:
        for k, v in parse(f).items():
            env.setdefault(k, v)
    for f in a.force:
        env.update(parse(f))
    sys.stdout.write("".join(f"{k}={v}\n" for k, v in sorted(env.items())))


if __name__ == "__main__":
    main()
