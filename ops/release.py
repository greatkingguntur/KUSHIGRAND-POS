"""Run from repository root. Uses only Python 3.11+ standard library."""
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tomllib
import urllib.request

ENV = os.environ
PAYMENT = "direct-order-payments"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def unique(pairs):
    require(len(dict(pairs)) == len(pairs), "Duplicate manifest entry")
    return dict(pairs)


def manifest():
    modes = json.loads(Path("ops/functions.json").read_text(), object_pairs_hook=unique)
    found = {p.parent.name for p in Path("supabase/functions").glob("*/index.ts")}
    require(set(modes) == found, f"Function drift: {found ^ set(modes)}")
    config = tomllib.loads(Path("supabase/config.toml").read_text())["functions"]
    require(set(config) <= found, "Stale function configuration")
    for name, mode in modes.items():
        require(re.fullmatch("[a-z0-9-]+", name), "Invalid function slug")
        gateway = config.get(name, {}).get("verify_jwt", True)
        if name in (PAYMENT, "hotel-channel-manager"):
            gateway = False  # Existing signed webhook / handler-auth deployment policy.
        require(mode == ("gateway" if gateway else "handler"), f"Auth policy mismatch: {name}")
    return modes


def verify_migration_checksums(checksums, manifest_lines):
    recorded = {}
    for line in manifest_lines:
        parts = line.split("  ", 1)
        require(len(parts) == 2 and re.fullmatch(r"[0-9a-f]{64}", parts[0]),
                "Invalid migration checksum entry")
        digest, name = parts
        require(name not in recorded, "Duplicate migration checksum entry " + name)
        recorded[name] = digest
    require(set(recorded) == set(checksums),
            "Migration checksum inventory drift. Append new checksums only.")
    for name, digest in checksums.items():
        require(recorded[name] == digest, "Migration checksum drift: " + name)


def migrations():
    files = sorted(
        Path("supabase/migrations").glob("*.sql"),
        key=lambda path: (int(path.name.split("_")[0]), path.name),
    )
    versions = []
    checksums = {}
    for path in files:
        version = path.name.split("_")[0]
        data = path.read_bytes()
        require(re.fullmatch(r"\d{12,14}", version) and data.strip(), path.name)
        require(version not in versions, "Duplicate migration " + version)
        versions.append(version)
        checksums[path.name] = hashlib.sha256(data).hexdigest()
    print("MIGRATION_CHECKSUMS", json.dumps(checksums), flush=True)
    verify_migration_checksums(checksums, Path("ops/migrations.sha256").read_text().splitlines())
    return sorted(versions)


def client():
    source = Path("BalajiProduct/supabase-config.js").read_text()
    url = re.search(r'url: "(https://[a-z0-9]{20}\.supabase\.co)"', source)
    key = re.search(r'anonKey: "(sb_publishable_[\w-]+)"', source)
    require(url and key, "Missing public client configuration")
    return url[1], key[1]


def target(environment, ref):
    require(environment in ("development", "staging", "production"), "Unknown target")
    require(re.fullmatch("[a-z0-9]{20}", ref), "Invalid project ref")
    production = client()[0].split("/")[2].split(".")[0]
    require((environment == "production") == (ref == production), "Project mismatch")


def api(ref, path):
    request = urllib.request.Request(
        f"https://api.supabase.com/v1/projects/{ref}/{path}",
        headers={"Authorization": "Bearer " + ENV["SUPABASE_ACCESS_TOKEN"]})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def verify_backup_archive():
    archive = Path(ENV.get("BACKUP_ARCHIVE", ""))
    checksum_file = Path(ENV.get("BACKUP_SHA256_FILE", ""))
    require(archive.is_file() and archive.stat().st_size > 0,
            "Encrypted production backup is missing or empty")
    require(checksum_file.is_file(), "Production backup checksum is missing")
    expected = checksum_file.read_text().split()[0]
    actual = hashlib.sha256(archive.read_bytes()).hexdigest()
    require(re.fullmatch(r"[0-9a-f]{64}", expected) and actual == expected,
            "Production backup checksum verification failed")


def report(message):
    print(message, flush=True)
    if ENV.get("GITHUB_STEP_SUMMARY"):
        with open(ENV["GITHUB_STEP_SUMMARY"], "a") as stream:
            print("- " + message, file=stream)


def run(*args):
    subprocess.run(["supabase", *args], check=True)


def database_connection(ref, environment):
    host = ENV.get("POOLER_HOST", "").strip()
    if environment == "production":
        require(host, "Production requires SUPABASE_POOLER_HOST; direct database endpoints may resolve to IPv6, which GitHub-hosted runners cannot reach.")
    if host:
        require(re.fullmatch(r"aws-\d+-[a-z0-9-]+\.pooler\.supabase\.com", host),
                "Invalid SUPABASE_POOLER_HOST. Use the Supabase Session Pooler host.")
        return host, "postgres." + ref
    return f"db.{ref}.supabase.co", "postgres"


def deploy(modes, versions):
    ref = ENV["SUPABASE_PROJECT_REF"]
    environment = ENV["TARGET"]
    target(environment, ref)
    require(ENV["CONFIGURED_TARGET"] == environment, "Environment binding missing")
    require(ENV["SUPABASE_ACCESS_TOKEN"] and ENV["SUPABASE_DB_PASSWORD"], "Missing credentials")
    require(ENV["GITHUB_REF"] == "refs/heads/main", "Release only from main")
    report(f"{environment} / {ENV['GITHUB_SHA']} / {len(versions)} migrations")
    monitor = ENV["OPERATION"] == "monitor"
    if environment == "production" and not monitor:
        verify_backup_archive()
        report("Encrypted production backup and SHA-256 checksum verified")
    host, user = database_connection(ref, environment)
    os.environ.update(PGHOST=host, PGUSER=user, PGPASSWORD=ENV["SUPABASE_DB_PASSWORD"],
                      PGDATABASE="postgres", PGSSLMODE="require",
                      PGCONNECT_TIMEOUT="12", PGPORT="5432")
    sql = ["psql", "-X", "-v", "ON_ERROR_STOP=1"]
    if monitor:
        subprocess.run(sql + ["-f", "ops/health.sql"], check=True)
        return
    require(ENV["OPERATION"] in ("release", "rollback"), "Invalid operation")
    def history():
        exists = subprocess.check_output(sql + ["-Atc",
            "select to_regclass('supabase_migrations.schema_migrations') is not null"], text=True)
        if exists.strip() != "t":
            return []
        return subprocess.check_output(sql + ["-Atc",
            "select version from supabase_migrations.schema_migrations order by version"], text=True).splitlines()

    remote = history()
    require(remote == versions[:len(remote)], "Diverged migration history")
    if environment == "production":
        require(remote, "Production database must be initialized")
    if remote:
        subprocess.run(sql + ["-f", "ops/health.sql"], check=True)
    secrets = {s["name"] for s in api(ref, "secrets")}
    required = {"INTEGRATION_CREDENTIALS_ENCRYPTION_KEY"}
    if ENV["DIRECT_PAYMENTS"] == "true":
        required.update(("RAZORPAY_KEY_ID", "RAZORPAY_KEY_SECRET", "RAZORPAY_WEBHOOK_SECRET"))
    else:
        modes.pop(PAYMENT)
        report("Direct payments unchanged")
    for group in [{"RESEND_API_KEY", "RESEND_FROM_EMAIL"},
                  {"TWILIO_ACCOUNT_SID", "TWILIO_AUTH_TOKEN", "TWILIO_FROM_NUMBER"}]:
        if group & secrets:
            required |= group
    require(required <= secrets, f"Missing runtime secrets: {required - secrets}")
    if ENV["OPERATION"] == "release":
        run("link", "--project-ref", ref)
        run("db", "push", "--linked", "--dry-run")
        run("db", "push", "--linked", "--yes")
    require(history() == versions, "Database version mismatch")
    report("Database verified through " + versions[-1])
    subprocess.run(sql + ["-f", "ops/health.sql"], check=True)
    for name, mode in modes.items():
        flags = ["--no-verify-jwt"] if mode == "handler" else []
        run("functions", "deploy", name, "--project-ref", ref, "--yes", *flags)
        report("Deployed " + name)
    active = {row["slug"] for row in api(ref, "functions") if row["status"] == "ACTIVE"}
    require(set(modes) <= active, f"Inactive functions: {set(modes) - active}")


if __name__ == "__main__":
    command, = sys.argv[1:]
    url, key = client()
    if command == "client":
        Path("build").mkdir(exist_ok=True)
        Path("build/pos-client.json").write_text(json.dumps(
            {"SUPABASE_URL": url, "SUPABASE_ANON_KEY": key, "SUPABASE_PUBLISHABLE_KEY": key}))
    elif command == "check":
        print(len(manifest()), "functions,", len(migrations()), "migrations")
    elif command == "deploy":
        deploy(manifest(), migrations())
    else:
        sys.exit("Expected check, client or deploy")
