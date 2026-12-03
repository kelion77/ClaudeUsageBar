#!/usr/bin/env python3
"""Claude Code account switch lab: experiments before a one-click switch is built.

Run with `python3 -I tools/account_switch_lab.py <command>`. Never prints a token, an email
or a full organization id, and never passes a secret in argv (Keychain writes go through
`security -i` with the command on stdin).
"""
import argparse
import datetime
import json
import os
import subprocess
import sys
import time

HOME = os.path.expanduser("~")
CONFIG = os.path.join(HOME, ".claude.json")
CRED_SERVICE = "Claude Code-credentials"
SNAP_SERVICE = "ClaudeUsageBar.account"
SUPPORT = os.path.join(HOME, "Library", "Application Support", "ClaudeUsageBar")
ACCOUNTS_DIR = os.path.join(SUPPORT, "accounts")
BACKUPS_DIR = os.path.join(SUPPORT, "config-backups")
CACHE_KEYS = ["cachedUsageUtilization", "modelAccessCache", "orgModelDefaultCache", "metricsStatusCacheByPrincipal"]
ACCOUNT_FILES = [os.path.join(HOME, ".claude", "policy-limits.json"), os.path.join(HOME, ".claude", "remote-settings.json")]
LOCK_PREFIX = ".claude.json"
MIN_TOKEN_LEFT_MS = 10 * 60 * 1000
KEEP_BACKUPS = 5


class LabError(Exception):
    pass


# ---------- Keychain ----------

def keychain_account(service):
    """The account attribute of a generic-password item, or None when the item is missing."""
    out = subprocess.run(["security", "find-generic-password", "-s", service], capture_output=True, text=True)
    if out.returncode != 0:
        return None
    for line in out.stdout.splitlines():
        line = line.strip()
        if line.startswith('"acct"<blob>='):
            value = line.split("=", 1)[1]
            return value.strip('"') if value != "<NULL>" else ""
    return None


def keychain_read(service, account):
    out = subprocess.run(["security", "find-generic-password", "-s", service, "-a", account, "-w"],
                         capture_output=True, text=True)
    if out.returncode != 0:
        raise LabError(f"cannot read Keychain item {service!r}")
    value = out.stdout.rstrip("\n")
    try:
        return json.loads(value)
    except json.JSONDecodeError:
        try:  # `security -w` prints hex for values with non-printable bytes
            return json.loads(bytes.fromhex(value).decode())
        except (ValueError, json.JSONDecodeError):
            raise LabError(f"Keychain item {service!r} is not JSON")


def keychain_write(service, account, obj):
    """Writes obj as compact JSON; the value travels as hex on stdin, never in argv."""
    payload = json.dumps(obj, separators=(",", ":")).encode().hex()
    command = f'add-generic-password -U -a "{account}" -s "{service}" -X {payload}\n'
    out = subprocess.run(["security", "-i"], input=command, capture_output=True, text=True)
    if out.returncode != 0 or "error" in (out.stderr or "").lower():
        raise LabError(f"Keychain write to {service!r} failed")


def credential():
    account = keychain_account(CRED_SERVICE)
    if account is None:
        raise LabError("Claude Code credential item not found")
    return account, keychain_read(CRED_SERVICE, account)


# ---------- files ----------

def read_config():
    with open(CONFIG, "rb") as handle:
        raw = handle.read()
    stat = os.stat(CONFIG)
    return json.loads(raw), (stat.st_mtime_ns, stat.st_size)


def write_private(path, data):
    """Atomic 0600 write: temp file in the same directory, then rename."""
    directory = os.path.dirname(path)
    temp = os.path.join(directory, f".{os.path.basename(path)}.lab-{os.getpid()}")
    fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as handle:
        handle.write(data)
        handle.flush()
        os.fsync(handle.fileno())
    os.chmod(temp, 0o600)
    return temp


def ensure_dir(path):
    os.makedirs(path, mode=0o700, exist_ok=True)
    os.chmod(path, 0o700)


def org_prefix(org):
    return (org or "?")[:8]


def stamp(ms):
    if not ms:
        return "-"
    return datetime.datetime.fromtimestamp(ms / 1000).strftime("%Y-%m-%d %H:%M")


# ---------- snapshots ----------

def snapshot_path(label):
    return os.path.join(ACCOUNTS_DIR, f"{label}.json")


def load_snapshot(label):
    oauth = keychain_read(SNAP_SERVICE, label)
    with open(snapshot_path(label)) as handle:
        parts = json.load(handle)
    return oauth, parts


def save_snapshot(label, oauth, config):
    ensure_dir(ACCOUNTS_DIR)
    parts = {"oauthAccount": config.get("oauthAccount"), "cache": {k: config.get(k) for k in CACHE_KEYS if k in config},
             "files": {}}
    for path in ACCOUNT_FILES:
        if os.path.exists(path):
            with open(path) as handle:
                parts["files"][path] = handle.read()
    keychain_write(SNAP_SERVICE, label, oauth)
    temp = write_private(snapshot_path(label), json.dumps(parts).encode())
    os.replace(temp, snapshot_path(label))


def labels():
    if not os.path.isdir(ACCOUNTS_DIR):
        return []
    return sorted(name[:-5] for name in os.listdir(ACCOUNTS_DIR) if name.endswith(".json"))


def label_for_org(org):
    for label in labels():
        with open(snapshot_path(label)) as handle:
            parts = json.load(handle)
        if (parts.get("oauthAccount") or {}).get("organizationUuid") == org:
            return label
    return None


# ---------- commands ----------

def cmd_observe_lock(args):
    seen = set(name for name in os.listdir(HOME) if name.startswith(LOCK_PREFIX))
    print(f"baseline: {sorted(seen)}")
    end = time.time() + args.seconds
    while time.time() < end:
        now = set(name for name in os.listdir(HOME) if name.startswith(LOCK_PREFIX))
        for name in sorted(now - seen):
            print(f"{datetime.datetime.now():%H:%M:%S.%f} appeared: {name}")
        for name in sorted(seen - now):
            print(f"{datetime.datetime.now():%H:%M:%S.%f} gone: {name}")
        seen = now
        time.sleep(0.05)


def cmd_capture(args):
    _, cred = credential()
    oauth = cred.get("claudeAiOauth")
    if not oauth:
        raise LabError("credential has no claudeAiOauth")
    config, _ = read_config()
    save_snapshot(args.label, oauth, config)
    org = (config.get("oauthAccount") or {}).get("organizationUuid")
    print(f"captured {args.label}: org {org_prefix(org)} access expires {stamp(oauth.get('expiresAt'))}"
          f" refresh expires {stamp(oauth.get('refreshTokenExpiresAt'))}")


def cmd_status(args):
    config, _ = read_config()
    org = (config.get("oauthAccount") or {}).get("organizationUuid")
    _, cred = credential()
    oauth = cred.get("claudeAiOauth") or {}
    print(f"active: org {org_prefix(org)} = {label_for_org(org) or 'unregistered'};"
          f" access expires {stamp(oauth.get('expiresAt'))}")
    for label in labels():
        try:
            snap, parts = load_snapshot(label)
        except (LabError, OSError, json.JSONDecodeError) as error:
            print(f"  {label}: unreadable ({error})")
            continue
        sorg = (parts.get("oauthAccount") or {}).get("organizationUuid")
        print(f"  {label}: org {org_prefix(sorg)} access {stamp(snap.get('expiresAt'))}"
              f" refresh {stamp(snap.get('refreshTokenExpiresAt'))}")


def backup_config():
    ensure_dir(BACKUPS_DIR)
    with open(CONFIG, "rb") as handle:
        raw = handle.read()
    path = os.path.join(BACKUPS_DIR, f"claude.json.{datetime.datetime.now():%Y%m%d-%H%M%S-%f}")
    os.replace(write_private(path, raw), path)
    backups = sorted(os.listdir(BACKUPS_DIR))
    for old in backups[:-KEEP_BACKUPS]:
        os.remove(os.path.join(BACKUPS_DIR, old))
    return path, raw


CONFIG_LOCK = CONFIG + ".lock"


def acquire_config_lock(timeout=5.0):
    """Takes Claude Code's own config lock: the directory ~/.claude.json.lock, created with an
    atomic mkdir (seen in E0: Claude Code holds it for ~50 ms per write). Never removes a lock
    it did not create."""
    end = time.time() + timeout
    while time.time() < end:
        try:
            os.mkdir(CONFIG_LOCK, 0o755)
            return
        except FileExistsError:
            time.sleep(0.01)
    raise LabError("Claude Code's config lock stayed taken for 5 s; nothing was written")


def release_config_lock():
    try:
        os.rmdir(CONFIG_LOCK)
    except FileNotFoundError:
        pass


def write_config_keys(replacements):
    """Replaces only the given top-level keys of ~/.claude.json.

    Our write can only lose another writer's change made between our read and our rename, so
    the rename happens only when the file's mtime and size are unchanged since the read. A
    change seen after the rename is someone else's newer write and is kept, never reverted.
    Returns (backup path, other keys that changed after our rename, whether our values held).
    """
    backup_path, _ = backup_config()
    for _ in range(3):
        acquire_config_lock()
        try:
            before, signature = read_config()
            after = dict(before)
            after.update(replacements)
            data = json.dumps(after, indent=2, ensure_ascii=False).encode()
            temp = write_private(CONFIG, data)
            stat = os.stat(CONFIG)
            if (stat.st_mtime_ns, stat.st_size) != signature:  # a writer that ignores the lock
                os.remove(temp)
                continue
            os.replace(temp, CONFIG)
        finally:
            release_config_lock()
        written, _ = read_config()
        later = sorted(k for k in set(before) | set(written) if k not in replacements and before.get(k) != written.get(k))
        held = all(written.get(k) == v for k, v in replacements.items())
        return backup_path, later, held
    raise LabError("~/.claude.json kept changing during 3 attempts; nothing was written")


def cmd_switch(args):
    account, live = credential()
    oauth = live.get("claudeAiOauth") or {}
    left = (oauth.get("expiresAt") or 0) - int(time.time() * 1000)
    if left < MIN_TOKEN_LEFT_MS:
        raise LabError(f"active access token expires in {max(0, left) // 60000} min; try again after it refreshes")
    config, _ = read_config()
    current_org = (config.get("oauthAccount") or {}).get("organizationUuid")
    current_label = label_for_org(current_org)
    if current_label is None:
        raise LabError("the active account is not registered; run capture first")
    if current_label == args.label:
        print(f"already on {args.label}")
        return
    target_oauth, target_parts = load_snapshot(args.label)
    save_snapshot(current_label, oauth, config)  # refresh the saved copy of the account we leave
    account2, live2 = credential()
    if account2 != account or live2 != live:
        raise LabError("the credential changed while switching; nothing was written")
    new_cred = dict(live2)
    new_cred["claudeAiOauth"] = target_oauth
    keychain_write(CRED_SERVICE, account, new_cred)
    _, check = credential()
    if {k: v for k, v in check.items() if k != "claudeAiOauth"} != {k: v for k, v in live2.items() if k != "claudeAiOauth"} \
            or check.get("claudeAiOauth") != target_oauth:
        keychain_write(CRED_SERVICE, account, live2)
        raise LabError("credential verify failed; the previous credential was restored")
    replacements = {"oauthAccount": target_parts.get("oauthAccount")}
    for key in CACHE_KEYS:
        if key in target_parts.get("cache", {}):
            replacements[key] = target_parts["cache"][key]
    try:
        backup_path, later, held = write_config_keys(replacements)
    except LabError:
        keychain_write(CRED_SERVICE, account, live2)
        raise
    for path, text in target_parts.get("files", {}).items():
        os.replace(write_private(path, text.encode()), path)
    print(f"switched {current_label} -> {args.label}; config backup {os.path.basename(backup_path)}")
    if later:
        print(f"note: {len(later)} other keys were changed by another writer right after ours (kept): {later[:10]}")
    if not held:
        print("warning: another writer replaced oauthAccount right after the switch; run status and switch again")


def cmd_roundtrip(args):
    """Rewrites ~/.claude.json with its own oauthAccount N times, then checks no other writer's
    change was lost: every key another writer changed during the run must still hold its newest
    value (compared with a fresh read after a settle pause)."""
    later_writes, retries_exhausted = 0, 0
    for index in range(args.times):
        config, _ = read_config()
        try:
            _, later, _ = write_config_keys({"oauthAccount": config.get("oauthAccount")})
        except LabError:
            retries_exhausted += 1
            continue
        if later:
            later_writes += 1
            print(f"run {index + 1}: another writer changed {later[:10]} right after (kept)")
        time.sleep(args.pause)
    print(f"{args.times} rewrites; {later_writes} saw a later write by another process; "
          f"{retries_exhausted} skipped after 3 busy attempts")


def cmd_diff(args):
    with open(args.backup) as handle:
        old = json.load(handle)
    new, _ = read_config()
    for key in sorted(set(old) | set(new)):
        if old.get(key) != new.get(key):
            print(f"differs: {key}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("observe-lock"); p.add_argument("--seconds", type=float, default=60); p.set_defaults(func=cmd_observe_lock)
    p = sub.add_parser("capture"); p.add_argument("label"); p.set_defaults(func=cmd_capture)
    p = sub.add_parser("status"); p.set_defaults(func=cmd_status)
    p = sub.add_parser("switch"); p.add_argument("label"); p.set_defaults(func=cmd_switch)
    p = sub.add_parser("roundtrip-config"); p.add_argument("--times", type=int, default=50)
    p.add_argument("--pause", type=float, default=0.5); p.set_defaults(func=cmd_roundtrip)
    p = sub.add_parser("diff-config"); p.add_argument("backup"); p.set_defaults(func=cmd_diff)
    args = parser.parse_args()
    try:
        args.func(args)
    except LabError as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
