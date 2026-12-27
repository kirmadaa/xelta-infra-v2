#!/usr/bin/env python3
"""Make preprod's env files from dev's.

Preprod is configured like dev, except for what belongs to a region: its own PostgreSQL and
Redis, its cell code and peers, its backend address, and the public -test hostnames.
Everything else, MongoDB included, is dev's value.

  preprod-env-from-dev.py check    read and convert, change nothing
  preprod-env-from-dev.py upload   also write the nine files (three services, three regions)

Prints variable names only, never values. The env buckets keep old versions.
"""
import re
import secrets
import subprocess
import sys
from urllib.parse import urlsplit

DEV_REGION, DEV_SHORT = "ap-south-1", "aps1"
REGIONS = {"ap-south-1": ("aps1", "in"), "eu-north-1": ("eun1", "eu"), "us-east-2": ("use2", "us")}
HOSTS = {"app-dev.xelta.ai": "app-test.xelta.ai", "api-dev.xelta.ai": "api-test.xelta.ai"}
APP, API = "https://app-test.xelta.ai", "https://api-test.xelta.ai"
# Not PostgreSQL or Redis, only on the same host as one of them in dev: keeps dev's value.
KEEP = {"ELASTICSEARCH_URL"}
REQUIRED = {
    "backend": ["JWT_SECRET", "DATABASE_URL", "XELTA_GATEWAY_SECRET"],
    "kong": ["XELTA_GATEWAY_SECRET", "CSRF_ENABLED", "DEBUG_LOG", "RL_GLOBAL_PER_MIN",
             "RL_AUTH_PUBLIC_PER_MIN", "RL_PROTECTED_PER_MIN", "RL_GENERATION_PER_MIN",
             "RL_WEBHOOKS_PER_MIN", "GLOBAL_MAX_BODY_MB", "UPLOAD_MAX_BODY_MB"],
    "frontend": [],
}


def aws(*args, stdin=None):
    run = subprocess.run(["aws", *args], input=stdin, capture_output=True, text=True)
    if run.returncode:
        raise RuntimeError(f"aws {' '.join(args[:2])}: {run.stderr.strip()}")
    return run.stdout


def parse(text):
    env = {}
    for line in text.replace("\r", "").lstrip("\ufeff").split("\n"):
        match = re.match(r"\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$", line)
        if match:
            env.setdefault(match[1], match[2])
    return env


def unset(value):
    return not value or bool(re.search(r"[<>]", value))


def region_databases(env, region, pg_password, redis_password):
    """Point every PostgreSQL and Redis variable at the region's own servers."""
    pg = f"pg-regional.{region}.platform.internal"
    redis = f"redis-rw.{region}.platform.internal"
    pg_parts = {"HOST": pg, "PORT": "5432", "USER": "xelta", "USERNAME": "xelta",
                "PASSWORD": pg_password, "DB": "xelta", "DATABASE": "xelta"}
    redis_parts = {"HOST": redis, "PORT": "6379", "PASSWORD": redis_password, "TLS": "false", "SSL": "false"}
    old_hosts, out = set(), {}
    for name, value in env.items():
        bare = value.strip("\"'")
        scheme = bare.split("://")[0].lower() if "://" in bare else ""
        pg_part = re.fullmatch(r"(?:.*_)?(?:PG|POSTGRES)_([A-Z]+)", name)
        redis_part = re.fullmatch(r"(?:.*_)?REDIS_([A-Z_]+)", name)
        if scheme in ("postgres", "postgresql"):
            old_hosts.add(urlsplit(bare).hostname)
            value = f"postgresql://xelta:{pg_password}@{pg}:5432/xelta"
        elif scheme in ("redis", "rediss"):
            old = urlsplit(bare)
            old_hosts.add(old.hostname)
            value = f"redis://:{redis_password}@{redis}:6379{old.path if old.path != '/' else ''}"
        elif pg_part and pg_part[1] in pg_parts:
            if pg_part[1] == "HOST":
                old_hosts.add(bare)
            value = pg_parts[pg_part[1]]
        elif redis_part and redis_part[1] in ("USERNAME", "USER", "SERVER_NAME"):
            continue  # password only, no TLS
        elif redis_part and redis_part[1] in redis_parts:
            if redis_part[1] == "HOST":
                old_hosts.add(bare)
            value = redis_parts[redis_part[1]]
        out[name] = value
    return out, {h for h in old_hosts if h and h not in ("localhost", "127.0.0.1", pg, redis)}


def convert(service, dev, region, pg_password, redis_password, cell_secret):
    cell = REGIONS[region][1]
    backend = f"http://backend.ecs.preprod.{region}.platform.internal:5000"
    peers = ",".join(f"{c}=http://kong.ecs.preprod.{r}.platform.internal:8000"
                     for r, (_, c) in REGIONS.items() if r != region)
    env = {}
    for name, value in dev.items():
        for old, new in HOSTS.items():
            value = value.replace(old, new)
        env[name] = value
    env, old_hosts = region_databases(env, region, pg_password, redis_password)
    redis_url = f"redis://:{redis_password}@redis-rw.{region}.platform.internal:6379"
    cells = {"XELTA_CELL_REGION": cell, "XELTA_CELL_PEERS": peers, "XELTA_CELL_SECRET": cell_secret}

    if service == "backend":
        env.update(cells)
        env.update({"XELTA_LIVE_REGIONS": "in,eu,us", "XELTA_DEFAULT_HOME_REGION": "in"})
        env.update({"PG_HOST": f"pg-regional.{region}.platform.internal", "PG_PORT": "5432",
                    "PG_USER": "xelta", "PG_PASSWORD": pg_password, "PG_DB": "xelta",
                    "POSTGRES_URL": f"postgresql://xelta:{pg_password}@pg-regional.{region}.platform.internal:5432/xelta"})
        env.setdefault("REDIS_URL", redis_url)
        for prefix in ("REDIS", "PMT_REDIS"):
            env.update({f"{prefix}_HOST": f"redis-rw.{region}.platform.internal",
                        f"{prefix}_PORT": "6379", f"{prefix}_PASSWORD": redis_password})
    elif service == "kong":
        # xlt-kong derives all its Redis settings from REDIS_URL.
        env = {k: v for k, v in env.items()
               if not re.match(r"(SESSION|RATELIMIT)_REDIS_(?!TIMEOUT)|XELTA_REDIS_PASSWORD$", k)}
        env.update(cells)
        env.update({"REDIS_URL": redis_url, "APP_UPSTREAM_URL": backend, "AD_TEMPLATE_UPSTREAM_URL": backend,
                    "SESSION_MODE": "required",   # pinned by dev's pipeline too
                    "TRUST_CF_COUNTRY": "true"})  # the load balancer admits Cloudflare only
        # What dev's pipeline adds when its file lacks them. There is no k3s in preprod: these
        # routes fail, but Kong needs a value to start.
        for name in ("XELTA_VIEW_UPSTREAM_URL", "PAYMENT_XLT_UPSTREAM_URL"):
            if unset(env.get(name)):
                env[name] = f"https://k3s.{region}.platform.internal:443"
        env["RL_PUBLIC_PER_MIN"] = env.get("RL_PUBLIC_PER_MIN") or "120"
        origins = [o.strip() for o in env.get("ALLOWED_ORIGINS", "").strip("\"'").split(",") if o.strip()]
        env["ALLOWED_ORIGINS"] = ",".join(dict.fromkeys(origins + [APP]))
    else:
        # As dev's pipeline sets them: the browser calls the frontend's own address, and the
        # frontend's server forwards to Kong.
        env.update({"NEXT_PUBLIC_API_BASE_URL": APP, "API_BASE_URL": API, "KONG_BASE_URL": API,
                    "NEXT_PUBLIC_XELTA_WS": API.replace("https", "wss") + "/ws"})

    problems = [f"{n} is missing or a placeholder in dev's file" for n in REQUIRED[service] if unset(env.get(n))]
    problems += [f"{n} still points at a dev PostgreSQL or Redis server"
                 for n, v in env.items() if n not in KEEP and any(h in v for h in old_hosts)]
    return env, problems


def report(service, dev, env):
    changed = sorted(n for n in env if n in dev and env[n] != dev[n])
    print(f"{service}: {len(env)} variables")
    print(f"  changed: {', '.join(changed) or '-'}")
    print(f"  added:   {', '.join(sorted(set(env) - set(dev))) or '-'}")
    print(f"  removed: {', '.join(sorted(set(dev) - set(env))) or '-'}")


def main():
    if sys.argv[1:] not in (["check"], ["upload"]):
        sys.exit(__doc__)
    account = aws("sts", "get-caller-identity", "--query", "Account", "--output", "text").strip()

    def read(bucket_env, region, short, service):
        return parse(aws("s3", "cp", f"s3://xelta-{bucket_env}-{short}-ecs-env-{account}/services/{service}/.env",
                         "-", "--region", region))

    dev = {s: read("dev", DEV_REGION, DEV_SHORT, s) for s in REQUIRED}

    # One secret for every cell; keep the one already in use so that a rerun does not change it.
    try:
        cell_secret = read("preprod", DEV_REGION, DEV_SHORT, "backend").get("XELTA_CELL_SECRET", "")
    except RuntimeError as error:
        if "404" not in str(error) and "NoSuchKey" not in str(error):
            raise
        cell_secret = ""
    if len(cell_secret) < 32:
        cell_secret = secrets.token_hex(32)

    files, problems = {}, []
    for region in REGIONS:
        pg, redis = (aws("ssm", "get-parameter", "--region", region, "--with-decryption", "--name",
                         f"/platform/secret/preprod/{region}/{name}-password",
                         "--query", "Parameter.Value", "--output", "text").strip() for name in ("postgres", "valkey"))
        for service in REQUIRED:
            env, found = convert(service, dev[service], region, pg, redis, cell_secret)
            files[region, service] = env
            problems += [f"{service}: {p}" for p in found]
            if region == DEV_REGION:
                report(service, dev[service], env)
    if dev["backend"].get("XELTA_GATEWAY_SECRET") != dev["kong"].get("XELTA_GATEWAY_SECRET"):
        problems.append("XELTA_GATEWAY_SECRET differs between dev's backend and Kong files")
    if problems:
        sys.exit("nothing uploaded:\n  " + "\n  ".join(dict.fromkeys(problems)))
    if sys.argv[1] == "check":
        print("check only: nothing uploaded")
        return
    for (region, service), env in files.items():
        target = f"s3://xelta-preprod-{REGIONS[region][0]}-ecs-env-{account}/services/{service}/.env"
        aws("s3", "cp", "-", target, "--region", region, stdin="".join(f"{k}={v}\n" for k, v in env.items()))
        print(f"uploaded {service} to {region}")


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as error:
        sys.exit(str(error))
