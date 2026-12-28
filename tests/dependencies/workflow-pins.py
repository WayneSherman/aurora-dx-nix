#!/usr/bin/env python3
"""Validate workflow YAML and external Action/reusable-workflow commit pins."""
import re
from pathlib import Path

import yaml


PINNED = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[^@\s]+)?@[0-9a-f]{40}")


def check_pin(value, location, local_prefixes):
    if isinstance(value, str):
        # Same-repository references are already tied to the checked-out revision.
        if any(value.startswith(prefix) and len(value) > len(prefix)
               for prefix in local_prefixes) and "@" not in value:
            return
        if PINNED.fullmatch(value):
            return
    raise ValueError(f"{location}: expected a full 40-hex commit SHA for external uses: {value!r}")


def check_workflow(path):
    workflow = yaml.safe_load(path.read_text(encoding="utf-8"))
    jobs = workflow.get("jobs") if isinstance(workflow, dict) else None
    if not isinstance(jobs, dict) or not jobs:
        raise ValueError("expected a nonempty jobs mapping")
    for name, job in jobs.items():
        location = f"jobs.{name}"
        if not isinstance(job, dict):
            raise ValueError(f"{location}: expected a mapping")
        if "uses" in job:
            check_pin(job["uses"], f"{location}.uses",
                      ("./.github/workflows/", "$/.github/workflows/"))
        steps = job.get("steps", [])
        if not isinstance(steps, list):
            raise ValueError(f"{location}.steps: expected a list")
        for index, step in enumerate(steps, 1):
            step_location = f"{location}.steps[{index}]"
            if not isinstance(step, dict):
                raise ValueError(f"{step_location}: expected a mapping")
            if "uses" in step:
                check_pin(step["uses"], f"{step_location}.uses", ("./",))


def main():
    directory = Path(__file__).resolve().parents[2] / ".github/workflows"
    paths = sorted([*directory.glob("*.yml"), *directory.glob("*.yaml")])
    if not paths:
        raise SystemExit(f"No workflow YAML files found in {directory}")
    for path in paths:
        try:
            check_workflow(path)
        except (OSError, ValueError, yaml.YAMLError) as error:
            raise SystemExit(f"{path.name}: {error}") from None
        print(f"PASS: {path.name} YAML and external uses pins")


if __name__ == "__main__":
    main()
