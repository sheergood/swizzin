#!/usr/bin/env python3
# Tests for scripts/panel-f2b-collect (no root needed), with a fake fail2ban-client and a fake fail2ban database:
#   - "failing now" (which addresses are failing but not banned)
#   - active: every banned address with its start and end (null for a permanent ban), newest first, from
#     `banip --with-time`, else from the banned list joined with fail2ban's database
#   - jail_config: bantime/findtime/maxretry/ignoreip from the server, backend/filter from the configuration
#   - the all-time ledger: first run copies everything fail2ban has, later runs add only new bans, never twice,
#     and bans fail2ban has purged stay; file 0640, journal_mode=DELETE
#   - every field the panel already used is still there
import importlib.machinery
import importlib.util
import json
import os
import shutil
import sqlite3
import stat
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("f2b", os.path.join(HERE, "..", "..", "scripts", "panel-f2b-collect"))
spec = importlib.util.spec_from_loader("f2b", loader)
f2b = importlib.util.module_from_spec(spec)
loader.exec_module(f2b)


def line(ago, jail, ip, kind="Found"):
    t = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(time.time() - ago))
    if kind == "Found":
        return "{},100 fail2ban.filter         [747]: INFO    [{}] Found {} - {}".format(t, jail, ip, t)
    return "{},100 fail2ban.actions        [747]: NOTICE  [{}] {} {}".format(t, jail, kind, ip)


class Failing(unittest.TestCase):
    def run_on(self, lines, jails, banned=None):
        with tempfile.NamedTemporaryFile("w", delete=False) as f:
            f.write("\n".join(lines) + "\n")
        try:
            return f2b.failing(f.name, jails, banned or {}, int(time.time()))
        finally:
            os.unlink(f.name)

    def test_counts_within_findtime_and_after_last_ban(self):
        out = self.run_on([
            line(1200, "sshd", "198.51.100.1"),                       # older than findtime
            line(180, "sshd", "198.51.100.2"), line(120, "sshd", "198.51.100.2"),
            line(150, "swizzin-panel", "203.0.113.5"), line(60, "swizzin-panel", "203.0.113.5", "Ban"),
            line(30, "swizzin-scan", "203.0.113.9"),                  # banned right now
            line(20, "other-jail", "192.0.2.1"),                      # jail without failures
        ], {"sshd": (600, 5), "swizzin-panel": (600, 8), "swizzin-scan": (3600, 2)}, {"swizzin-scan": {"203.0.113.9"}})
        self.assertEqual([(x["ip"], x["jail"], x["count"], x["maxretry"]) for x in out], [("198.51.100.2", "sshd", 2, 5)])

    def test_failures_after_a_ban_count_again(self):
        out = self.run_on([line(300, "sshd", "198.51.100.3"), line(200, "sshd", "198.51.100.3", "Ban"),
                           line(100, "sshd", "198.51.100.3", "Unban"), line(50, "sshd", "198.51.100.3")],
                          {"sshd": (600, 5)})
        self.assertEqual([(x["ip"], x["count"]) for x in out], [("198.51.100.3", 1)])

    def test_missing_log_is_empty(self):
        self.assertEqual(f2b.failing("/nonexistent/fail2ban.log", {"sshd": (600, 5)}, {}, int(time.time())), [])


FAKE_CLIENT = r"""#!/usr/bin/env python3
# fake fail2ban-client: answers from the JSON state in $FAKE_F2B_STATE like the real one prints
import json, os, sys, time
st = json.load(open(os.environ["FAKE_F2B_STATE"]))
a = sys.argv[1:]
with open(st["calls"], "a") as f:
    f.write(" ".join(a) + "\n")
jails = st["jails"]
def t2s(t):
    return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(t))
if a == ["status"]:
    print("Status\n|- Number of jail:\t{}\n`- Jail list:\t{}".format(len(jails), ", ".join(jails)))
elif a == ["-d"]:
    for n, j in jails.items():
        print("['add', '{}', '{}']".format(n, j["backend"]))
        print("['set', '{}', 'maxretry', {}]".format(n, j["maxretry"]))
elif a == ["get", "logtarget"]:
    print("Current logging target is:\n`- " + st.get("logtarget", "/nonexistent/fail2ban.log"))
elif len(a) == 2 and a[0] == "status" and a[1] in jails:
    j = jails[a[1]]
    print("Status for the jail: {}\n|- Filter\n|  |- Currently failed:\t{}\n|  |- Total failed:\t{}\n"
          "|  `- File list:\t/var/log/x.log\n`- Actions\n   |- Currently banned:\t{}\n   |- Total banned:\t{}\n"
          "   `- Banned IP list:\t{}".format(a[1], j.get("failed", 0), 10, len(j["banned"]), 20, " ".join(j["banned"])))
elif len(a) >= 3 and a[0] == "get" and a[1] in jails:
    j = jails[a[1]]
    if a[2:] == ["banip", "--with-time"]:
        if st.get("no_with_time"):
            sys.stderr.write("ERROR  NOK: ('Invalid command',)\n")
            sys.exit(255)
        print("\n".join("{} \t{} + {} = {}".format(ip, t2s(t), bt, "9999-12-31 23:59:59" if bt < 0 else t2s(t + bt))
                        for ip, t, bt in j["with_time"]))
    elif a[2] in ("bantime", "findtime", "maxretry"):
        print(j[a[2]])
    elif a[2] == "ignoreip":
        if j["ignoreip"]:
            print("These IP addresses/networks are ignored:\n" + "\n".join(
                ("`- " if i == len(j["ignoreip"]) - 1 else "|- ") + x for i, x in enumerate(j["ignoreip"])))
        else:
            print("No IP address/network is ignored")
    else:
        sys.exit(255)
else:
    sys.exit(255)
"""

F2B_SCHEMA = """
CREATE TABLE jails(name TEXT NOT NULL UNIQUE, enabled INTEGER NOT NULL DEFAULT 1);
CREATE TABLE bans(jail TEXT NOT NULL, ip TEXT, timeofban INTEGER NOT NULL, bantime INTEGER NOT NULL,
                  bancount INTEGER NOT NULL default 1, data JSON);
CREATE INDEX bans_jail_timeofban_ip ON bans(jail, timeofban);
CREATE TABLE bips(ip TEXT NOT NULL, jail TEXT NOT NULL, timeofban INTEGER NOT NULL, bantime INTEGER NOT NULL,
                  bancount INTEGER NOT NULL default 1, data JSON, PRIMARY KEY(ip, jail));
"""


class Collector(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="swz-f2b.")
        self.now = int(time.time())
        n = self.now
        self.state_path = os.path.join(self.d, "state.json")
        self.calls = os.path.join(self.d, "calls")
        self.state = {"calls": self.calls, "jails": {
            "sshd": {"banned": ["198.51.100.1", "2001:db8::5"], "failed": 1, "backend": "systemd",
                     "with_time": [["198.51.100.1", n - 100, 600], ["2001:db8::5", n - 50, -1]],
                     "bantime": 600, "findtime": 600, "maxretry": 5, "ignoreip": ["127.0.0.1/8", "::1", "10.0.0.0/8"]},
            "swizzin-scan": {"banned": ["203.0.113.9"], "backend": "auto",
                             "with_time": [["203.0.113.9", n - 10, 86400]],
                             "bantime": 86400, "findtime": 3600, "maxretry": 2, "ignoreip": []}}}
        self.save()
        cli = os.path.join(self.d, "fail2ban-client")
        with open(cli, "w") as f:
            f.write(FAKE_CLIENT)
        os.chmod(cli, 0o755)
        self.db = os.path.join(self.d, "fail2ban.sqlite3")
        con = sqlite3.connect(self.db)
        con.executescript(F2B_SCHEMA)
        con.executemany("INSERT INTO bans VALUES (?, ?, ?, ?, 1, ?)", [
            ("sshd", "198.51.100.1", n - 100, 600, json.dumps({"failures": 5, "matches": []})),
            ("sshd", "2001:db8::5", n - 50, -1, json.dumps({"failures": 7})),
            ("swizzin-scan", "203.0.113.9", n - 10, 86400, None),
            ("sshd", "192.0.2.20", n - 10 * 86400, 600, json.dumps({"failures": 6})),   # old, fail2ban keeps 8 days...
            ("sshd", "192.0.2.21", n - 6 * 86400, 600, json.dumps({"matches": []})),
        ])
        # a permanent ban fail2ban purged from `bans` long ago but still holds in `bips`
        con.execute("INSERT INTO bips VALUES ('192.0.2.7', 'sshd', ?, -1, 3, NULL)", (n - 40 * 86400,))
        con.execute("INSERT INTO bips VALUES ('198.51.100.1', 'sshd', ?, 600, 1, NULL)", (n - 100,))
        con.commit()
        con.close()
        os.environ["SWZ_F2B_CLIENT"] = cli
        os.environ["FAKE_F2B_STATE"] = self.state_path
        f2b.CLIENT, f2b.DB, f2b._direct = cli, self.db, False
        f2b.OUT = os.path.join(self.d, "fail2ban.json")
        f2b.LEDGER = os.path.join(self.d, "f2b-ledger.sqlite3")
        f2b.CONF = os.path.join(self.d, "no-such-conf")

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def save(self):
        with open(self.state_path, "w") as f:
            json.dump(self.state, f)

    def run_collector(self):
        f2b.main()
        with open(f2b.OUT) as f:
            return json.load(f)

    def ledger(self, cols="ip, jail, t, bantime, failures"):
        con = sqlite3.connect("file:{}?mode=ro".format(f2b.LEDGER), uri=True)
        try:
            return con.execute("SELECT {} FROM bans ORDER BY t, ip".format(cols)).fetchall()
        finally:
            con.close()

    def test_existing_fields_kept(self):
        out = self.run_collector()
        for k in ("updated", "running", "jails", "recent", "bans_24h", "bans_7d", "banned_now", "ips_7d"):
            self.assertIn(k, out)
        self.assertTrue(out["running"])
        self.assertEqual([j["name"] for j in out["jails"]], ["sshd", "swizzin-scan"])
        self.assertEqual(out["banned_now"], 3)
        self.assertEqual(out["bans_24h"], 3)
        self.assertEqual(out["recent"][0]["ip"], "203.0.113.9")
        self.assertTrue(out["recent"][0]["active"])
        self.assertNotIn("db_error", out)

    def test_active_from_banip_with_time(self):
        n = self.now
        out = self.run_collector()
        self.assertEqual(out["active"], [
            {"ip": "203.0.113.9", "jail": "swizzin-scan", "start": n - 10, "end": n - 10 + 86400},
            {"ip": "2001:db8::5", "jail": "sshd", "start": n - 50, "end": None},             # permanent
            {"ip": "198.51.100.1", "jail": "sshd", "start": n - 100, "end": n + 500},
        ])

    def test_active_without_with_time(self):
        """An older fail2ban: the banned list joined with its database (bips first, else bans)."""
        n = self.now
        self.state["no_with_time"] = True
        self.state["jails"]["swizzin-scan"]["banned"].append("192.0.2.99")      # not in the database at all
        self.save()
        out = self.run_collector()
        got = {(a["ip"], a["jail"]): (a["start"], a["end"]) for a in out["active"]}
        self.assertEqual(got, {("198.51.100.1", "sshd"): (n - 100, n + 500),
                               ("2001:db8::5", "sshd"): (n - 50, None),
                               ("203.0.113.9", "swizzin-scan"): (n - 10, n - 10 + 86400),
                               ("192.0.2.99", "swizzin-scan"): (None, None)})
        self.assertEqual(out["active"][-1]["ip"], "192.0.2.99")                   # unknown start: last
        self.assertEqual([a["ip"] for a in out["active"][:3]], ["203.0.113.9", "2001:db8::5", "198.51.100.1"])

    def test_active_includes_a_ban_the_with_time_list_missed(self):
        self.state["jails"]["sshd"]["banned"].append("192.0.2.7")    # banned between the two calls
        self.save()
        out = self.run_collector()
        a = [x for x in out["active"] if x["ip"] == "192.0.2.7"]
        self.assertEqual(a, [{"ip": "192.0.2.7", "jail": "sshd", "start": self.now - 40 * 86400, "end": None}])

    def test_jail_config(self):
        out = self.run_collector()
        self.assertEqual(out["jail_config"], {
            "sshd": {"bantime": 600, "findtime": 600, "maxretry": 5, "ignoreip": ["127.0.0.1/8", "::1", "10.0.0.0/8"],
                     "backend": "systemd", "filter": None, "enabled": True},
            "swizzin-scan": {"bantime": 86400, "findtime": 3600, "maxretry": 2, "ignoreip": [],
                             "backend": "auto", "filter": None, "enabled": True}})
        self.state["jails"]["sshd"]["bantime"] = -1
        self.save()
        self.assertEqual(self.run_collector()["jail_config"]["sshd"]["bantime"], -1)

    @unittest.skipUnless(importlib.util.find_spec("fail2ban"), "fail2ban's Python package isn't installed")
    def test_jail_config_backend_and_filter_from_the_configuration(self):
        f2b.CONF = os.path.join(self.d, "conf")
        os.makedirs(os.path.join(f2b.CONF, "jail.d"))
        with open(os.path.join(f2b.CONF, "jail.conf"), "w") as f:
            f.write("[DEFAULT]\nbackend = auto\nmode = normal\nfilter = %(__name__)s[mode=%(mode)s]\n\n[sshd]\n"
                    "backend = systemd\nmode = aggressive\n\n[swizzin-scan]\nfilter = swizzin-scan\n")
        with open(os.path.join(f2b.CONF, "jail.d", "x.local"), "w") as f:
            f.write("[swizzin-scan]\nbackend = polling\n")
        cfg = self.run_collector()["jail_config"]
        self.assertEqual((cfg["sshd"]["backend"], cfg["sshd"]["filter"]), ("systemd", "sshd[mode=aggressive]"))
        self.assertEqual((cfg["swizzin-scan"]["backend"], cfg["swizzin-scan"]["filter"]), ("polling", "swizzin-scan"))
        with open(self.calls) as f:
            self.assertNotIn("-d", f.read().split())          # the client's config dump wasn't needed

    def test_ledger_backfill_incremental_no_duplicates_survives_purge(self):
        n = self.now
        out = self.run_collector()
        self.assertTrue(out["ledger"])
        self.assertNotIn("ledger_error", out)
        first = self.ledger()
        self.assertEqual(first, sorted([
            ("192.0.2.7", "sshd", n - 40 * 86400, -1, None),          # from bips: purged from bans long ago
            ("192.0.2.20", "sshd", n - 10 * 86400, 600, 6),
            ("192.0.2.21", "sshd", n - 6 * 86400, 600, None),
            ("198.51.100.1", "sshd", n - 100, 600, 5),                # in bans and bips: once
            ("2001:db8::5", "sshd", n - 50, -1, 7),
            ("203.0.113.9", "swizzin-scan", n - 10, 86400, None)], key=lambda r: (r[2], r[0])))
        self.run_collector()
        self.assertEqual(self.ledger(), first, "a second run adds nothing")
        # fail2ban purges everything older than 8 days, and bans someone new (one written a little late)
        con = sqlite3.connect(self.db)
        con.execute("DELETE FROM bans WHERE timeofban < ?", (n - 8 * 86400,))
        con.execute("DELETE FROM bips WHERE ip = '192.0.2.7'")
        con.execute("INSERT INTO bans VALUES ('sshd', '192.0.2.50', ?, 600, 1, ?)", (n, json.dumps({"failures": 9})))
        con.execute("INSERT INTO bans VALUES ('sshd', '192.0.2.51', ?, 600, 1, NULL)", (n - 3600,))
        con.commit()
        con.close()
        self.run_collector()
        after = self.ledger()
        self.assertEqual(len(after), len(first) + 2)
        self.assertTrue(set(first) <= set(after), "purged bans stay in the ledger")
        self.assertIn(("192.0.2.50", "sshd", n, 600, 9), after)
        self.assertIn(("192.0.2.51", "sshd", n - 3600, 600, None), after)
        ids = [r[0] for r in self.ledger("id")]
        self.assertEqual(len(ids), len(set(ids)))

    def test_ledger_schema_and_mode(self):
        self.run_collector()
        con = sqlite3.connect("file:{}?mode=ro".format(f2b.LEDGER), uri=True)
        try:
            self.assertEqual([(r[1], r[2]) for r in con.execute("PRAGMA table_info(bans)")],
                             [("id", "INTEGER"), ("ip", "TEXT"), ("jail", "TEXT"), ("t", "INTEGER"),
                              ("bantime", "INTEGER"), ("failures", "INTEGER")])
            idx = {r[1]: r[2] for r in con.execute("PRAGMA index_list(bans)")}
            uniq = [name for name, u in idx.items() if u]
            self.assertEqual([[c[2] for c in con.execute("PRAGMA index_info('{}')".format(u))] for u in uniq],
                             [["ip", "jail", "t"]])
            self.assertEqual([c[2] for c in con.execute("PRAGMA index_info(bans_t)")], ["t"])
            self.assertEqual([c[2] for c in con.execute("PRAGMA index_info(bans_ip)")], ["ip"])
            self.assertEqual(con.execute("PRAGMA journal_mode").fetchone()[0], "delete")
        finally:
            con.close()
        self.assertEqual(stat.S_IMODE(os.stat(f2b.LEDGER).st_mode), 0o640)

    def test_no_fail2ban_database(self):
        os.unlink(self.db)
        out = self.run_collector()
        self.assertFalse(out["ledger"])
        self.assertEqual(len(out["active"]), 3)


if __name__ == "__main__":
    sys.exit(unittest.main(verbosity=1))
