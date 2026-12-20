"""Offline checks. Neither a real login nor a listening socket is used."""
from email.message import Message
import json
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import narwal_api as api

LIVE = {
    "status": "ok", "fetched_at": "2000-01-01T00:00:00Z", "task": "idle",
    "battery_percent": 42, "charging_status": "charging",
    "station_contact": "docked", "idle_status": "in_station", "paused": None,
}
TANKS_PATH = "/narwal/v1/tanks"
TANKS = {
    "status": "ok", "fetched_at": "2000-01-01T00:00:10Z",
    "clean_water_tank": {"code": 2, "status": "empty"},
    "dirty_water_tank": {"code": 1, "status": "normal"},
}
PART = {
    "name": "トレイ", "usage_seconds": 0, "total_seconds": 100,
    "remaining_percent": None, "remaining_hours": None, "remaining_seconds": None,
    "maintenance": {"kind": "cleaning", "guidance": None, "seconds_until_threshold": 100,
                    "threshold_reached": False, "reminder_active": None},
}
STATUS = {"status": "partial", "fetched_at": LIVE["fetched_at"], "parts": [PART]}
SUPPLIES = {
    "status": "ok", "fetched_at": "2000-01-01T00:00:20Z",
    "station_dust_bag": {"status": "installed", "health_score": 76},
    "detergent": {"status": "running_low", "remaining_percent": None},
    "heavy_duty_detergent": {"status": "not_installed", "remaining_percent": None},
    "wood_floor_maintenance_solution": {"status": None, "remaining_percent": None},
}
SUPPLIES_PATH = "/narwal/v1/supplies"
REMINDERS_PATH = "/narwal/v1/reminders"
REMINDERS = {
    "status": "ok", "fetched_at": "2000-01-01T00:00:30Z", "cleaning": [],
    "replacement": [{"code": 3, "name": "Anti-tangle side brush"}],
}
REQUEST_ID = "11111111-aaaa-4bbb-8222-333333333333"
PREVIEW_PATH = "/narwal/v1/replacements/side-brush/preview"
RESET_PATH = "/narwal/v1/replacements/side-brush/reset"
BEFORE = {"checked_parts": 4, "usage_seconds": 3610, "total_seconds": 3600,
          "replacement_code_present": True, "reset_button_enabled": True,
          "rest_fetched_at": LIVE["fetched_at"], "mqtt_fetched_at": LIVE["fetched_at"]}
AFTER = dict(BEFORE, usage_seconds=0, replacement_code_present=False)
BASE = {"target": "side-brush", "name": "Anti-tangle side brush", "replacement_code": 3,
        "replacement_code_basis": "z10_reminder", "docked_idle": True, "status_fetched_at": LIVE["fetched_at"],
        "eligible": True, "block_reason": None, "reset_attempted": False, "before": BEFORE}
PREVIEW = dict(BASE, outcome="preview", preview_id=REQUEST_ID, expires_at="2000-01-01T00:05:00Z")
RESET = dict(BASE, outcome="verified", reset_attempted=True, after=AFTER, matched_response=True,
             counter_reset=True, reminder_cleared=True, other_counters_changed=False, other_reminders_changed=False)
EXECUTE = {"command": "start", "outcome": "verified", "attempted": True, "activity": "sweeping",
           "fetched_at": LIVE["fetched_at"], "result_code": 1}


def cli(value, code=0):
    return code, json.dumps(value).encode(), b""


class RouteTests(unittest.TestCase):
    def request(self, target="/narwal/v1/live", method="GET", headers=(), raw=None):
        fields = Message()
        for key, value in headers:
            fields[key] = value
        return api.handle(SimpleNamespace(
            path=target, command=method, headers=fields,
            requestline=f"{method} {raw or target} HTTP/1.1",
            reply=lambda status, body: (status, json.loads(body)),
            error=lambda status, code: (status, code),
        ))

    def test_only_fixed_commands_keep_nulls_and_zero(self):
        for action, value in (("live", LIVE), ("status", STATUS), ("supplies", SUPPLIES),
                              ("reminders", REMINDERS), ("tanks", TANKS)):
            with patch.object(api, "_run", return_value=cli(value)) as run:
                self.assertEqual(self.request("/narwal/v1/" + action), (200, value))
                run.assert_called_once_with((api.CLI, action))

    def test_commands_resolve_from_user_installation(self):
        expected = (Path.home() / "Library/Application Support/Narwal Status/bin").resolve()
        self.assertEqual(Path(api.CLI), expected / "narwal-status")
        self.assertEqual(Path(api.REMOTE), expected / "narwal-remote")

    def test_tank_codes_keep_their_independent_meanings(self):
        for clean_code, clean_label, dirty_code, dirty_label in [
            (2, "empty", 2, "full_or_not_installed"),
            (3, "not_installed", 3, "abnormal"),
            (4, "abnormal", 2, "full_or_not_installed"),
        ]:
            value = dict(TANKS, clean_water_tank={"code": clean_code, "status": clean_label},
                         dirty_water_tank={"code": dirty_code, "status": dirty_label})
            with patch.object(api, "_run", return_value=cli(value)) as run:
                self.assertEqual(self.request(TANKS_PATH), (200, value))
                run.assert_called_once_with((api.CLI, "tanks"))

    def test_unknown_and_missing_tank_codes_and_no_data(self):
        for code in (None, 0, 4, 258, -(2**31), 2**31 - 1):
            partial = dict(TANKS, status="partial", dirty_water_tank={"code": code, "status": None})
            empty = dict(partial, status="no_data", clean_water_tank={"code": None, "status": None})
            for value, exit_code, wrong_exit in [(partial, 0, 2), (empty, 2, 0)]:
                with patch.object(api, "_run", return_value=cli(value, exit_code)):
                    self.assertEqual(self.request(TANKS_PATH), (200, value))
                with patch.object(api, "_run", return_value=cli(value, wrong_exit)):
                    self.assertEqual(self.request(TANKS_PATH), (502, "invalid_narwal_reply"))

    def test_tanks_reject_guessed_states_and_extra_data(self):
        invalid = [LIVE, STATUS, SUPPLIES, REMINDERS, dict(TANKS, token="hidden"), dict(TANKS, status="partial"),
                   dict(TANKS, clean_water_tank=None), {k: v for k, v in TANKS.items() if k != "dirty_water_tank"},
                   dict(TANKS, clean_water_tank={"code": 2, "status": "full_or_not_installed"})]
        for dirty in [
            {"code": 2, "status": "full"}, {"code": 2, "status": "not_installed"},
            {"code": 2, "status": "empty"}, {"code": 1, "status": "normal", "token": "hidden"},
            {"code": True, "status": "normal"}, {"code": 1.0, "status": "normal"},
            {"code": 0, "status": "normal"}, {"status": "normal"}, {"code": 2}, [],
        ]:
            invalid.append(dict(TANKS, dirty_water_tank=dirty))
        for code in (2**31, -(2**31) - 1, "2", False):
            invalid.append(dict(TANKS, status="partial", dirty_water_tank={"code": code, "status": None}))
        for value in invalid:
            with self.subTest(value=value), patch.object(api, "_run", return_value=cli(value)):
                self.assertEqual(self.request(TANKS_PATH), (502, "invalid_narwal_reply"))
        with patch.object(api, "_run", return_value=cli(TANKS)):
            for other in ("/narwal/v1/live", "/narwal/v1/status", SUPPLIES_PATH, REMINDERS_PATH):
                self.assertEqual(self.request(other), (502, "invalid_narwal_reply"))

    def test_supply_states_preserve_score_and_explicit_empty_or_missing_values(self):
        for bag, score in (("replacement_suggested", 63.5), ("installed", 0), ("not_installed", None),
                           ("abnormal", None), (None, None), ("installed", None)):
            for state, percent in (("installed_not_empty", 100), ("running_low", 9), ("empty", 0),
                                   ("empty", None), ("not_installed", None), (None, None)):
                complete = (bag is not None and (bag != "installed" or score is not None)
                            and (percent is not None or state == "not_installed"))
                value = dict(SUPPLIES, status="ok" if complete else "partial",
                             station_dust_bag={"status": bag, "health_score": score},
                             detergent={"status": "not_in_use", "remaining_percent": None},
                             heavy_duty_detergent={"status": state, "remaining_percent": percent})
                with self.subTest(bag=bag, state=state, percent=percent), patch.object(api, "_run", return_value=cli(value)):
                    self.assertEqual(self.request(SUPPLIES_PATH), (200, value))
        empty = dict(SUPPLIES, status="no_data", station_dust_bag={"status": None, "health_score": None},
                     detergent=SUPPLIES["wood_floor_maintenance_solution"],
                     heavy_duty_detergent=SUPPLIES["wood_floor_maintenance_solution"])
        with patch.object(api, "_run", return_value=cli(empty, 2)):
            self.assertEqual(self.request(SUPPLIES_PATH), (200, empty))

    def test_supplies_reject_inconsistent_values_and_extra_data(self):
        invalid = [LIVE, STATUS, dict(SUPPLIES, token="hidden"), dict(SUPPLIES, detergent=None),
                   dict(SUPPLIES, station_dust_bag={"status": "installed"}), dict(SUPPLIES, status="partial")]
        for field, changes in [
            ("station_dust_bag", {"status": "not_installed"}), ("station_dust_bag", {"health_score": False}),
            ("station_dust_bag", {"health_score": float("nan")}), ("station_dust_bag", {"health_score": 101}),
            ("detergent", {"remaining_percent": 100}), ("detergent", {"status": "unknown"}),
            ("detergent", {"token": "hidden"}), ("heavy_duty_detergent", {"remaining_percent": 100}),
            ("heavy_duty_detergent", {"status": "not_in_use"}),
            ("heavy_duty_detergent", {"status": "running_low", "remaining_percent": 100}),
            ("heavy_duty_detergent", {"status": "empty", "remaining_percent": False}),
            ("heavy_duty_detergent", {"status": "installed_not_empty", "remaining_percent": -1}),
            ("wood_floor_maintenance_solution", {"remaining_percent": 100}),
            ("wood_floor_maintenance_solution", {"status": "installed"}),
        ]:
            invalid.append({**SUPPLIES, field: {**SUPPLIES[field], **changes}})
        for value in invalid:
            with self.subTest(value=value), patch.object(api, "_run", return_value=cli(value)):
                self.assertEqual(self.request(SUPPLIES_PATH), (502, "invalid_narwal_reply"))
        for target in ("/narwal/v1/live", "/narwal/v1/status"):
            with patch.object(api, "_run", return_value=cli(SUPPLIES)):
                self.assertEqual(self.request(target), (502, "invalid_narwal_reply"))

    def test_reminder_lists_preserve_unknown_codes_order_and_duplicates(self):
        cleaning = [{"code": value, "name": None} for value in (3, 0, 3, -1, -(2**31), 2**31 - 1)]
        replacement = [*REMINDERS["replacement"], {"code": 259, "name": None}]
        for value in (dict(REMINDERS, replacement=[]),
                      dict(REMINDERS, status="partial", cleaning=cleaning, replacement=[]),
                      dict(REMINDERS, status="partial", cleaning=cleaning, replacement=replacement)):
            with patch.object(api, "_run", return_value=cli(value)) as run:
                self.assertEqual(self.request(REMINDERS_PATH), (200, value))
                run.assert_called_once_with((api.CLI, "reminders"))

    def test_reminders_reject_unverified_names_wrong_categories_and_bad_shapes(self):
        invalid = [LIVE, STATUS, SUPPLIES, dict(REMINDERS, token="hidden"), dict(REMINDERS, replacement=None),
                   dict(REMINDERS, cleaning=REMINDERS["replacement"]), dict(REMINDERS, status="partial"),
                   dict(REMINDERS, cleaning=[{"code": 1, "name": None}]),
                   {k: v for k, v in REMINDERS.items() if k != "cleaning"}]
        bad_items = [None, 3, {}, {"code": 1}, {"code": 3, "name": "other"},
                     {"code": 3, "name": None}, {"code": 2, "name": "Anti-tangle side brush"},
                     {"code": 42, "name": None, "token": "hidden"}]
        bad_items += [{"code": n, "name": None} for n in (True, 3.0, "3", None, 2**31, -(2**31) - 1)]
        invalid.extend(dict(REMINDERS, status="partial", replacement=[item]) for item in bad_items)
        for value in invalid:
            with self.subTest(value=value), patch.object(api, "_run", return_value=cli(value)):
                self.assertEqual(self.request(REMINDERS_PATH), (502, "invalid_narwal_reply"))
        with patch.object(api, "_run", return_value=cli(dict(REMINDERS, status="no_data", replacement=[]), 2)):
            self.assertEqual(self.request(REMINDERS_PATH), (502, "invalid_narwal_reply"))
        with patch.object(api, "_run", return_value=cli(REMINDERS)):
            for other in ("/narwal/v1/status", "/narwal/v1/live", SUPPLIES_PATH):
                self.assertEqual(self.request(other), (502, "invalid_narwal_reply"))

    def test_reminder_errors_are_never_reported_as_empty_lists(self):
        for detail, expected in [
            ({"stage": "reminders", "error": "missing_info"}, (503, "narwal_unavailable")),
            ({"stage": "keychain", "error": "authorization_required"}, (503, "authorization_required")),
            ({"stage": "mqtt", "error": "timeout"}, (504, "narwal_timeout")),
        ]:
            with patch.object(api, "_run", return_value=(1, b"private", json.dumps(detail).encode())) as run:
                self.assertEqual(self.request(REMINDERS_PATH), expected)
                run.assert_called_once_with((api.CLI, "reminders"))

    def test_supplies_reminders_and_tanks_are_only_bodyless_gets(self):
        with patch.object(api, "_run") as run:
            for path in (SUPPLIES_PATH, REMINDERS_PATH, TANKS_PATH):
                for suffix in ("?mode=reset", "/", "%20--app-login", "/reset"):
                    self.assertEqual(self.request(path + suffix)[0], 404)
                for method in ("POST", "PUT", "DELETE", "HEAD"):
                    self.assertEqual(self.request(path, method, [("Idempotency-Key", REQUEST_ID)])[0], 404)
                self.assertEqual(self.request(path, headers=[("Content-Length", "1")])[0], 400)
                self.assertEqual(self.request(path, headers=[("Origin", "x")])[0], 403)
                with api.BUSY:
                    self.assertEqual(self.request(path), (409, "narwal_busy"))
            run.assert_not_called()

    def test_preview_and_post_are_distinct(self):
        preview = {"outcome": "preview", "allowed": ["start"], "attempted": False,
                   "fetched_at": LIVE["fetched_at"], "activity": "idle_at_dock"}
        with patch.object(api, "_run", return_value=cli(preview)) as run:
            self.assertEqual(self.request("/narwal/v1/controls"), (200, preview))
            run.assert_called_once_with((api.REMOTE, "preview"))
        for name in ("start", "stop", "dock"):
            value = dict(EXECUTE, command=name)
            with patch.object(api, "_run", return_value=cli(value)) as run:
                url = "/narwal/v1/" + name
                self.assertEqual(self.request(url)[0], 404)
                headers = [("Idempotency-Key", REQUEST_ID.upper()), ("Content-Length", "0")]
                self.assertEqual(self.request(url, "POST", headers), (200, value))
                run.assert_called_once_with((api.REMOTE, name, REQUEST_ID))

    def test_three_part_previews_and_confirmed_resets_are_separate(self):
        for part, (name, number, basis) in api.PARTS.items():
            path = "/narwal/v1/replacements/" + part
            preview = dict(PREVIEW, target=part, name=name, replacement_code=number, replacement_code_basis=basis)
            with patch.object(api, "_run", return_value=cli(preview)) as run:
                self.assertEqual(self.request(path + "/preview"), (200, preview))
                run.assert_called_once_with((api.REMOTE, "replace-preview", part))
            reset = dict(RESET, target=part, name=name, replacement_code=number, replacement_code_basis=basis)
            headers = [("Idempotency-Key", REQUEST_ID.upper()), ("X-Narwal-Confirm", "reset " + part)]
            with patch.object(api, "_run", return_value=cli(reset)) as run:
                self.assertEqual(self.request(path + "/reset", "POST", headers), (200, reset))
                run.assert_called_once_with((api.REMOTE, "replace-reset", part, REQUEST_ID))

    def test_reset_route_needs_exact_part_confirmation_request_id_and_no_body(self):
        key = ("Idempotency-Key", REQUEST_ID)
        yes = ("X-Narwal-Confirm", "reset side-brush")
        with patch.object(api, "_run") as run:
            for headers in [[], [key], [yes], [yes, yes, key], [yes, key, key], [key, ("X-Narwal-Confirm", "reset mop")],
                            [yes, ("Idempotency-Key", "xyz")], [key, yes, ("Content-Length", "1")],
                            [key, yes, ("Transfer-Encoding", "chunked")]]:
                self.assertEqual(self.request(RESET_PATH, "POST", headers)[0], 400)
            for method, path in [("GET", RESET_PATH), ("POST", PREVIEW_PATH), ("POST", RESET_PATH + "?force"),
                                 ("GET", PREVIEW_PATH + "/"), ("POST", RESET_PATH.replace("side-brush", "all")),
                                 ("GET", PREVIEW_PATH.replace("side-brush", "3")), ("GET", PREVIEW_PATH + "?reset=1")]:
                self.assertEqual(self.request(path, method, [yes, key])[0], 404)
            self.assertEqual(self.request(RESET_PATH, "POST", [key, yes, ("Origin", "browser")])[0], 403)
            run.assert_not_called()

    def test_preview_never_reports_write_or_exposes_unexpected_fields(self):
        blocked = dict(PREVIEW, eligible=False, block_reason="not_ready_at_dock", docked_idle=False,
                       preview_id=None, expires_at=None)
        with patch.object(api, "_run", return_value=cli(blocked)):
            self.assertEqual(self.request(PREVIEW_PATH), (200, blocked))
        for bad in [RESET, dict(PREVIEW, reset_attempted=True), dict(PREVIEW, preview_id="invalid"),
                    dict(PREVIEW, target="mop"), dict(PREVIEW, replacement_code=5),
                    dict(PREVIEW, replacement_code_basis="reference_only"), dict(PREVIEW, extra="secret"),
                    dict(PREVIEW, before=dict(BEFORE, extra="secret")), dict(PREVIEW, before=dict(BEFORE, usage_seconds=False)),
                    dict(PREVIEW, before=dict(BEFORE, replacement_code_present=None)),
                    dict(PREVIEW, docked_idle=False), dict(blocked, preview_id=REQUEST_ID)]:
            with patch.object(api, "_run", return_value=cli(bad)):
                self.assertEqual(self.request(PREVIEW_PATH), (502, "invalid_narwal_reply"))

    def test_reset_readback_failures_are_not_success_or_retried(self):
        headers = [("Idempotency-Key", REQUEST_ID), ("X-Narwal-Confirm", "reset side-brush")]
        incomplete = dict(RESET, outcome="readback_incomplete", reminder_cleared=None, other_reminders_changed=None,
                          after=dict(AFTER, replacement_code_present=None, mqtt_fetched_at=None))
        for value, code, status in [
            (dict(BASE, outcome="blocked", eligible=False, block_reason="state_changed"), 1, 409),
            (dict(RESET, outcome="unverified", matched_response=False), 2, 202),
            (dict(RESET, outcome="other_changes_observed", other_counters_changed=True), 2, 202),
            (dict(RESET, outcome="partially_verified", reminder_cleared=False,
                  after=dict(AFTER, replacement_code_present=True)), 2, 202),
            (incomplete, 2, 202),
            (dict(RESET, before=dict(BEFORE, replacement_code_present=False), reminder_cleared=None), 0, 200),
            (dict(RESET, matched_response=False), 0, 502), (dict(RESET, counter_reset=False), 0, 502),
            (dict(RESET, other_reminders_changed=True), 0, 502), (dict(RESET, after=BEFORE), 0, 502),
            (dict(RESET, after=dict(AFTER, device_id="secret")), 0, 502), (PREVIEW, 0, 502),
        ]:
            with patch.object(api, "_run", return_value=cli(value, code)) as run:
                self.assertEqual(self.request(RESET_PATH, "POST", headers)[0], status)
                run.assert_called_once()
        for reason in ["preview_expired", "preview_required", "duplicate_request"]:
            err = json.dumps({"stage": "remote", "error": reason}).encode()
            with patch.object(api, "_run", return_value=(1, b"", err)) as run:
                self.assertEqual(self.request(RESET_PATH, "POST", headers), (409, reason))
                run.assert_called_once()

    def test_command_must_be_explicit_bodyless_and_unique(self):
        good = ("Idempotency-Key", REQUEST_ID)
        with patch.object(api, "_run") as run:
            for headers in [[], [good, good], [("Idempotency-Key", "arbitrary")],
                            [good, ("Transfer-Encoding", "chunked")], [good, ("Content-Length", "1")]]:
                self.assertEqual(self.request("/narwal/v1/start", "POST", headers)[0], 400)
            for path in ["start?q=1", "stop/", "dock%20", "authorize", "reset", "test-cycle", "resume",
                         "pause", "controls", "live", "status", "check-access"]:
                self.assertEqual(self.request("/narwal/v1/" + path, "POST", [good])[0], 404)
            run.assert_not_called()

    def test_unconfirmed_conflict_and_failure_are_not_success(self):
        headers = [("Idempotency-Key", REQUEST_ID)]
        for value, code, expected in [
            (dict(EXECUTE, outcome="unverified"), 2, 202),
            (dict(EXECUTE, outcome="state_mismatch", attempted=False, result_code=None), 1, 409),
            (dict(EXECUTE, command="dock"), 0, 502), (dict(EXECUTE, token="hidden"), 0, 502),
            (dict(EXECUTE, attempted=False), 0, 502), (dict(EXECUTE, outcome="unverified"), 0, 502),
        ]:
            with patch.object(api, "_run", return_value=cli(value, code)):
                self.assertEqual(self.request("/narwal/v1/start", "POST", headers)[0], expected)
        with patch.object(api, "_run", return_value=(1, b"", b'{"stage":"remote","error":"duplicate_request"}')):
            self.assertEqual(self.request("/narwal/v1/start", "POST", headers), (409, "duplicate_request"))

    def test_no_data_has_a_structured_response(self):
        empty = {**STATUS, "status": "no_data", "parts": []}
        with patch.object(api, "_run", return_value=cli(empty, 2)):
            self.assertEqual(self.request("/narwal/v1/status"), (200, empty))

    def test_arguments_methods_bodies_and_extra_paths_rejected_before_running(self):
        with patch.object(api, "_run") as run:
            for suffix in ("setup", "authorize", "reset", "live/", "live?x=y", "live%20status", "status?"):
                self.assertEqual(self.request("/narwal/v1/" + suffix)[0], 404)
            self.assertEqual(self.request(raw="//narwal/v1/live")[0], 404)
            for method in ("POST", "PATCH", "DELETE"):
                self.assertEqual(self.request(method=method)[0], 404)
            for headers in [
                [("Content-Length", "1")], [("Content-Length", "0")] * 2,
                [("Transfer-Encoding", "chunked")], [("Expect", "100-continue")],
            ]:
                self.assertEqual(self.request(headers=headers)[0], 400)
            run.assert_not_called()

    def test_no_secret_output_or_error_reflection(self):
        secret = "sensitive-placeholder"
        for value in [{**LIVE, "token": secret}, {**LIVE, "battery_percent": True},
                      {**LIVE, "task": {"token": secret}}, {**LIVE, "battery_percent": float("nan")}]:
            with patch.object(api, "_run", return_value=cli(value)):
                self.assertEqual(self.request(), (502, "invalid_narwal_reply"))
        parts = [{**PART, "maintenance": {**PART["maintenance"], "extra": secret}}]
        with patch.object(api, "_run", return_value=cli({**STATUS, "parts": parts})):
            self.assertEqual(self.request("/narwal/v1/status"), (502, "invalid_narwal_reply"))
        for err, expected in [
            (secret.encode(), (503, "narwal_unavailable")),
            (b'{"stage":"keychain","error":"authorization_required"}', (503, "authorization_required")),
            (b'{"stage":"mqtt","error":"timeout"}', (504, "narwal_timeout")),
        ]:
            with patch.object(api, "_run", return_value=(1, secret.encode(), err)):
                self.assertEqual(self.request(), expected)

    def test_busy_and_timeout_release_lock(self):
        with api.BUSY, patch.object(api, "_run") as run:
            self.assertEqual(self.request(), (409, "narwal_busy"))
            run.assert_not_called()
        for failure, status in ((TimeoutError, 504), (PermissionError, 503)):
            with patch.object(api, "_run", side_effect=failure):
                self.assertEqual(self.request()[0], status)
            self.assertFalse(api.BUSY.locked())

    def test_timeout_stops_the_reader_group_without_forwarding_headers(self):
        with patch.object(api.subprocess, "Popen") as popen, patch.object(api.os, "killpg") as kill:
            proc = popen.return_value.__enter__.return_value
            proc.pid = 12345
            proc.communicate.side_effect = [
                api.subprocess.TimeoutExpired("mock", api.TIMEOUT), (b"", b""),
            ]
            result = self.request(headers=[("X-Client", "fixture")])
            self.assertEqual(result, (504, "narwal_timeout"))
            self.assertEqual(popen.call_args.args, ((api.CLI, "live"),))
            opts = popen.call_args.kwargs
            self.assertTrue(opts["start_new_session"])
            self.assertEqual(opts["stdin"], api.subprocess.DEVNULL)
            self.assertNotIn("fixture", opts["env"].values())
            self.assertFalse(opts.get("shell", False))
            kill.assert_called_once_with(12345, api.signal.SIGKILL)

    def test_browser_headers_never_reach_cli_on_any_route(self):
        with patch.object(api, "_run") as run:
            for method, paths in (
                ("GET", [*api.COMMANDS, *api.PART_PREVIEWS, api.PREVIEW]),
                ("POST", [*api.MOTIONS, *api.PART_RESETS]),
            ):
                for path in paths:
                    for field in ("Origin", "Sec-Fetch-Site"):
                        with self.subTest(path=path, field=field):
                            result = self.request(path, method, [(field, "fixture")])
                            self.assertEqual(result, (403, "browser_requests_not_allowed"))
            run.assert_not_called()

    def test_host_specific_routes_cannot_be_forwarded(self):
        with patch.object(api, "_run") as run:
            for path in ("/example/v1/state", "/narwal/v1/other", "/narwal/v1/../example"):
                self.assertEqual(self.request(path), (404, "unknown_operation"))
            run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
