#!/usr/bin/env python3
"""Check the image repository's Renovate workflow and configuration safeguards."""
import json
import re
from pathlib import Path

import json5
import yaml

root = Path(__file__).resolve().parents[2]
workflow = yaml.safe_load((root / ".github/workflows/renovate.yml").read_text())
events = workflow.get("on", workflow.get(True))
assert set(events) == {"schedule", "workflow_dispatch"}
assert events["schedule"] == [{"cron": "15 12 * * 2"}]
mode = events["workflow_dispatch"]["inputs"]["mode"]
assert mode["default"] == "dry-run" and mode["options"] == ["dry-run", "live"]
assert workflow["permissions"] == {}
assert set(workflow["jobs"]) == {"renovate"}
job = workflow["jobs"]["renovate"]
assert not job.get("permissions")
assert job["environment"] == "dependency-maintenance"
assert "github.repository == 'WayneSherman/aurora-dx-nix'" in job["if"]
assert "github.ref == 'refs/heads/main'" in job["if"]
assert "github.event_name == 'schedule'" in job["if"]
assert "github.event_name == 'workflow_dispatch'" in job["if"]
bot = job["env"]["BOT_IMAGE"]
assert re.fullmatch(r"docker\.io/renovate/renovate:\d+\.\d+\.\d+@sha256:[0-9a-f]{64}", bot)
steps = job["steps"]
names = [step["name"] for step in steps]
verify, token, run = (names.index(name) for name in (
    "Verify the pinned Renovate image", "Create repository-scoped App token", "Run Renovate"))
assert verify < token < run
assert "cosign verify" in steps[verify]["run"]
assert "https://token.actions.githubusercontent.com" in steps[verify]["run"]
assert "https://github.com/renovatebot/renovate/.github/workflows/build.yml@refs/heads/main" in steps[verify]["run"]
for step in steps:
    if "uses" in step:
        assert re.fullmatch(r"[^@\s]+@[0-9a-f]{40}", step["uses"]), step["uses"]
    assert not re.search(r"\b(?:cosign\s+sign|docker\s+push|podman\s+push|oras\s+push|skopeo\s+copy)\b", step.get("run", ""))
scope = steps[token]["with"]
assert steps[token]["uses"].startswith("actions/create-github-app-token@")
assert scope["owner"] == "WayneSherman" and scope["repositories"] == "aurora-dx-nix"
assert {key: value for key, value in scope.items() if key.startswith("permission-")} == {
    "permission-contents": "write", "permission-pull-requests": "write",
    "permission-workflows": "write", "permission-statuses": "write",
}
assert steps[run]["uses"].startswith("renovatebot/github-action@")
assert steps[run]["with"]["mount-docker-socket"] == "false"
assert steps[run]["with"]["renovate-image"] == "${{ env.BOT_IMAGE }}"
env = steps[run]["env"]
assert json.loads(env["RENOVATE_FORCE"]) == {"automerge": False}
assert env["RENOVATE_EXIT_CODE_FOR_ERRORS"] == "true"
assert "inputs.mode != 'live'" in env["RENOVATE_DRY_RUN"] and "'full'" in env["RENOVATE_DRY_RUN"]
assert json.loads(env["RENOVATE_REPOSITORIES"]) == ["WayneSherman/aurora-dx-nix"]
assert env["RENOVATE_REQUIRE_CONFIG"] == "required" and env["RENOVATE_ONBOARDING"] == "false"
config = json5.loads((root / ".github/renovate.json5").read_text())
assert config["baseBranchPatterns"] == ["test-image"]
assert config["automerge"] is False and config["minimumReleaseAge"] == "7 days"
assert config["rebaseWhen"] == "behind-base-branch"
assert config["lockFileMaintenance"]["enabled"] is False
assert "tests/nix/**" in config["ignorePaths"]
print(bot)
