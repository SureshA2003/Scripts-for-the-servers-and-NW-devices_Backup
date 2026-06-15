#!/usr/bin/env python3
"""
Network Device Configuration Backup Script
Automates SSH-based config backups for routers/switches (Cisco IOS, Juniper, etc.)
Saves timestamped configs locally and logs all activity.
"""

import os
import logging
import datetime
import time
import json
from pathlib import Path

try:
    import paramiko
except ImportError:
    print("Install dependency: pip install paramiko")
    exit(1)

# ──────────────────────────────────────────────
# CONFIGURATION
# ──────────────────────────────────────────────

BACKUP_DIR = Path("./device_backups")
LOG_FILE   = Path("./backup.log")
TIMEOUT    = 30  # seconds

# Device list — edit as needed
DEVICES = [
    {
        "hostname": "192.168.1.1",
        "name":     "core-router-01",
        "vendor":   "cisco",          # cisco | juniper | generic
        "username": "admin",
        "password": "secret",         # prefer SSH keys in production
        "port":     22,
    },
    {
        "hostname": "192.168.1.2",
        "name":     "dist-switch-01",
        "vendor":   "cisco",
        "username": "admin",
        "password": "secret",
        "port":     22,
    },
    {
        "hostname": "10.0.0.1",
        "name":     "fw-juniper-01",
        "vendor":   "juniper",
        "username": "netadmin",
        "password": "junipersecret",
        "port":     22,
    },
]

# Commands per vendor to pull running config
BACKUP_COMMANDS = {
    "cisco":   "show running-config",
    "juniper": "show configuration | display set",
    "generic": "show running-config",
}

# ──────────────────────────────────────────────
# LOGGING SETUP
# ──────────────────────────────────────────────

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s  %(levelname)-8s  %(message)s",
    handlers=[
        logging.FileHandler(LOG_FILE),
        logging.StreamHandler(),
    ],
)
log = logging.getLogger(__name__)


# ──────────────────────────────────────────────
# HELPERS
# ──────────────────────────────────────────────

def get_backup_path(device: dict) -> Path:
    """Return a timestamped file path for this device's backup."""
    ts  = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    dir_ = BACKUP_DIR / device["name"]
    dir_.mkdir(parents=True, exist_ok=True)
    return dir_ / f"{device['name']}_{ts}.cfg"


def ssh_get_config(device: dict) -> str | None:
    """SSH into a device and retrieve its running configuration."""
    ssh = paramiko.SSHClient()
    ssh.set_missing_host_key_policy(paramiko.AutoAddPolicy())

    try:
        log.info(f"Connecting to {device['name']} ({device['hostname']}) …")
        ssh.connect(
            hostname=device["hostname"],
            port=device["port"],
            username=device["username"],
            password=device["password"],
            timeout=TIMEOUT,
            look_for_keys=False,
            allow_agent=False,
        )

        cmd = BACKUP_COMMANDS.get(device["vendor"], BACKUP_COMMANDS["generic"])
        log.info(f"  Running: {cmd}")
        _, stdout, stderr = ssh.exec_command(cmd, timeout=TIMEOUT)

        output = stdout.read().decode("utf-8", errors="replace")
        errors = stderr.read().decode("utf-8", errors="replace").strip()

        if errors:
            log.warning(f"  STDERR from {device['name']}: {errors}")

        return output if output.strip() else None

    except paramiko.AuthenticationException:
        log.error(f"  Authentication failed for {device['name']}")
    except paramiko.SSHException as e:
        log.error(f"  SSH error on {device['name']}: {e}")
    except Exception as e:
        log.error(f"  Unexpected error on {device['name']}: {e}")
    finally:
        ssh.close()

    return None


def save_config(device: dict, config: str) -> Path:
    """Write the config to a timestamped file and return its path."""
    path = get_backup_path(device)
    path.write_text(config, encoding="utf-8")
    log.info(f"  Saved → {path}  ({len(config):,} bytes)")
    return path


def cleanup_old_backups(device: dict, keep: int = 30):
    """Keep only the N most-recent backups per device."""
    device_dir = BACKUP_DIR / device["name"]
    if not device_dir.exists():
        return
    backups = sorted(device_dir.glob("*.cfg"))
    for old in backups[:-keep]:
        old.unlink()
        log.info(f"  Deleted old backup: {old.name}")


def write_summary(results: list[dict]):
    """Append a JSON summary of this run to the log directory."""
    summary_path = BACKUP_DIR / "last_run_summary.json"
    summary = {
        "run_at":  datetime.datetime.now().isoformat(),
        "results": results,
    }
    summary_path.write_text(json.dumps(summary, indent=2))
    log.info(f"Summary written → {summary_path}")


# ──────────────────────────────────────────────
# MAIN
# ──────────────────────────────────────────────

def main():
    log.info("=" * 60)
    log.info("Network Config Backup — starting")
    log.info("=" * 60)

    BACKUP_DIR.mkdir(parents=True, exist_ok=True)

    results   = []
    succeeded = 0
    failed    = 0

    for device in DEVICES:
        start = time.time()
        config = ssh_get_config(device)

        if config:
            saved_path = save_config(device, config)
            cleanup_old_backups(device, keep=30)
            elapsed = round(time.time() - start, 2)
            results.append({
                "device":  device["name"],
                "status":  "success",
                "file":    str(saved_path),
                "elapsed": elapsed,
            })
            succeeded += 1
        else:
            log.error(f"  FAILED to back up {device['name']}")
            results.append({
                "device": device["name"],
                "status": "failed",
            })
            failed += 1

    write_summary(results)

    log.info("=" * 60)
    log.info(f"Done — {succeeded} succeeded, {failed} failed")
    log.info("=" * 60)


if __name__ == "__main__":
    main()
