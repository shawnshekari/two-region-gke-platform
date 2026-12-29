#!/usr/bin/env python3
"""Sends real log lines from the local test cluster to Cloud Logging.

It proves that the log exports and the BigQuery queries work before any GKE cluster is paid for.
Each entry has the same form that GKE gives it, and its cluster name shows that it is a sample.

Usage: kubectl logs ... | scripts/send_sample_logs.py --project PROJECT_ID --application NAME
"""

import argparse
import hashlib
import json
import os
import re
import sys
import urllib.request
from datetime import datetime
from typing import Any

WRITE_URL = "https://logging.googleapis.com/v2/entries:write"
# Google accepts at most 1000 entries in one call.
ENTRIES_PER_CALL = 1000
SAMPLE_CLUSTER = "local-test"


def convert(line: str, project: str, application: str) -> dict[str, Any] | None:
    """Turn one line into the entry that GKE would create, or None if it is not one of ours."""
    try:
        payload = json.loads(line)
        timestamp = datetime.fromisoformat(payload.pop("time"))
        severity = payload.pop("severity")
    except (ValueError, KeyError, TypeError, AttributeError):
        return None
    return {
        "logName": f"projects/{project}/logs/stdout",
        "resource": {
            "type": "k8s_container",
            "labels": {
                "project_id": project,
                "location": "local",
                "cluster_name": SAMPLE_CLUSTER,
                "namespace_name": "apps",
                "pod_name": f"{application}-sample",
                "container_name": application,
            },
        },
        "timestamp": timestamp.isoformat(),
        # The same line always gets the same ID, so sending it twice does not count it twice.
        "insertId": hashlib.sha256(line.encode()).hexdigest()[:32],
        "severity": severity,
        "jsonPayload": payload,
    }


def send(entries: list[dict[str, Any]], token: str) -> None:
    """Send one group of entries. An answer other than success raises an error."""
    request = urllib.request.Request(
        WRITE_URL,
        data=json.dumps({"entries": entries}).encode(),
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=30) as response:  # noqa: S310
        response.read()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", required=True)
    parser.add_argument("--application", required=True, choices=["quotes-api", "events-api"])
    arguments = parser.parse_args()
    if not re.fullmatch(r"[a-z][a-z0-9-]{4,28}[a-z0-9]", arguments.project):
        parser.error("--project is not a valid project ID")
    token = os.environ.get("GOOGLE_OAUTH_ACCESS_TOKEN", "")
    if not token:
        parser.error("GOOGLE_OAUTH_ACCESS_TOKEN is not set. See docs/setup.md.")

    lines = [line for line in sys.stdin if line.strip()]
    entries = [
        entry
        for line in lines
        if (entry := convert(line, arguments.project, arguments.application)) is not None
    ]
    if not entries:
        print("No log lines were found, so nothing was sent.", file=sys.stderr)
        return 1
    for start in range(0, len(entries), ENTRIES_PER_CALL):
        send(entries[start : start + ENTRIES_PER_CALL], token)
    skipped = len(lines) - len(entries)
    print(f"Sent {len(entries)} entries for {arguments.application}. Skipped {skipped} lines.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
