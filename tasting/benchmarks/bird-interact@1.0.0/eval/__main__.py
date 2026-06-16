"""
Thin Tasting-authored wrapper for the BIRD-Interact evaluator.
Exposes a stable CLI surface: --submission, --output, --pg-password, --pg-host, --pg-port.

Internally calls the vendored eval_bird_interact_batch:batch_eval
after patching DEFAULT_DB_CONFIG with host/port from the environment or CLI flags.
This is needed because the upstream code hard-codes host 'bird_interact_postgresql'
but Tasting exposes the DB on localhost:55432.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

# Put vendor/ on sys.path so upstream flat imports work
_VENDOR = Path(__file__).parent / "vendor"
if str(_VENDOR) not in sys.path:
    sys.path.insert(0, str(_VENDOR))

import postgresql_utils  # vendored
import eval_bird_interact_batch  # vendored


def main() -> None:
    parser = argparse.ArgumentParser(description="BIRD-Interact batch evaluator wrapper")
    parser.add_argument("--submission", required=True, help="Path to submission JSONL")
    parser.add_argument("--output", required=True, help="Path to write normalized eval_output.json")
    parser.add_argument(
        "--pg-password",
        default=os.environ.get("BIRD_INTERACT_PG_PASSWORD", "123123"),
        help="Postgres password (defaults to BIRD_INTERACT_PG_PASSWORD env, then '123123')",
    )
    parser.add_argument("--pg-host", default="localhost", help="Postgres host")
    parser.add_argument("--pg-port", type=int, default=55432, help="Postgres port")
    args = parser.parse_args()

    # Patch upstream DEFAULT_DB_CONFIG with Tasting's port mapping
    postgresql_utils.DEFAULT_DB_CONFIG["host"] = args.pg_host
    postgresql_utils.DEFAULT_DB_CONFIG["port"] = args.pg_port

    submission_path = str(Path(args.submission).resolve())
    output_path = str(Path(args.output).resolve())

    # Run the upstream evaluator
    eval_bird_interact_batch.batch_eval(submission_path, pg_password=args.pg_password)

    # The upstream evaluator writes: <submission>_output_with_status.jsonl
    status_jsonl = submission_path.replace(".jsonl", "_output_with_status.jsonl")

    per_task: dict[str, dict] = {}
    total = 0
    successes = 0

    try:
        with open(status_jsonl) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                rec = json.loads(line)
                instance_id = rec.get("instance_id", "")
                status = rec.get("status", "error")
                error_msg = rec.get("error_msg", "") or ""
                per_task[instance_id] = {"status": status, "error_msg": error_msg}
                total += 1
                if status == "success":
                    successes += 1
    except FileNotFoundError:
        print(f"ERROR: output JSONL not found: {status_jsonl}", file=sys.stderr)
        sys.exit(1)

    success_rate = successes / total if total > 0 else 0.0
    result = {
        "per_task": per_task,
        "aggregate": {"success_rate": success_rate},
    }

    with open(output_path, "w") as f:
        json.dump(result, f, indent=2)

    print(f"eval_output written to {output_path}")
    print(f"Total: {total}, Successes: {successes}, Success rate: {success_rate*100:.2f}%")


if __name__ == "__main__":
    main()
