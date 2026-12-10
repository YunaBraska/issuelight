"""Drive real Icinga passive results and optionally check the app while they are live."""

import base64
import json
import os
import ssl
import subprocess
import sys
import urllib.parse
import urllib.request

SERVICES = ("probe-soft", "probe-hard", "probe-muted", "probe-flapping")


def request(path, payload=None):
    account = f"issuelight-basic:{os.environ['ISSUELIGHT_ICINGA_BASIC_PASSWORD']}"
    auth = base64.b64encode(account.encode()).decode()
    base = os.environ["ISSUELIGHT_LIVE_ICINGA_URL"]
    headers = {"Authorization": f"Basic {auth}", "Accept": "application/json"}
    body = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        body = json.dumps(payload).encode()
    message = urllib.request.Request(f"{base}/v1/{path}", data=body, headers=headers)
    context = ssl.create_default_context(cafile=os.environ["ISSUELIGHT_LIVE_ICINGA_CA_PATH"])
    # Icinga's lab CA has basic constraints but no key-usage extension.
    context.verify_flags &= ~ssl.VERIFY_X509_STRICT
    with urllib.request.urlopen(message, context=context, timeout=10) as response:
        return json.load(response)["results"]


def submit(service, state):
    results = request("actions/process-check-result", {
        "type": "Service",
        "filter": f'host.name=="healthy-host" && service.name=="{service}"',
        "exit_status": state,
        "plugin_output": "IssueLight state filter fixture",
    })
    if len(results) != 1 or results[0]["code"] != 200:
        raise RuntimeError(f"Icinga rejected the passive check for {service}")


def verify():
    for service in SERVICES:
        submit(service, 0)
    submit("probe-soft", 2)
    for _ in range(3):
        submit("probe-hard", 2)
    submit("probe-muted", 2)
    for _ in range(20):
        submit("probe-flapping", 0)
        submit("probe-flapping", 2)

    query = urllib.parse.urlencode(
        [("filter", 'match("probe-*", service.name)')]
        + [("attrs", attr) for attr in ("name", "state", "state_type", "enable_notifications", "flapping")]
    )
    states = {result["attrs"]["name"]: result["attrs"] for result in request(f"objects/services?{query}")}
    for service in SERVICES:
        if states[service]["state"] != 2:
            raise RuntimeError(f"{service} did not reach Critical: {states[service]}")
    for service, key, expected in (
        ("probe-soft", "state_type", 0),
        ("probe-hard", "state_type", 1),
        ("probe-muted", "enable_notifications", False),
        ("probe-flapping", "flapping", True),
    ):
        if states[service][key] != expected:
            raise RuntimeError(f"{service} did not reach {key}={expected}: {states[service]}")
    print("Real Icinga soft, hard, muted, and flapping states verified", flush=True)


try:
    verify()
    if len(sys.argv) > 1:
        subprocess.run(sys.argv[1:], check=True, env={**os.environ, "ISSUELIGHT_LIVE_ICINGA_STATE_FILTER": "1"})
finally:
    for name in SERVICES:
        submit(name, 0)
