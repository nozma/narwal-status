"""Fixed Narwal reads and explicit, single-use commands behind the Muse Bridge identity check."""
import json
import math
import os
import re
import signal
import subprocess
import threading
from datetime import datetime
from pathlib import Path

# Resolve the user's installation once, independently of the Bridge's working directory.
BIN = (Path.home() / "Library/Application Support/Narwal Status/bin").resolve()
CLI = str(BIN / "narwal-status")
REMOTE = str(BIN / "narwal-remote")
COMMANDS = {
    "/narwal/v1/live": (CLI, "live"),
    "/narwal/v1/tanks": (CLI, "tanks"),
    "/narwal/v1/status": (CLI, "status"),
    "/narwal/v1/supplies": (CLI, "supplies"),
    "/narwal/v1/reminders": (CLI, "reminders"),
}
PREVIEW = "/narwal/v1/controls"
MOTIONS = {"/narwal/v1/start": "start", "/narwal/v1/stop": "stop", "/narwal/v1/dock": "dock"}
PARTS = {
    "side-brush": ("Anti-tangle side brush", 3, "z10_reminder"),
    "main-brush": ("Zero-tangling floating brush", 5, "reference_only"),
    "mop": ("Silver Ion Mop", 2, "reference_only"),
}
PART_PREVIEWS = {f"/narwal/v1/replacements/{part}/preview": part for part in PARTS}
PART_RESETS = {f"/narwal/v1/replacements/{part}/reset": part for part in PARTS}
KEY = re.compile(r"[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}", re.ASCII | re.I)
MOTION_LOCKS = {name: threading.Lock() for name in MOTIONS.values()}
ACTIVITIES = {None, "idle", "idle_at_dock", "idle_away", "cleaning_task", "cleaning",
              "sweeping", "departing", "self_check", "returning", "paused"}
BLOCKS = {"not_idle_at_dock", "another_task", "robot_error", "do_not_disturb", "check_cleaning_module",
          "check_dust_container", "battery_low_or_unknown", "current_map_id_unavailable",
          "start_blocked", "state_mismatch", "command_rejected", "preflight_failed", "cancelled"}
BUSY = threading.Lock()
# Allow for three bounded REST requests, the MQTT exchange and process startup.
TIMEOUT = 95
MAX_REPLY = 128 * 1024


def _run(command):
    # No shell or terminal. Only a validated, non-secret request UUID can vary.
    timeout = TIMEOUT
    if command[0] == REMOTE and command[1] in ("replace-preview", "replace-reset"):
        timeout = 125 if command[1] == "replace-preview" else 205
    elif command[0] == REMOTE and command[1] != "preview":
        timeout = 310 if command[1] == "dock" else 145
    with subprocess.Popen(
        command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        env={"HOME": os.path.expanduser("~"), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"},
        start_new_session=True,
    ) as proc:
        try:
            output, error = proc.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            # The signed CLI also starts narwal-reader. Terminate the whole private group.
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.communicate()
            raise TimeoutError from None
        return proc.returncode, output, error


def _number(value):
    return value is None or (type(value) in (float, int) and math.isfinite(value) and value >= 0)


def _part(item):
    if not isinstance(item, dict) or item.keys() != {
        "name", "usage_seconds", "total_seconds", "remaining_seconds",
        "remaining_hours", "remaining_percent", "maintenance",
    }:
        return False
    m = item["maintenance"]
    if not isinstance(m, dict) or m.keys() != {
        "kind", "seconds_until_threshold", "threshold_reached", "guidance", "reminder_active",
    }:
        return False
    return (
        all(v is None or isinstance(v, str) for v in (item["name"], m["guidance"]))
        and all(_number(item[k]) for k in item.keys() - {"name", "maintenance"})
        and m["kind"] in (None, "cleaning", "replacement", "guidance")
        and _number(m["seconds_until_threshold"])
        and all(m[k] is None or type(m[k]) is bool for k in ("threshold_reached", "reminder_active"))
    )


def _supplies(result):
    # Match SupplyReport's public JSON. Do not forward raw MQTT fields, unknown
    # labels or a percentage without a compatible installation state.
    bag = result["station_dust_bag"]
    standard = result["detergent"]
    heavy = result["heavy_duty_detergent"]
    floor = result["wood_floor_maintenance_solution"]
    if not isinstance(bag, dict) or bag.keys() != {"status", "health_score"}:
        return False
    for item in (standard, heavy, floor):
        if not isinstance(item, dict) or item.keys() != {"status", "remaining_percent"}:
            return False
    states = (None, "not_installed", "installed_not_empty", "running_low", "empty")
    if (bag["status"] not in (None, "installed", "not_installed", "replacement_suggested", "abnormal")
            or standard["status"] not in states + ("not_in_use",) or standard["remaining_percent"] is not None
            or heavy["status"] not in states
            or floor["status"] is not None or floor["remaining_percent"] is not None):
        return False
    score = bag["health_score"]
    if score is not None and (bag["status"] not in ("installed", "replacement_suggested")
                              or type(score) not in (int, float) or not 0 <= score <= 100):
        return False
    percent = heavy["remaining_percent"]
    if percent is not None:
        ranges = {"installed_not_empty": range(1, 101), "running_low": range(1, 100), "empty": range(1)}
        if type(percent) is not int or percent not in ranges.get(heavy["status"], ()):
            return False
    if all(item["status"] is None for item in (bag, standard, heavy)):
        return result["status"] == "no_data"
    bag_complete = score is not None or bag["status"] in ("not_installed", "abnormal")
    heavy_complete = percent is not None or heavy["status"] == "not_installed"
    complete = bag_complete and standard["status"] is not None and heavy_complete
    return result["status"] == ("ok" if complete else "partial")


# Mirror TankReport. The dirty tank has only one state for full or missing.
TANK_STATES = {
    "clean_water_tank": {1: "normal", 2: "empty", 3: "not_installed", 4: "abnormal"},
    "dirty_water_tank": {1: "normal", 2: "full_or_not_installed", 3: "abnormal"},
}


def _tanks(result):
    known = 0
    for key, labels in TANK_STATES.items():
        tank = result[key]
        if not isinstance(tank, dict) or tank.keys() != {"code", "status"}:
            return False
        code = tank["code"]
        if code is not None and (type(code) is not int or not -(2**31) <= code < 2**31):
            return False
        if tank["status"] != labels.get(code):
            return False
        if tank["status"] is not None:
            known += 1
    return result["status"] == ("no_data", "partial", "ok")[known]


def _reminders(result):
    # Match ReminderReport's two independent code lists. Validate the CLI's
    # names without assigning names to unverified codes or rewriting the lists.
    complete = True
    for category in ("cleaning", "replacement"):
        items = result[category]
        if not isinstance(items, list):
            return False
        for item in items:
            if not isinstance(item, dict) or item.keys() != {"code", "name"}:
                return False
            code = item["code"]
            if type(code) is not int or not -(2**31) <= code < 2**31:
                return False
            expected = "Anti-tangle side brush" if (category, code) == ("replacement", 3) else None
            if item["name"] != expected:
                return False
            if expected is None:
                complete = False
    return result["status"] == ("ok" if complete else "partial")


def _valid(result, operation, exit_code):
    # Fail closed on an unexpected CLI schema, including additional fields.
    if not isinstance(result, dict) or not isinstance(result.get("fetched_at"), str):
        return False
    datetime.strptime(result["fetched_at"], "%Y-%m-%dT%H:%M:%SZ")
    expected = ("ok", "partial") if exit_code == 0 else ("no_data",)
    if result.get("status") not in expected:
        return False
    common = {"fetched_at", "status"}
    if operation == "tanks":
        return result.keys() == common | TANK_STATES.keys() and _tanks(result)
    if operation == "reminders":
        return exit_code == 0 and result.keys() == common | {"cleaning", "replacement"} and _reminders(result)
    if operation == "status":
        return (result.keys() == common | {"parts"} and isinstance(result["parts"], list)
                and all(_part(item) for item in result["parts"]))
    if operation == "supplies":
        fields = {"station_dust_bag", "detergent", "heavy_duty_detergent", "wood_floor_maintenance_solution"}
        return result.keys() == common | fields and _supplies(result)
    if operation != "live":
        return False
    labels = {"charging_status", "station_contact", "task", "idle_status"}
    if result.keys() != common | labels | {"battery_percent", "paused"}:
        return False
    battery = result["battery_percent"]
    return (
        _number(battery) and (battery is None or battery <= 100)
        and (result["paused"] is None or type(result["paused"]) is bool)
        and all(v is None or (isinstance(v, str) and re.fullmatch(r"[a-z_]{1,48}", v))
                for v in (result[key] for key in labels))
    )


def _failure(error):
    # Never relay stderr, command lines, tracebacks or a raw service message.
    try:
        detail = json.loads(error) if len(error) <= 1024 else None
    except (ValueError, RecursionError):
        detail = None
    if isinstance(detail, dict):
        if detail.get("stage") in ("remote", "replacement") and detail.get("error") in (
            "busy", "duplicate_request", "preview_required", "preview_expired", "state_changed"
        ):
            return 409, detail["error"]
        if detail.get("stage") == "keychain" and detail.get("error") in (
            "authorization_required", "setup_required",
        ):
            return 503, detail["error"]
        if detail.get("stage") == "mqtt" and detail.get("error") == "timeout":
            return 504, "narwal_timeout"
    return 503, "narwal_unavailable"


def _remote_status(result, operation, code):
    if not isinstance(result, dict) or result.get("activity") not in ACTIVITIES:
        return None
    if type(result.get("attempted")) is not bool:
        return None
    if result.get("fetched_at") is not None:
        datetime.strptime(result["fetched_at"], "%Y-%m-%dT%H:%M:%SZ")
    common = {"outcome", "activity", "fetched_at", "attempted"}
    if operation == "preview":
        allowed = result.get("allowed")
        if (code == 0 and result.keys() == common | {"allowed"} and result["outcome"] == "preview"
                and not result["attempted"] and result["fetched_at"] and isinstance(allowed, list)
                and all(item in MOTIONS.values() for item in allowed)):
            return 200
        return None
    if result.keys() != common | {"command", "result_code"} or result["command"] != operation:
        return None
    value = result["result_code"]
    if value is not None and (type(value) is not int or not 0 <= value <= 255):
        return None
    if code == 0 and result["outcome"] == "verified" and result["attempted"] and result["fetched_at"]:
        return 200
    if code == 2 and result["outcome"] == "unverified" and result["attempted"]:
        return 202
    if code == 1 and result["outcome"] in BLOCKS:
        return 503 if result["outcome"] == "preflight_failed" else 409
    return None


def _timestamp(value):
    if not isinstance(value, str):
        return False
    return datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ").strftime("%Y-%m-%dT%H:%M:%SZ") == value


def _observation(value, *, before):
    rest = {"usage_seconds", "total_seconds", "reset_button_enabled", "checked_parts", "rest_fetched_at"}
    if not isinstance(value, dict) or value.keys() != rest | {"replacement_code_present", "mqtt_fetched_at"}:
        return False
    if value["rest_fetched_at"] is None:
        if before or any(value[key] is not None for key in rest):
            return False
    elif not (
        _timestamp(value["rest_fetched_at"])
        and all(type(value[k]) is int and value[k] >= minimum
                for k, minimum in (("usage_seconds", 0), ("total_seconds", 1), ("checked_parts", 3)))
        and (value["reset_button_enabled"] is None or type(value["reset_button_enabled"]) is bool)
    ):
        return False
    if value["mqtt_fetched_at"] is None:
        return not before and value["replacement_code_present"] is None
    return _timestamp(value["mqtt_fetched_at"]) and type(value["replacement_code_present"]) is bool


def _replacement_status(value, command, code):
    # Validate the entire public report, including the part in the URL, before forwarding it.
    part = command[2]
    common = {"outcome", "target", "name", "replacement_code", "replacement_code_basis",
              "eligible", "block_reason", "docked_idle", "status_fetched_at", "before", "reset_attempted"}
    if not isinstance(value, dict) or not common <= value.keys():
        return None
    before = value["before"]
    if (value["target"] != part or type(value["replacement_code"]) is not int
            or (value["name"], value["replacement_code"], value["replacement_code_basis"]) != PARTS[part]
            or not _timestamp(value["status_fetched_at"]) or not _observation(before, before=True)
            or any(type(value[k]) is not bool for k in ("eligible", "docked_idle", "reset_attempted"))):
        return None
    reason = value["block_reason"]
    if value["eligible"] != (reason is None):
        return None
    if value["eligible"] and (not value["docked_idle"] or before["reset_button_enabled"] is not True
                              or not before["usage_seconds"]):
        return None
    if reason not in (None, "reset_not_enabled", "already_zero", "not_ready_at_dock", "state_changed"):
        return None
    outcome = value["outcome"]
    if command[1] == "replace-preview":
        if (code != 0 or outcome != "preview" or value["reset_attempted"]
                or value.keys() != common | {"preview_id", "expires_at"}):
            return None
        if value["eligible"]:
            return 200 if (_timestamp(value["expires_at"]) and isinstance(value["preview_id"], str)
                           and KEY.fullmatch(value["preview_id"])) else None
        return 200 if value["preview_id"] is None and value["expires_at"] is None else None
    if not value["reset_attempted"]:
        return 409 if code == 1 and outcome == "blocked" and not value["eligible"] and value.keys() == common else None

    checks = {"counter_reset", "reminder_cleared", "other_counters_changed", "other_reminders_changed"}
    if (value.keys() != common | checks | {"after", "matched_response"} or not value["eligible"]
            or type(value["matched_response"]) is not bool or not _observation(value["after"], before=False)
            or any(value[k] is not None and type(value[k]) is not bool for k in checks)):
        return None
    after = value["after"]
    reset = after["usage_seconds"] == 0 if before["total_seconds"] == after["total_seconds"] else None
    present = after["replacement_code_present"]
    cleared = not present if before["replacement_code_present"] and present is not None else None
    if (value["counter_reset"] is not reset or value["reminder_cleared"] is not cleared
            or (value["other_counters_changed"] is None) != (after["rest_fetched_at"] is None)
            or (value["other_reminders_changed"] is None) != (present is None)):
        return None
    if value["other_counters_changed"] or value["other_reminders_changed"]:
        expected = "other_changes_observed"
    elif reset is None or present is None:
        expected = "readback_incomplete"
    elif value["matched_response"] and reset and not present and before["checked_parts"] == after["checked_parts"]:
        expected = "verified"
    elif cleared is not None and reset != cleared:
        expected = "partially_verified"
    else:
        expected = "unverified"
    if outcome != expected:
        return None
    if expected == "verified":
        return 200 if code == 0 else None
    return 202 if code == 2 else None


def _read(command):
    # Separate locks allow stop while start is waiting for an observation.
    lock = MOTION_LOCKS.get(command[1], BUSY)
    if not lock.acquire(blocking=False):
        return 409, "narwal_busy"
    try:
        code, output, error = _run(command)
        if code not in (0, 2) and not (command[0] == REMOTE and code == 1 and output):
            return _failure(error)
        if len(output) > MAX_REPLY:
            return 502, "invalid_narwal_reply"
        result = json.loads(output)
        if command[0] == REMOTE and command[1] in ("replace-preview", "replace-reset"):
            status = _replacement_status(result, command, code)
        elif command[0] == REMOTE:
            status = _remote_status(result, command[1], code)
        else:
            status = 200 if _valid(result, command[1], code) else None
        if status is None:
            return 502, "invalid_narwal_reply"
        return status, json.dumps(result, allow_nan=False, ensure_ascii=False).encode()
    except TimeoutError:
        return 504, "narwal_timeout"
    except (OSError, subprocess.SubprocessError):
        return 503, "narwal_unavailable"
    except (ValueError, TypeError, OverflowError, RecursionError):
        return 502, "invalid_narwal_reply"
    finally:
        lock.release()


def handle(handler):
    """The host must authenticate and authorize the caller before dispatching here."""
    # BaseHTTPRequestHandler normalizes leading double slashes. Require the literal target.
    if handler.requestline.split()[1] != handler.path:
        return handler.error(404, "unknown_operation")
    if "Origin" in handler.headers or "Sec-Fetch-Site" in handler.headers:
        return handler.error(403, "browser_requests_not_allowed")
    if handler.command == "GET" and handler.path == PREVIEW:
        command = (REMOTE, "preview")
    elif handler.command == "GET" and handler.path in COMMANDS:
        command = COMMANDS[handler.path]
    elif handler.command == "GET" and handler.path in PART_PREVIEWS:
        command = (REMOTE, "replace-preview", PART_PREVIEWS[handler.path])
    elif handler.command == "POST" and (handler.path in MOTIONS or handler.path in PART_RESETS):
        keys = handler.headers.get_all("Idempotency-Key", [])
        if len(keys) != 1 or not KEY.fullmatch(keys[0]):
            return handler.error(400, "invalid_idempotency_key")
        if handler.path in PART_RESETS:
            part = PART_RESETS[handler.path]
            if handler.headers.get_all("X-Narwal-Confirm", []) != ["reset " + part]:
                return handler.error(400, "confirmation_required")
            command = (REMOTE, "replace-reset", part, keys[0].lower())
        else:
            command = (REMOTE, MOTIONS[handler.path], keys[0].lower())
    else:
        return handler.error(404, "unknown_operation")
    if ("Transfer-Encoding" in handler.headers or "Expect" in handler.headers
            or handler.headers.get_all("Content-Length", []) not in ([], ["0"])):
        return handler.error(400, "unexpected_body")
    status, value = _read(command)
    if isinstance(value, bytes):
        return handler.reply(status, value)
    return handler.error(status, value)
