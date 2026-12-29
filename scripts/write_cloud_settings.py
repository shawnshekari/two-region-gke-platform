#!/usr/bin/env python3
"""Turns the results of the Terraform platform stack into settings for the other scripts.

It reads `terraform output -json` from standard input and fills a folder with the Helm settings of
each cluster, the public certificate, and settings.sh, which scripts/apps_common.sh loads.
"""

import argparse
import json
import re
import shlex
import sys
from pathlib import Path

# Google's load balancers and health checks always come from these two published ranges.
LOAD_BALANCER_RANGES = ["130.211.0.0/22", "35.191.0.0/16"]


class WrongInputError(Exception):
    """The Terraform results are not what this program expects."""


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--folder", type=Path, required=True, help="where to write the settings")
    parser.add_argument("--project", required=True, help="ID of the Google Cloud project")
    parser.add_argument("--image-repository", required=True, help="address of the images")
    arguments = parser.parse_args()
    if not re.fullmatch(r"[a-z][a-z0-9-]{4,28}[a-z0-9]", arguments.project):
        parser.error("--project is not a project ID")
    if not re.fullmatch(
        r"[a-z0-9.-]+-docker\.pkg\.dev/[a-z0-9-]+/[a-z0-9-]+", arguments.image_repository
    ):
        parser.error("--image-repository must look like us-docker.pkg.dev/PROJECT/NAME")
    if not arguments.folder.is_dir():
        parser.error(f"--folder does not exist: {arguments.folder}")
    return arguments


def read_results(text: str) -> dict:
    """Read the Terraform results, and refuse them if something is missing."""
    try:
        results = {name: output["value"] for name, output in json.loads(text).items()}
    except (ValueError, AttributeError, KeyError, TypeError) as error:
        raise WrongInputError(
            f"this is not the output of terraform output -json: {error}"
        ) from error
    needed = {"clusters", "public_url", "public_certificate", "gateway", "database"}
    if missing := needed - results.keys():
        raise WrongInputError(f"these results are missing: {', '.join(sorted(missing))}")
    roles = [cluster["role"] for cluster in results["clusters"].values()]
    if roles.count("primary") != 1:
        raise WrongInputError("exactly one cluster must be the primary")
    return results


def application_settings(cluster_name: str, project: str, repository: str, database: dict) -> dict:
    """Build the Helm settings of both applications for one cluster."""

    def common(application: str) -> dict:
        return {
            "clusterName": cluster_name,
            "image": {"repository": f"{repository}/{application}"},
            "multiCluster": True,
            # The global load balancer needs longer than a local one to notice a leaving pod.
            "stopDelaySeconds": 30,
            "settings": {
                "TRACE_EXPORTER": "google_cloud",
                "GOOGLE_CLOUD_PROJECT": project,
                "PROFILER_ENABLED": "true",
            },
        }

    quotes, events = common("quotes-api"), common("events-api")
    # Only for the autoscaling test. No public route leads to it.
    quotes["settings"]["LOAD_ENDPOINT_ENABLED"] = "true"
    database_settings = {"DATABASE_HOST": database["host"], "DATABASE_SSL_MODE": "require"}
    events["settings"] |= database_settings
    events["secretManager"] = {"project": project}
    events["migrations"] = {"settings": database_settings}
    return {"quotes-api": quotes, "events-api": events}


def traffic_settings(is_primary: bool, gateway: dict, database: dict) -> dict:
    """Build the Helm settings of the traffic chart for one cluster."""
    return {
        "gateway": {"name": "public", "namespace": "gateway"},
        "multiCluster": {
            "enabled": True,
            "isPrimary": is_primary,
            "securityPolicy": gateway["security_policy"],
        },
        "loadBalancerSources": [{"ipBlock": {"cidr": cidr}} for cidr in LOAD_BALANCER_RANGES],
        "databaseDestinations": [{"ipBlock": {"cidr": database["network"]}}],
        "allowGoogleApis": True,
    }


def write_settings(results: dict, folder: Path, project: str, repository: str) -> None:
    """Write everything. The primary cluster comes last, because it is always changed last."""
    clusters = sorted(results["clusters"].values(), key=lambda item: item["role"] == "primary")
    for cluster in clusters:
        cluster_folder = folder / "values" / cluster["name"]
        cluster_folder.mkdir(parents=True, exist_ok=True)
        files = application_settings(cluster["name"], project, repository, results["database"])
        files["traffic"] = traffic_settings(
            cluster["role"] == "primary", results["gateway"], results["database"]
        )
        for name, content in files.items():
            # Every JSON file is also a valid YAML file, which is what Helm reads.
            (cluster_folder / f"{name}.yaml").write_text(json.dumps(content, indent=2) + "\n")

    certificate = ""
    if results["public_certificate"]:
        certificate = str(folder.resolve() / "certificate.pem")
        Path(certificate).write_text(results["public_certificate"])
    settings = {
        "PROJECT_ID": project,
        "IMAGE_REPOSITORY": repository,
        "CLUSTER_CONTEXTS": " ".join(cluster["name"] for cluster in clusters),
        "VALUES_FOLDER": str(folder.resolve() / "values"),
        "BASE_URL": results["public_url"],
        "PUBLIC_CERTIFICATE": certificate,
        # A changed route reaches all of Google's locations within about a minute.
        "SETTLE_SECONDS": "60",
        "READY_TIMEOUT_SECONDS": "900",
    }
    lines = [f"{name}={shlex.quote(value)}" for name, value in settings.items()]
    (folder / "settings.sh").write_text("\n".join(lines) + "\n")


def main() -> None:
    arguments = parse_arguments()
    try:
        results = read_results(sys.stdin.read())
        write_settings(results, arguments.folder, arguments.project, arguments.image_repository)
    except (WrongInputError, KeyError, OSError) as error:
        sys.exit(f"The settings could not be written: {error!r}")


if __name__ == "__main__":
    main()
