"""Gives fleet its own Traccar user, so fleet never holds the admin login.

A Traccar user reaches only the devices linked to it. Fleet creates, looks up
and deletes devices, reads trip reports and sends setup commands, all of which
a plain user may do for its own devices. Devices created before this user
existed belong to the admin, so each is linked here; devices fleet creates
afterwards are linked to it by Traccar automatically.

TRACCAR_ACCESS_MODE=report prints what would change; enforce changes it.
"""

import base64
import json
import os
import sys
import urllib.error
import urllib.request

BASE_URL = os.environ["TRACCAR_URL"].rstrip("/")
ENFORCE = os.environ.get("TRACCAR_ACCESS_MODE", "report") == "enforce"
ADMIN_EMAIL = os.environ["TRACCAR_ADMIN_EMAIL"]
ADMIN_PASSWORD = os.environ["TRACCAR_ADMIN_PASSWORD"]
FLEET_EMAIL = os.environ.get("FLEET_TRACCAR_EMAIL", "")
FLEET_PASSWORD = os.environ.get("FLEET_TRACCAR_PASSWORD", "")

FLEET_USER_RIGHTS = {
    "administrator": False,
    "readonly": False,
    "deviceReadonly": False,
    "limitCommands": False,
    "disableReports": False,
    "deviceLimit": -1,
    "userLimit": 0,
}


def call(method, path, body=None):
    token = base64.b64encode(f"{ADMIN_EMAIL}:{ADMIN_PASSWORD}".encode()).decode()
    request = urllib.request.Request(
        f"{BASE_URL}{path}",
        method=method,
        data=None if body is None else json.dumps(body).encode(),
        headers={
            "Authorization": f"Basic {token}",
            "Content-Type": "application/json",
            "Accept": "application/json",
        },
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        raw = response.read()
    return json.loads(raw) if raw else None


def change(description, method, path, body=None):
    if not ENFORCE:
        print(f"would: {description}")
        return None
    result = call(method, path, body)
    print(f"done: {description}")
    return result


def ensure_fleet_user():
    existing = next((u for u in call("GET", "/api/users") if u["email"] == FLEET_EMAIL), None)
    wanted = {"name": "fleet-service", "email": FLEET_EMAIL, "password": FLEET_PASSWORD, **FLEET_USER_RIGHTS}
    if existing is None:
        return change(f"create user {FLEET_EMAIL}", "POST", "/api/users", wanted)
    change(f"reset rights and password of {FLEET_EMAIL}", "PUT", f"/api/users/{existing['id']}", {**existing, **wanted})
    return existing


def link_devices(user):
    every = call("GET", "/api/devices?all=true")
    linked = set() if user is None else {d["id"] for d in call("GET", f"/api/devices?userId={user['id']}")}
    for device in every:
        if device["id"] in linked:
            continue
        change(
            f"link device {device['uniqueId']} to {FLEET_EMAIL}",
            "POST",
            "/api/permissions",
            {"userId": None if user is None else user["id"], "deviceId": device["id"]},
        )


def main():
    if not FLEET_EMAIL or not FLEET_PASSWORD or FLEET_EMAIL == ADMIN_EMAIL:
        message = "fleet's Traccar login is missing or is the admin login"
        if ENFORCE:
            sys.exit(message)
        print(f"warning: {message}")
        return
    print(f"== traccar access ({'enforce' if ENFORCE else 'report'})")
    link_devices(ensure_fleet_user())


if __name__ == "__main__":
    try:
        main()
    except urllib.error.HTTPError as error:
        sys.exit(f"traccar refused {error.url}: {error.code}")
