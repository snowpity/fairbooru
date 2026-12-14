#!/usr/bin/env python3
"""Check trusted push/manual deployment workflow routing and permissions."""

from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github" / "workflows" / "deploy.yml"


def main() -> None:
    config = yaml.load(WORKFLOW.read_text(encoding="utf-8"), Loader=yaml.BaseLoader)
    assert config["on"]["push"]["branches"] == ["master"]
    assert config["on"]["workflow_dispatch"]["inputs"]["target"]["options"] == [
        "development",
        "production",
    ]

    validate = config["jobs"]["validate"]["steps"][0]["env"]["TARGET"]
    assert validate == "${{ github.event_name == 'push' && 'development' || inputs.target }}"

    build = config["jobs"]["build-and-publish"]
    deploy = config["jobs"]["deploy"]
    development = config["jobs"]["development"]
    assert development["environment"] == "development"
    assert development["runs-on"] == ["self-hosted", "fairbooru-dev"]
    assert "id-token" not in development.get("permissions", {})
    assert "inputs.target == 'development'" in development["if"]
    assert "refs/heads/master" in development["if"]
    assert "development-placeholder.sh start" in development["steps"][-1]["run"]
    assert "needs.development.outputs.ready == 'true'" in deploy["if"]
    assert "github.event_name == 'workflow_dispatch' && inputs.target == 'production'" in deploy["if"]
    assert "AZURE_CONFIG_DIR" not in deploy["env"]
    assert "probe-development-proxy.sh" in development["steps"][-1]["run"]
    steps = {step["name"]: step for step in deploy["steps"]}
    assert "AZURE_CONFIG_DIR=$RUNNER_TEMP" in steps["Validate target host without reading secrets"]["run"]
    cli = steps["Prepare Azure CLI when missing on the development runner"]
    assert cli["if"] == "env.FAIRBOORU_TARGET == 'development'"
    assert "prepare-azure-cli.sh" in cli["run"]
    assert build["runs-on"] == "ubuntu-latest"
    manifest = next(step for step in build["steps"] if step.get("name") == "Write the non-secret digest manifest")
    assert manifest["env"]["TARGET"] == validate
    assert "development) prefix=fairbooru-dev ;;" in manifest["run"]
    assert "production) prefix=fairbooru-prod ;;" in manifest["run"]
    assert "FAIRBOORU_OBJECT_PREFIX=%s" in manifest["run"]
    assert "id-token" not in build["permissions"]
    assert deploy["runs-on"] == ["self-hosted", "fairbooru-dev"]
    assert deploy["environment"]["name"] == validate
    assert deploy["env"]["FAIRBOORU_TARGET"] == validate
    assert deploy["env"]["FAIRBOORU_KEY_VAULT_NAME"] == "${{ vars.FAIRBOORU_KEY_VAULT_NAME }}"
    assert deploy["env"]["FAIRBOORU_KEY_VAULT_SECRET_PREFIX"] == "${{ vars.FAIRBOORU_KEY_VAULT_SECRET_PREFIX }}"
    assert deploy["env"]["FAIRBOORU_KEY_VAULT_ACCESS_MODE"] == "${{ vars.FAIRBOORU_KEY_VAULT_ACCESS_MODE }}"
    assert deploy["env"]["FAIRBOORU_KEY_VAULT_ACCESS_APPROVED"] == "${{ vars.FAIRBOORU_KEY_VAULT_ACCESS_APPROVED }}"
    assert deploy["permissions"]["id-token"] == "write"
    assert deploy["env"]["FAIRBOORU_PRODUCTION_ENABLED"] == "${{ vars.FAIRBOORU_PRODUCTION_ENABLED }}"
    assert "pull_request" not in config["on"]
    step_names = [step["name"] for step in deploy["steps"]]
    assert step_names.index("Validate target host without reading secrets") < step_names.index(
        "Log in to Azure with this Environment's OIDC identity"
    )

    print("Unraid workflow trigger, target routing, and OIDC permission checks passed.")


if __name__ == "__main__":
    main()
