from __future__ import annotations

import json
import subprocess
import time
from functools import lru_cache
from pathlib import Path

from tasting.core.constants import TASTING_POSTGRES_PORT
from tasting.core.package import compute_infra_state_hash, load_benchmark_yaml


@lru_cache(maxsize=32)
def _project_name(pkg: Path) -> str:
    bm = load_benchmark_yaml(pkg)
    return f"tasting-{bm['name']}-{bm['version'].replace('.', '-')}"


def _compose_cmd(pkg: Path, *args: str) -> list[str]:
    compose_file = str(pkg / "infra" / "docker-compose.yml")
    return ["docker", "compose", "-f", compose_file, "-p", _project_name(pkg), *args]


def _wait_for_healthy(pkg: Path, timeout: int = 120) -> None:
    """Poll docker compose ps until all services are healthy or timeout."""
    deadline = time.monotonic() + timeout
    project = _project_name(pkg)
    while time.monotonic() < deadline:
        result = subprocess.run(
            ["docker", "compose", "-p", project, "ps", "--format", "json"],
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            time.sleep(2)
            continue
        try:
            raw = result.stdout.strip()
            if raw.startswith("["):
                services = json.loads(raw)
            else:
                services = [json.loads(line) for line in raw.splitlines() if line.strip()]
        except Exception:
            time.sleep(2)
            continue
        if services and all(
            (s.get("Health", "").lower() == "healthy" or
             (s.get("Health", "") == "" and s.get("State", "").lower() == "running"))
            for s in services
        ) and any(s.get("Health", "").lower() == "healthy" for s in services):
            return
        time.sleep(3)
    raise TimeoutError(f"Infra for {pkg.name} did not become healthy within {timeout}s")


def _check_port_owner(port: int) -> str | None:
    """Return the container name that owns a host port, or None."""
    try:
        result = subprocess.run(
            ["docker", "ps", "--format", "{{.Names}}\t{{.Ports}}"],
            capture_output=True, text=True,
        )
        for line in result.stdout.splitlines():
            parts = line.split("\t", 1)
            if len(parts) == 2 and f":{port}->" in parts[1]:
                return parts[0]
    except Exception:
        pass
    return None


def _compose_owns_port(pkg: Path, port: int) -> bool:
    """Return True if our compose project has a service bound to the given host port."""
    result = subprocess.run(
        _compose_cmd(pkg, "ps", "--format", "json"),
        capture_output=True, text=True,
    )
    if result.returncode != 0:
        return False
    try:
        raw = result.stdout.strip()
        services = json.loads(raw) if raw.startswith("[") else [
            json.loads(line) for line in raw.splitlines() if line.strip()
        ]
        for svc in services:
            for pub in (svc.get("Publishers") or []):
                if pub.get("PublishedPort") == port:
                    return True
    except Exception:
        pass
    return False


def bring_up(pkg: Path) -> None:
    """docker compose up -d, wait for healthy, run seed verification.

    Detects port conflicts caused by leftover containers and surfaces
    a clear error with the exact command to resolve them.
    """
    expected_port = TASTING_POSTGRES_PORT
    compose_result = subprocess.run(
        _compose_cmd(pkg, "up", "-d"),
        capture_output=True, text=True,
    )

    if compose_result.returncode != 0:
        owner = _check_port_owner(expected_port)
        if owner:
            raise RuntimeError(
                f"Port {expected_port} is already bound by container '{owner}'.\n"
                f"Stop it first:  docker rm -f {owner}\n"
                f"Then re-run the tasting command."
            )
        raise subprocess.CalledProcessError(
            compose_result.returncode,
            compose_result.args,
            compose_result.stdout,
            compose_result.stderr,
        )

    _wait_for_healthy(pkg)

    # After compose up, verify our container actually owns the port.
    # docker compose up exits 0 even when port binding silently fails because
    # another container already owns the port — the container starts, its
    # internal healthcheck passes, but the host port stays owned by the interloper.
    if not _compose_owns_port(pkg, expected_port):
        owner = _check_port_owner(expected_port)
        owner_hint = f"\n  docker rm -f {owner}" if owner else ""
        raise RuntimeError(
            f"Port {expected_port} is not bound to the tasting infra container "
            f"(owned by '{owner or 'unknown'}').\n"
            f"This is usually a leftover container from a previous setup.\n"
            f"Stop it and retry:{owner_hint}\n"
            f"  tasting run ..."
        )

    seed = pkg / "infra" / "seed.sh"
    # The FULL postgres image runs init scripts for many databases after pg_isready passes.
    # Retry seed for up to 90 seconds to let init scripts complete.
    _seed_retries = 18
    _seed_delay = 5
    for attempt in range(_seed_retries):
        result = subprocess.run(
            ["bash", str(seed)],
            capture_output=True,
            text=True,
            cwd=str(pkg),
        )
        if result.returncode == 0:
            break
        is_conn_error = (
            "Connection refused" in result.stderr
            or "server closed the connection" in result.stderr
            or "could not connect" in result.stderr
        )
        if not is_conn_error or attempt == _seed_retries - 1:
            raise RuntimeError(
                f"seed.sh failed (exit {result.returncode}):\n{result.stderr}"
            )
        print(f"  postgres still initializing, retrying seed in {_seed_delay}s "
              f"(attempt {attempt + 1}/{_seed_retries})...")
        time.sleep(_seed_delay)


def tear_down(pkg: Path) -> None:
    """docker compose down. Failure is a warning, not an error."""
    try:
        result = subprocess.run(_compose_cmd(pkg, "down"), capture_output=True, text=True, check=True)
    except (subprocess.CalledProcessError, FileNotFoundError, OSError) as exc:
        stderr_tail = getattr(exc, "stderr", "") or ""
        print(f"[warn] docker compose down failed: {exc}\n{stderr_tail[-500:]}")


def infra_state_hash(pkg: Path) -> str:
    return compute_infra_state_hash(pkg)
