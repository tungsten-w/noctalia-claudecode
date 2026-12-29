#!/usr/bin/env python3
"""Tests for get-tools-usage: python3 claudecode/tests/test-get-tools-usage.py"""
import base64
import datetime as dt
import importlib.machinery
import importlib.util
import json
import os
import pathlib
import sqlite3
import sys
import tempfile
import types
import unittest

sys.dont_write_bytecode = True
SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "get-tools-usage"
TODAY = dt.date(2026, 12, 28)  # a Monday
NOON = "2026-12-28T12:00:00Z"


def load(home):
    """The script as a module, bound to a throwaway HOME and without network."""
    os.environ.update(HOME=str(home), XDG_CACHE_HOME=f"{home}/.cache", XDG_DATA_HOME=f"{home}/.local/share")
    os.environ.pop("CODEX_HOME", None)
    loader = importlib.machinery.SourceFileLoader("tools_usage", str(SCRIPT))
    m = importlib.util.module_from_spec(importlib.util.spec_from_loader("tools_usage", loader))
    loader.exec_module(m)
    m.fetch_limits = lambda login: ([], "", "")
    m.shutil.which = lambda *a, **k: None  # no agy
    return m


def token(claims):
    return "h." + base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=") + ".s"


def login(home, user, plan="plus"):
    home.mkdir(parents=True, exist_ok=True)
    auth = {"chatgpt_user_id": user, "chatgpt_account_id": "ws", "chatgpt_plan_type": plan}
    (home / "auth.json").write_text(json.dumps({"tokens": {
        "id_token": token({"https://api.openai.com/auth": auth}), "access_token": "secret-token", "account_id": "ws"}}))


def session(home, name, *records):
    d = home / "sessions/2026/12/28"
    d.mkdir(parents=True, exist_ok=True)
    (d / name).write_text("".join(json.dumps({"timestamp": t, "type": k, "payload": p}) + "\n" for t, k, p in records))


def varint(n):
    out = b""
    while n > 127:
        out, n = out + bytes([n & 127 | 128]), n >> 7
    return out + bytes([n])


def pb(fields):
    """{number: int or bytes} as a protobuf message."""
    return b"".join(varint(k << 3 | (2 if isinstance(v, bytes) else 0))
                    + (varint(len(v)) + v if isinstance(v, bytes) else varint(v)) for k, v in fields.items())


def usage(rid, inp, cached, out, model="gpt-x", at=NOON):
    return at, "token_usage_record", {"response_id": rid, "model": model, "usage": {
        "input_tokens": inp, "cached_input_tokens": cached, "output_tokens": out}}


class ToolsUsage(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = pathlib.Path(tmp.name)
        self.m = load(self.home)
        self.codex = self.home / ".codex"

    def report(self, prices=None, extra=()):
        here = json.loads(json.dumps(self.m.collect(TODAY)))
        return self.m.report([("local", here), *extra], TODAY, prices or {})

    def test_nothing_installed(self):
        r = self.report()
        self.assertFalse(r["codex"]["found"] or r["opencode"]["found"] or r["antigravity"]["found"])

    def test_codex_tokens_cost_and_fork_dedupe(self):
        login(self.codex, "u1")
        session(self.codex, "a.jsonl", usage("r1", 1000, 800, 50), usage("r2", 10, 0, 5, "mystery"))
        session(self.codex, "b.jsonl", usage("r1", 1000, 800, 50))  # a fork repeats r1
        t = self.report({"gpt-x": [1, 10, 0.1, 1]})["codex"]["total"]
        self.assertEqual(t["today_tokens"], 1065)
        self.assertAlmostEqual(t["today_cost"], 200 + 80 + 500)  # cached input is part of input
        self.assertEqual(t["unpriced_tokens"], 15)
        self.assertEqual(t["daily"][0], 1065)

    def test_codex_old_sessions_use_token_count_once_per_total(self):
        def count(total):
            return NOON, "event_msg", {"type": "token_count", "info": {
                "total_token_usage": {"total_tokens": total}, "last_token_usage": {"input_tokens": 60, "output_tokens": 40}}}
        login(self.codex, "u1")
        session(self.codex, "a.jsonl", (NOON, "session_meta", {"id": "s"}), (NOON, "turn_context", {"model": "gpt-x"}),
                count(100), count(100), count(200))
        self.assertEqual(self.report()["codex"]["total"]["today_tokens"], 200)

    def test_codex_accounts_stay_apart_and_merge_across_machines(self):
        login(self.codex, "u1")
        second = self.home / ".config/codex-accounts/homes/pro2"
        login(second, "u2", "pro")
        session(self.codex, "a.jsonl", usage("r1", 100, 0, 0))
        session(second, "a.jsonl", usage("r2", 7, 0, 0))
        key = self.m.account_key("u1", "ws")
        remote = {"codex": {"accounts": {key: {"plan": "plus", "status": "", "limits": [{"kind": "session", "percent": 5}]}},
                            "rows": [[self.m.collect(TODAY)["codex"]["rows"][0][0], key, "gpt-x", 1, 0, 0, 0, 1, 0]]}}
        a = {x["id"]: x for x in self.report(extra=[("srv", remote), ("broken", None)])["codex"]["accounts"]}
        self.assertEqual(len(a), 2)
        self.assertEqual(a[key]["today_tokens"], 101)
        self.assertEqual(a[key]["login_on"], ["local", "srv"])
        self.assertEqual(a[key]["limits"][0]["percent"], 5)
        self.assertEqual(a[self.m.account_key("u2", "ws")]["today_tokens"], 7)

    def test_codex_falls_back_to_the_last_recorded_limits(self):
        login(self.codex, "u1")
        session(self.codex, "a.jsonl", (NOON, "event_msg", {"type": "token_count", "rate_limits": {
            "primary": {"used_percent": 100, "window_minutes": 300, "resets_at": 1798473665},
            "secondary": {"used_percent": 16, "window_minutes": 10080, "resets_at": 1799060465}}}))
        five, week = self.report()["codex"]["accounts"][0]["limits"]
        self.assertEqual((five["kind"], five["percent"], five["severity"]), ("session", 100, "critical"))
        self.assertEqual((week["kind"], week["resets_at"]), ("weekly_all", "2027-01-04T11:01:05Z"))

    def test_collect_leaks_no_token_nor_account_id(self):
        login(self.codex, "user-abc")
        session(self.codex, "a.jsonl", usage("r1", 1, 0, 0))
        out = json.dumps(self.m.collect(TODAY))
        self.assertNotIn("secret-token", out)
        self.assertNotIn("user-abc", out)

    def test_session_cache_follows_the_file(self):
        login(self.codex, "u1")
        session(self.codex, "a.jsonl", usage("r1", 1, 0, 0))
        self.report()
        session(self.codex, "a.jsonl", usage("r1", 1, 0, 0), usage("r2", 2, 0, 0))
        self.assertEqual(self.report()["codex"]["total"]["today_tokens"], 3)

    def test_opencode_both_schemas(self):
        d = self.home / ".local/share/opencode"
        d.mkdir(parents=True)
        db = sqlite3.connect(d / "opencode.db")
        db.execute("CREATE TABLE session_message (id TEXT, type TEXT, time_created INT, data TEXT)")
        db.execute("CREATE TABLE message (id TEXT, time_created INT, data TEXT)")
        ms = int(self.m.epoch(NOON) * 1000)
        t = {"input": 10, "output": 5, "reasoning": 3, "cache": {"read": 100, "write": 2}}
        new = {"model": {"providerID": "p", "id": "m"}, "tokens": t, "cost": 0.5}
        old = {"role": "assistant", "providerID": "p", "modelID": "m", "tokens": t, "cost": 0.25}
        db.execute("INSERT INTO session_message VALUES ('1','assistant',?,?)", (ms, json.dumps(new)))
        db.execute("INSERT INTO session_message VALUES ('2','user',?,'{}')", (ms,))
        db.execute("INSERT INTO message VALUES ('1',?,?)", (ms, json.dumps(old)))  # migrated: same id
        db.execute("INSERT INTO message VALUES ('0',?,?)", (ms, json.dumps(old)))
        db.commit()
        t = self.report()["opencode"]["total"]
        self.assertEqual((t["today_tokens"], t["today_cost"], t["week_messages"]), (240, 0.75, 2))
        self.assertEqual(t["week_models"], {"p/m": 240})
        self.assertEqual(t["peak_day_tokens"], 240)
        self.assertEqual((t["year_models"], t["year_model_costs"]), ({"p/m": 240}, {"p/m": 0.75}))

    def test_local_models_leave_opencode(self):
        slot = int(self.m.epoch(NOON) // self.m.SLOT)
        rows = [[slot, "", "local/qwen4-35b-a3b", 300, 20, 700, 0, 1, 0], [slot, "", "opencode/x-free", 5, 0, 0, 0, 1, 0]]
        r = self.report(extra=[("srv", {"opencode": {"rows": rows}})])
        self.assertEqual(r["local"]["total"]["year_models"], {"local/qwen4-35b-a3b": 1020})
        self.assertEqual(r["local"]["total"]["machines"], {"srv": 1020})
        self.assertEqual(r["opencode"]["total"]["year_models"], {"opencode/x-free": 5})
        self.assertFalse(self.report()["local"]["found"])

    def test_opencode_free_limit(self):
        d = self.home / ".local/share/opencode"
        d.mkdir(parents=True)
        db = sqlite3.connect(d / "opencode.db")
        db.execute("CREATE TABLE session_message (id TEXT, type TEXT, time_created INT, data TEXT)")
        start = int(self.m.epoch(NOON) * 1000)

        def add(minute, **data):
            db.execute("INSERT INTO session_message VALUES (?,'assistant',?,?)", (str(minute), start + minute * 60000,
                       json.dumps({"model": {"providerID": "opencode", "id": "m-free"}, **data})))
            db.commit()
            return self.report()["opencode"]["total"]["free_limit"]

        self.assertIsNone(add(0, tokens={"output": 5}))
        self.assertIsNone(add(1, error={"type": "provider.rate-limit", "retryAfterMs": 5000}))
        hit = add(2, error={"type": "provider.free-limit", "retryAfterMs": 3600000})
        self.assertEqual(hit, {"hit_at": "2026-12-28T12:02:00Z", "resets_at": "2026-12-28T13:02:00Z",
                               "lifted": False, "machine": "local"})
        self.assertFalse(add(3, error={"type": "aborted"})["lifted"])
        self.assertTrue(add(4, tokens={"output": 5})["lifted"])

    def antigravity(self, *answers):
        """A conversation of (first step, id, input, output, cached, shown model) answers."""
        d = self.home / ".gemini/antigravity-cli/conversations"
        d.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(d / "c.db")
        db.executescript("CREATE TABLE gen_metadata (idx INT, data BLOB); CREATE TABLE steps (idx INT, metadata BLOB)")
        at = pb({1: pb({1: int(self.m.epoch(NOON))})})
        for n, (step, rid, inp, out, cached, shown) in enumerate(answers):
            chat = pb({4: pb({2: inp, 3: out, 5: cached, 9: out, 11: rid}), 19: b"gemini-id", 21: shown})
            db.execute("INSERT INTO gen_metadata VALUES (?,?)", (n, pb({1: chat, 2: varint(step) + varint(step + 1)})))
            db.execute("INSERT INTO steps VALUES (?,?)", (step, at))
        db.execute("INSERT INTO gen_metadata VALUES (99, ?)", (b"\xff\xff",))  # unreadable: skipped
        db.commit()
        db.close()

    def test_antigravity_tokens_and_cost(self):
        self.antigravity((1, b"a", 100, 10, 50, b"Gemini 4 Carbon (High)"), (300, b"b", 5, 1, 0, b""),
                         (400, b"a", 100, 10, 50, b"Gemini 4 Carbon (High)"))  # same answer again
        t = self.report({"gemini-4-carbon": [1, 10, 0.1, 1]})["antigravity"]["total"]
        self.assertEqual(t["year_models"], {"gemini-4-carbon": 160, "gemini-id": 6})
        self.assertAlmostEqual(t["today_cost"], 100 + 100 + 5)
        self.assertEqual((t["unpriced_tokens"], t["week_messages"], t["limits"]), (6, 2, []))

    def test_antigravity_limits(self):
        def bucket(window, left):
            return {"window": window, "remaining_fraction": left, "reset_time": "2099-01-01T00:00:00Z"}
        out = {"command": {"data": {"groups": [{"name": "Gemini Models", "buckets": [bucket("weekly", 0.75)]},
                                               {"name": "Other Models", "buckets": [bucket("5h", 0)]}]}}}
        self.m.shutil.which = lambda *a, **k: "/usr/bin/agy"
        self.m.subprocess = types.SimpleNamespace(DEVNULL=0, SubprocessError=OSError,
                                                  run=lambda *a, **k: types.SimpleNamespace(stdout=json.dumps(out)))
        rows = self.report()["antigravity"]["total"]["limits"]
        self.assertEqual([(r["kind"], r["model"], r["percent"], r["severity"]) for r in rows],
                         [("weekly_all", "", 25, "normal"), ("session", "Other", 100, "critical")])
        # No answer once the 5 minutes are over: the last limits stay.
        self.m.subprocess.run = lambda *a, **k: types.SimpleNamespace(stdout="signed out")
        self.m.time = types.SimpleNamespace(time=lambda: 4e9)
        self.assertEqual(self.m.antigravity_limits(), rows)

    def test_limit_still_on_wins_over_a_lifted_one(self):
        on = {"hit_at": "2099-01-01T00:00:00Z", "resets_at": "2099-01-01T01:00:00Z", "lifted": False}
        lifted = {"hit_at": "2099-01-01T00:30:00Z", "resets_at": "2099-01-01T02:00:00Z", "lifted": True}
        self.assertEqual(self.m.last_limit([lifted, None, on]), on)

    def test_week_spanning_new_year(self):
        login(self.codex, "u1")
        session(self.codex, "a.jsonl", usage("r1", 5, 0, 0, at="2026-12-30T12:00:00Z"))
        friday = dt.date(2027, 1, 1)
        t = self.m.report([("local", self.m.collect(friday))], friday, {})["codex"]["total"]
        self.assertEqual((t["week_tokens"], t["month_tokens"], t["year_tokens"]), (5, 0, 0))


if __name__ == "__main__":
    unittest.main()
