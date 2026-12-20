"""Check the latest main run for each required workflow at the release SHA."""
import json
import os
import subprocess

REQUIRED = {"cloud-database-ci.yml", "flutter-ci.yml", "website-auth-payment-e2e.yml",
            "publish-public-pages.yml", "web-pos-ci.yml"}


def blocked(runs, sha):
    latest = {}
    for run in runs:
        path = run["path"].split("/")[-1]
        if run["head_sha"] == sha and run["head_branch"] == "main" and run["event"] in ("push", "workflow_dispatch"):
            if path not in latest or run["id"] > latest[path]["id"]:
                latest[path] = run
    return sorted(name for name in REQUIRED if latest.get(name, {}).get("conclusion") != "success")


if __name__ == "__main__":
    sha = os.environ["GITHUB_SHA"]
    response = subprocess.check_output(["gh", "api",
        f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/runs?head_sha={sha}&per_page=100"])
    failed = blocked(json.loads(response)["workflow_runs"], sha)
    if failed:
        raise SystemExit("Required workflows missing or unsuccessful: " + ", ".join(failed))
