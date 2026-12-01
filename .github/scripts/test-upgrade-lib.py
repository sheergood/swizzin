#!/usr/bin/env python3
# Tests for scripts/panel-upgrade-lib: rollback copies (program + data, read and written as the files'
# owner), the symlink and ownership tricks a user on a shared box could try, the update history,
# holds, the update check leaving a running job alone, and the *arr update flow against a fake Servarr API
# (with fake time for updates that take minutes, so nothing really waits).
# Needs root (it creates two throwaway users); run on a throwaway machine:  sudo python3 test-upgrade-lib.py
import contextlib
import fcntl
import http.server
import importlib.machinery
import importlib.util
import io
import json
import os
import pwd
import shutil
import sqlite3
import subprocess
import tempfile
import threading
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
# kept where the test users can't read it: what runs as a file's owner must not need this file
# (on a dev install /etc/swizzin points into /root)
_SRC = os.path.join(HERE, "..", "..", "scripts", "panel-upgrade-lib")
_LIBDIR = tempfile.mkdtemp(prefix="swz-lib-")
os.chmod(_LIBDIR, 0o700)
LIB = os.path.join(_LIBDIR, "panel-upgrade-lib")
shutil.copy(_SRC, LIB)
os.chmod(LIB, 0o755)
U1, U2 = "swzlibtest1", "swzlibtest2"


def load(fs, base):
    os.environ["SWZ_FS"] = fs
    os.environ["SWZ_UPG_DIR"] = base
    os.environ["SWZ_UPDATES_FILE"] = os.path.join(base, "updates.json")
    os.environ["SWZ_ARR_FILE"] = os.path.join(base, "arr.json")
    os.environ["SWZ_ARR_POLL"] = "0.05"
    os.environ["SWZ_ARR_TIMEOUT"] = "20"
    loader = importlib.machinery.SourceFileLoader("panel_upgrade_lib", LIB)
    spec = importlib.util.spec_from_loader("panel_upgrade_lib", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def user(name):
    try:
        return pwd.getpwnam(name)
    except KeyError:
        subprocess.run(["useradd", "-M", "-s", "/usr/sbin/nologin", name], check=True)
        return pwd.getpwnam(name)


def put(path, text, owner=None, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, mode)
    if owner:
        os.chown(path, owner.pw_uid, owner.pw_gid)


def read(path):
    with open(path) as f:
        return f.read()


def own_tree(path, owner):
    for root, dirs, files in os.walk(path):
        os.chown(root, owner.pw_uid, owner.pw_gid)
        for f in files:
            os.lchown(os.path.join(root, f), owner.pw_uid, owner.pw_gid)


@unittest.skipUnless(os.geteuid() == 0, "needs root")
class Base(unittest.TestCase):
    def setUp(self):
        self.u1, self.u2 = user(U1), user(U2)
        self.tmp = tempfile.mkdtemp(prefix="swz-libtest-")
        os.chmod(self.tmp, 0o755)
        self.fs = os.path.join(self.tmp, "fs")
        self.base = os.path.join(self.tmp, "upgrades")
        for d in ("usr/bin", "opt", "etc/systemd/system", "home"):
            os.makedirs(os.path.join(self.fs, d), exist_ok=True)
        for d in (self.fs, os.path.join(self.fs, "usr"), os.path.join(self.fs, "usr/bin"), os.path.join(self.fs, "opt"),
                  os.path.join(self.fs, "home"), os.path.join(self.fs, "etc")):
            os.chmod(d, 0o755)
        self.home = os.path.join(self.fs, "home", U1)
        os.makedirs(self.home)
        os.chown(self.home, self.u1.pw_uid, self.u1.pw_gid)
        self.lib = load(self.fs, self.base)
        self.lib.master_user = lambda: U1
        self.lib.swizzin_users = lambda: [U1]

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def F(self, path):
        return self.fs + path


class Autobrr(Base):
    def setUp(self):
        super().setUp()
        put(self.F("/usr/bin/autobrr"), "prog-old", mode=0o755)
        put(self.F("/usr/bin/autobrrctl"), "ctl-old", mode=0o755)
        cfg = self.F("/home/{}/.config/autobrr".format(U1))
        os.makedirs(cfg)
        put(cfg + "/autobrr.db", "db-old", self.u1, 0o600)
        put(cfg + "/autobrr.db-wal", "wal-old", self.u1, 0o600)
        put(cfg + "/config.toml", "cfg-old", self.u1, 0o600)
        own_tree(self.F("/home/{}/.config".format(U1)), self.u1)
        self.cfg = cfg

    def upgrade(self):
        put(self.F("/usr/bin/autobrr"), "prog-new", mode=0o755)
        put(self.cfg + "/autobrr.db", "db-new", self.u1, 0o600)
        os.unlink(self.cfg + "/autobrr.db-wal")

    def test_copy_keep_check_restore_undo(self):
        complete, reason = self.lib.snap_save("autobrr", "new")
        self.assertTrue(complete, reason)
        self.upgrade()
        self.lib.snap_keep("autobrr", "1.0", "1.1")
        with open(os.path.join(self.base, "rollback.json")) as f:
            rb = json.load(f)
        self.assertEqual(rb["autobrr"]["previous"], "1.0")
        self.assertEqual(rb["autobrr"]["current"], "1.1")
        self.lib.snap_check("autobrr")
        self.assertTrue(self.lib.snap_save("autobrr", "undo")[0])
        ok, why = self.lib.snap_restore("autobrr", "last")
        self.assertTrue(ok, why)
        self.assertEqual(read(self.F("/usr/bin/autobrr")), "prog-old")
        self.assertEqual(read(self.cfg + "/autobrr.db"), "db-old")
        self.assertEqual(read(self.cfg + "/autobrr.db-wal"), "wal-old")     # the old WAL comes back with it
        st = os.stat(self.cfg + "/autobrr.db")
        self.assertEqual((st.st_uid, st.st_mode & 0o777), (self.u1.pw_uid, 0o600))
        self.assertTrue(self.lib.snap_verify("autobrr", "last"))
        ok, why = self.lib.snap_restore("autobrr", "undo")
        self.assertTrue(ok, why)
        self.assertEqual(read(self.F("/usr/bin/autobrr")), "prog-new")
        self.assertFalse(os.path.exists(self.cfg + "/autobrr.db-wal"))        # absent in the copy -> removed

    def test_changed_outside_the_panel_blocks_rollback(self):
        self.lib.snap_save("autobrr", "new")
        self.upgrade()
        self.lib.snap_keep("autobrr", "1.0", "1.1")
        put(self.F("/usr/bin/autobrr"), "prog-newer", mode=0o755)
        with self.assertRaises(self.lib.Fail):
            self.lib.snap_check("autobrr")

    def test_symlink_to_a_root_file_is_never_read(self):
        put(self.F("/secret"), "TOP-SECRET", mode=0o600)
        os.unlink(self.cfg + "/autobrr.db")
        os.symlink(self.F("/secret"), self.cfg + "/autobrr.db")
        os.lchown(self.cfg + "/autobrr.db", self.u1.pw_uid, self.u1.pw_gid)
        complete, reason = self.lib.snap_save("autobrr", "new")
        self.assertFalse(complete)
        for root, dirs, files in os.walk(os.path.join(self.base, "snap")):
            for f in files:
                with open(os.path.join(root, f), "rb") as fh:
                    self.assertNotIn(b"TOP-SECRET", fh.read())

    def test_symlink_planted_before_restore_is_replaced_not_followed(self):
        put(self.F("/rootfile"), "ROOT-OWNED", mode=0o644)
        self.lib.snap_save("autobrr", "new")
        os.unlink(self.cfg + "/autobrr.db")
        os.symlink(self.F("/rootfile"), self.cfg + "/autobrr.db")
        os.lchown(self.cfg + "/autobrr.db", self.u1.pw_uid, self.u1.pw_gid)
        self.lib.snap_restore("autobrr", "new")
        self.assertEqual(read(self.F("/rootfile")), "ROOT-OWNED")
        self.assertFalse(os.path.islink(self.cfg + "/autobrr.db"))
        self.assertEqual(read(self.cfg + "/autobrr.db"), "db-old")

    def test_folder_given_to_another_user_is_not_written(self):
        self.lib.snap_save("autobrr", "new")
        own_tree(self.cfg, self.u2)
        put(self.cfg + "/autobrr.db", "u2-data", self.u2, 0o600)
        ok, why = self.lib.snap_restore("autobrr", "new")
        self.assertFalse(ok)
        self.assertEqual(read(self.cfg + "/autobrr.db"), "u2-data")

    def test_user_folder_swapped_for_symlink_to_root_folder(self):
        put(self.F("/etc/victim"), "KEEP", mode=0o644)
        self.lib.snap_save("autobrr", "new")
        shutil.rmtree(self.cfg)
        os.symlink(self.F("/etc"), self.cfg)
        os.lchown(self.cfg, self.u1.pw_uid, self.u1.pw_gid)
        self.lib.snap_restore("autobrr", "new")
        self.assertEqual(read(self.F("/etc/victim")), "KEEP")
        self.assertFalse(os.path.exists(self.F("/etc/autobrr.db")))

    def other_user_home(self):
        self.lib.swizzin_users = lambda: [U1, U2]
        home2 = self.F("/home/" + U2)
        os.makedirs(home2)
        os.chown(home2, self.u2.pw_uid, self.u2.pw_gid)
        return home2

    def assert_u1_files_kept(self):
        for f in ("autobrr.db", "autobrr.db-wal", "config.toml"):
            self.assertTrue(os.path.isfile(os.path.join(self.cfg, f)), f + " of the other user was removed")

    def test_absent_folder_swapped_for_symlink_to_another_users_is_not_emptied(self):
        # U2 had no autobrr settings when the copy was taken, then points ~/.config/autobrr at U1's:
        # putting the copy back must not remove U1's database (as U1) for "not having been there"
        home2 = self.other_user_home()
        complete, why = self.lib.snap_save("autobrr", "new")
        self.assertTrue(complete, why)
        os.makedirs(home2 + "/.config")
        os.chown(home2 + "/.config", self.u2.pw_uid, self.u2.pw_gid)
        os.symlink(self.cfg, home2 + "/.config/autobrr")
        os.lchown(home2 + "/.config/autobrr", self.u2.pw_uid, self.u2.pw_gid)
        ok, why = self.lib.snap_restore("autobrr", "new")
        self.assertFalse(ok)
        self.assert_u1_files_kept()

    def test_empty_folder_swapped_for_symlink_to_another_users_is_not_emptied(self):
        home2 = self.other_user_home()
        os.makedirs(home2 + "/.config/autobrr")
        own_tree(home2 + "/.config", self.u2)
        self.lib.snap_save("autobrr", "new")
        os.rmdir(home2 + "/.config/autobrr")
        os.symlink(self.cfg, home2 + "/.config/autobrr")
        os.lchown(home2 + "/.config/autobrr", self.u2.pw_uid, self.u2.pw_gid)
        ok, why = self.lib.snap_restore("autobrr", "new")
        self.assertFalse(ok)
        self.assert_u1_files_kept()

    def test_file_that_appeared_since_the_copy_is_removed_by_its_owner(self):
        self.lib.snap_save("autobrr", "new")
        put(self.cfg + "/autobrr.db-shm", "newer", self.u1, 0o600)
        ok, why = self.lib.snap_restore("autobrr", "new")
        self.assertTrue(ok, why)
        self.assertFalse(os.path.exists(self.cfg + "/autobrr.db-shm"))

    def test_no_space_means_no_half_copy_and_says_how_much(self):
        self.lib._free = lambda path: 50 * 1048576
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = self.lib.main(["snap-save", "autobrr", "new"])
        self.assertEqual(rc, 4)
        last = out.getvalue().strip().splitlines()[-1]
        self.assertIn("not enough free space for a safe update", last)
        self.assertIn("50 MB is free", last)
        meta = self.lib.snap_meta("autobrr", "new")
        self.assertEqual((meta["complete"], meta["missing"]), (False, "space"))
        self.assertEqual(os.listdir(self.lib.slot_dir("autobrr", "new")), ["meta.json"])

    def test_upgrade_that_changed_nothing_keeps_the_previous_copy(self):
        self.lib.snap_save("autobrr", "new")
        self.upgrade()
        self.lib.snap_keep("autobrr", "1.0", "1.1")
        self.lib.snap_save("autobrr", "new")                   # the next "upgrade" leaves the program as it is
        self.assertTrue(self.lib.snap_same("autobrr", "new"))
        self.assertFalse(self.lib.snap_keep("autobrr", "1.1", "1.1"))
        self.assertFalse(self.lib.snap_meta("autobrr", "new"))
        rb = self.lib.read_json(os.path.join(self.base, "rollback.json"), {})
        self.assertEqual((rb["autobrr"]["previous"], rb["autobrr"]["current"]), ("1.0", "1.1"))
        self.lib.snap_check("autobrr")
        self.assertTrue(self.lib.snap_restore("autobrr", "last")[0])
        self.assertEqual(read(self.F("/usr/bin/autobrr")), "prog-old")

    def test_update_check_leaves_a_running_rollback_alone(self):
        self.lib.snap_save("autobrr", "new")
        self.upgrade()
        self.lib.snap_keep("autobrr", "1.0", "1.1")
        put(self.F("/usr/bin/autobrr"), "prog-old", mode=0o755)        # a rollback half way
        fd = os.open(os.path.join(self.base, ".job-autobrr.lock"), os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX)                                  # as panel-upgrade-run holds it
        try:
            self.assertFalse(self.lib.note_detected("autobrr", "1.1", "1.0"))
        finally:
            os.close(fd)
        self.assertTrue(self.lib.snap_meta("autobrr", "last"))
        self.assertEqual(self.lib.history_entries(), [])
        # with no job running, a change nobody recorded is one made outside the panel
        self.assertTrue(self.lib.note_detected("autobrr", "1.1", "1.0"))
        self.assertFalse(self.lib.snap_meta("autobrr", "last"))
        self.assertEqual(self.lib.history_entries()[0]["message"], "Changed outside the panel")

    def test_the_panels_own_upgrade_is_not_an_outside_change(self):
        # the job couldn't tell the new version, so the history doesn't name it: the program still being
        # the one the panel installed says enough
        self.lib.snap_save("autobrr", "new")
        self.upgrade()
        self.lib.snap_keep("autobrr", "1.0", "")
        self.assertFalse(self.lib.note_detected("autobrr", "1.0", "1.1"))
        self.assertTrue(self.lib.snap_meta("autobrr", "last"))
        put(self.F("/usr/bin/autobrr"), "prog-newer", mode=0o755)      # then someone updates it by hand
        self.assertTrue(self.lib.note_detected("autobrr", "1.1", "1.2"))
        self.assertFalse(self.lib.snap_meta("autobrr", "last"))

    def test_program_in_a_user_writable_folder_is_handled_as_that_user(self):
        os.chmod(self.F("/usr/bin"), 0o777)       # nonsense setup: root must not write there as root
        complete, _ = self.lib.snap_save("autobrr", "new")
        self.assertFalse(complete)
        os.chmod(self.F("/usr/bin"), 0o755)


def prowlarr_files(t):
    """A Prowlarr install of test user 1 in t's fake filesystem: program folder, unit and live database."""
    prog = t.F("/opt/Prowlarr")
    os.makedirs(prog + "/bin")
    put(prog + "/Prowlarr", "exe-old", mode=0o755)
    put(prog + "/bin/Prowlarr.Core.dll", "core-old")
    own_tree(prog, t.u1)
    data = "/home/{}/.config/Prowlarr".format(U1)
    os.makedirs(t.F(data))
    own_tree(t.F("/home/{}/.config".format(U1)), t.u1)
    put(t.F("/etc/systemd/system/prowlarr.service"),
        "[Service]\nUser={}\nExecStart=/opt/Prowlarr/Prowlarr -nobrowser -data={}\n".format(U1, data))
    t.db = t.F(data + "/prowlarr.db")
    con = sqlite3.connect(t.db)
    con.execute("pragma journal_mode=wal")
    con.execute("create table t (v text)")
    con.execute("insert into t values ('old')")
    con.commit()
    con.close()
    for f in os.listdir(t.F(data)):
        os.chown(os.path.join(t.F(data), f), t.u1.pw_uid, t.u1.pw_gid)


class Servarr(Base):
    def setUp(self):
        super().setUp()
        prowlarr_files(self)

    def test_program_folder_and_live_database(self):
        complete, reason = self.lib.snap_save("prowlarr", "new")
        self.assertTrue(complete, reason)
        put(self.F("/opt/Prowlarr/Prowlarr"), "exe-new", self.u1, 0o755)
        put(self.F("/opt/Prowlarr/bin/extra.dll"), "x", self.u1)
        con = sqlite3.connect(self.db)
        con.execute("update t set v='migrated'")
        con.commit()
        con.close()
        self.lib.snap_keep("prowlarr", "1.0", "2.0")
        self.lib.snap_check("prowlarr")
        ok, why = self.lib.snap_restore("prowlarr", "last")
        self.assertTrue(ok, why)
        self.assertEqual(read(self.F("/opt/Prowlarr/Prowlarr")), "exe-old")
        self.assertFalse(os.path.exists(self.F("/opt/Prowlarr/bin/extra.dll")))
        self.assertEqual(os.stat(self.F("/opt/Prowlarr")).st_uid, self.u1.pw_uid)
        self.assertEqual(os.stat(self.F("/opt/Prowlarr/Prowlarr")).st_uid, self.u1.pw_uid)
        self.assertFalse(os.path.exists(self.F("/opt/.Prowlarr.panel-old")))
        con = sqlite3.connect(self.db)
        self.assertEqual(con.execute("select v from t").fetchone()[0], "old")
        con.close()
        self.assertTrue(self.lib.snap_verify("prowlarr", "last"))

    def test_newer_journal_is_never_replayed_into_the_restored_database(self):
        complete, reason = self.lib.snap_save("prowlarr", "new")
        self.assertTrue(complete, reason)
        put(self.db + "-wal", "journal of a newer version", self.u1, 0o600)
        put(self.db + "-shm", "x", self.u1, 0o600)
        ok, why = self.lib.snap_restore("prowlarr", "new")
        self.assertTrue(ok, why)
        self.assertFalse(os.path.exists(self.db + "-wal"))
        self.assertFalse(os.path.exists(self.db + "-shm"))
        con = sqlite3.connect(self.db)
        self.assertEqual(con.execute("select v from t").fetchone()[0], "old")
        con.close()


class Packages(Base):
    def test_package_app_copy_runs_through(self):
        # Jellyfin: package copies (not installed here, so the copy is incomplete) + databases as their owner
        data = self.F("/var/lib/jellyfin/data")
        os.makedirs(data)
        for d in (self.F("/var"), self.F("/var/lib")):
            os.chmod(d, 0o755)
        put(data + "/jellyfin.db", "jf-db", self.u1, 0o600)
        own_tree(self.F("/var/lib/jellyfin"), self.u1)
        complete, reason = self.lib.snap_save("jellyfin", "new")
        self.assertFalse(complete)
        self.assertIn("jellyfin", reason)
        meta = self.lib.snap_meta("jellyfin", "new")
        db = [i for i in meta["items"] if i.get("path", "").endswith("jellyfin.db")][0]
        self.assertEqual((db["state"], db["uid"]), ("present", self.u1.pw_uid))
        self.lib.snap_keep("jellyfin", "1", "2")
        self.assertNotIn("jellyfin", self.lib.read_json(os.path.join(self.base, "rollback.json"), {}))

    def test_package_fingerprint_needs_no_path(self):
        fp = self.lib.fingerprint({"type": "debs", "pkgs": ["swz-no-such-package"], "role": "prog"})
        self.assertEqual(fp, "swz-no-such-package=-")


class History(Base):
    def test_cap_logs_and_detection(self):
        log = os.path.join(self.tmp, "job.log")
        put(log, "\n".join("line %d \x1b[32mok\x1b[0m" % i for i in range(500)))
        first = self.lib.history_add("autobrr", "upgrade", "done", "1.0", "1.1", by=U1, message="ok", log=log)
        self.assertTrue(os.path.isfile(os.path.join(self.base, "history", first + ".log")))
        text = read(os.path.join(self.base, "history", first + ".log"))
        self.assertNotIn("\x1b", text)
        self.assertLessEqual(len(text.splitlines()), self.lib.LOG_LINES)
        # the panel's own update isn't recorded again as an outside change
        self.assertFalse(self.lib.note_detected("autobrr", "1.0", "1.1"))
        self.assertTrue(self.lib.note_detected("autobrr", "1.1", "1.2"))
        e = self.lib.history_entries()[0]
        self.assertEqual((e["action"], e["from"], e["to"], e["message"]), ("detected", "1.1", "1.2", "Updated outside the panel"))
        for i in range(self.lib.HISTORY_MAX + 5):
            self.lib.history_add("radarr", "upgrade", "done", "1", "2", message="m%d" % i)
        self.assertEqual(len(self.lib.history_entries()), self.lib.HISTORY_MAX)
        self.assertFalse(os.path.exists(os.path.join(self.base, "history", first + ".log")))   # pruned with its entry
        st = os.stat(os.path.join(self.base, "history.json"))
        self.assertEqual(st.st_mode & 0o777, 0o640)
        self.assertEqual(os.stat(os.path.join(self.base, "snap")).st_mode & 0o777, 0o700)

    def test_messages_are_cleaned(self):
        self.lib.history_add("autobrr", "upgrade", "failed", "1", "2", by="bad user!", message="a\nb\x00c" + "x" * 900)
        e = self.lib.history_entries()[0]
        self.assertIsNone(e["by"])
        self.assertNotIn("\n", e["message"])
        self.assertLessEqual(len(e["message"]), 300)

    def test_hold_release(self):
        self.lib.hold("autobrr", "1.2.3", U1)
        self.assertEqual(self.lib.holds()["autobrr"]["version"], "1.2.3")
        self.assertTrue(self.lib.release("autobrr", U1))
        self.assertNotIn("autobrr", self.lib.holds())
        self.assertFalse(self.lib.release("autobrr", U1))
        self.assertEqual(self.lib.main(["release", "autobrr"]), 3)       # wasn't held: not an error
        acts = [e["action"] for e in self.lib.history_entries()]
        self.assertEqual(acts[:2], ["release", "hold"])


class FakeArr(http.server.BaseHTTPRequestHandler):
    state = {}

    def log_message(self, *a):
        pass

    def _send(self, code, body):
        b = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        s = self.state
        if self.headers.get("X-Api-Key") != "k" * 32:
            return self._send(401, {})
        # with a fake clock: a timeline in (fake) seconds since the update was asked for
        t = s["clock"].now - s["asked"] if "clock" in s and "asked" in s else None
        if self.path.endswith("/system/status"):
            if t is not None:
                if s.get("down") and s["down"][0] <= t < s["down"][1]:
                    return self._send(503, {})
                if s.get("new_at") is not None and t >= s["new_at"]:
                    s["version"] = s["target"]
                st = {"version": s["version"]}
                if s.get("start_time"):
                    restarted = s.get("restart_at") is not None and t >= s["restart_at"]
                    st["startTime"] = "2026-12-01T10:00:00Z" if restarted else s["start_time"]
                return self._send(200, st)
            s["polls"] = s.get("polls", 0) + 1
            if s.get("updating") and s["polls"] > 3:
                s["version"] = s["target"]
            return self._send(200, {"version": s["version"], "startTime": s.get("start_time")})
        if self.path.endswith("/update"):
            return self._send(200, [{"version": v} for v in s["available"]])
        if "/command/" in self.path:
            if t is not None:
                if s.get("gone_at") is not None and t >= s["gone_at"]:
                    return self._send(404, {})        # commands don't outlive a restart
                done = t >= s.get("complete_at", 0)
                return self._send(200, {"status": "completed" if done else "started",
                                        "message": s.get("cmd_message") if done else "Downloading update"})
            return self._send(200, {"status": s.get("cmd_status", "started"), "message": s.get("cmd_message")})
        return self._send(404, {})

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        self.state["posted"] = body
        if "clock" in self.state:
            self.state["asked"] = self.state["clock"].now
        if not self.state.get("broken"):
            self.state["updating"] = True
        self._send(201, {"id": 7})


class ArrServer(Base):
    def setUp(self):
        super().setUp()
        self.srv = http.server.HTTPServer(("127.0.0.1", 0), FakeArr)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        put(os.path.join(self.base, "arr.json"), json.dumps(
            {"prowlarr": {"url": "http://127.0.0.1:%d" % self.srv.server_port, "key": "k" * 32}}))
        os.makedirs(self.base, exist_ok=True)
        FakeArr.state = {"version": "2.6.5.1", "available": ["2.7.0.1"], "target": "2.7.0.1"}

    def tearDown(self):
        self.srv.shutdown()
        super().tearDown()


class ArrUpdate(ArrServer):
    def test_update_installs(self):
        rc, msg, frm, to = self.lib.arr_update("prowlarr")
        self.assertEqual((rc, frm, to), (0, "2.6.5.1", "2.7.0.1"), msg)
        self.assertNotIn("installMajorUpdate", FakeArr.state["posted"])

    def test_major_needs_confirming(self):
        FakeArr.state.update(available=["3.1.0.5"], target="3.1.0.5")
        rc, msg, _, _ = self.lib.arr_update("prowlarr")
        self.assertEqual(rc, 100)
        self.assertNotIn("posted", FakeArr.state)
        rc, msg, _, to = self.lib.arr_update("prowlarr", major=True)
        self.assertEqual((rc, to), (0, "3.1.0.5"))
        self.assertTrue(FakeArr.state["posted"].get("installMajorUpdate"))

    def test_updater_failure_reason_comes_through(self):
        FakeArr.state.update(broken=True, cmd_status="failed", cmd_message="Unable to install update: disk full")
        rc, msg, _, _ = self.lib.arr_update("prowlarr")
        self.assertEqual(rc, 1)
        self.assertIn("disk full", msg)

    def test_nothing_newer(self):
        FakeArr.state.update(available=["2.6.5.1"])
        rc, _, frm, to = self.lib.arr_update("prowlarr")
        self.assertEqual((rc, frm, to), (100, "2.6.5.1", "2.6.5.1"))


class Clock:
    """Fake time for the lib: sleeping only moves the clock on."""
    def __init__(self):
        self.now = 1000.0

    def time(self):
        return self.now

    def sleep(self, s):
        self.now += s


class SlowArrUpdate(ArrServer):
    """Servarr marks its update command completed as soon as its updater has started; the app only stops,
    gets replaced and starts again after that, which can take minutes on a slow server."""
    def setUp(self):
        super().setUp()
        self.clock = Clock()
        self.lib.time = self.clock
        self.lib.ARR_POLL = 5
        self.lib.ARR_TIMEOUT = 15 * 60
        self.updater = (None, None)          # fake seconds after asking while Prowlarr.Update runs
        self.lib.arr_updater_running = self.updater_running
        FakeArr.state.update(clock=self.clock, start_time="2026-12-01T09:00:00Z", complete_at=3)

    def updater_running(self, app):
        self.assertEqual(app, "prowlarr")
        a, b = self.updater
        return a is not None and a <= self.elapsed() < b

    def elapsed(self):
        return self.clock.now - FakeArr.state["asked"]

    def test_slow_update_is_waited_for_and_keeps_its_rollback_copy(self):
        prowlarr_files(self)
        self.assertTrue(self.lib.snap_save("prowlarr", "new")[0])
        # completed after 3 s; the updater stops Prowlarr at 150 s and the new version answers at 200 s
        self.updater = (3, 195)
        FakeArr.state.update(down=(150, 200), new_at=200, restart_at=200, gone_at=200)
        rc, msg, frm, to = self.lib.arr_update("prowlarr")
        self.assertEqual((rc, frm, to), (0, "2.6.5.1", "2.7.0.1"), msg)
        self.assertGreaterEqual(self.elapsed(), 200)
        put(self.F("/opt/Prowlarr/bin/Prowlarr.Core.dll"), "core-2.7.0.1", self.u1)    # what the updater replaced
        # what panel-upgrade-run does with rc 0: the copy is kept for the Roll back button
        self.assertTrue(self.lib.snap_keep("prowlarr", frm, to))
        rb = self.lib.read_json(os.path.join(self.base, "rollback.json"), {})
        self.assertEqual((rb["prowlarr"]["previous"], rb["prowlarr"]["current"]), ("2.6.5.1", "2.7.0.1"))

    def test_slow_update_without_a_visible_updater(self):
        # the updater isn't seen (a process name this doesn't know): Prowlarr only restarts after 2 minutes
        FakeArr.state.update(down=(150, 170), new_at=170, restart_at=170)
        rc, msg, _, to = self.lib.arr_update("prowlarr")
        self.assertEqual((rc, to), (0, "2.7.0.1"), msg)

    def test_restart_on_the_old_version_fails_promptly(self):
        # the updater gives up and starts the old version again: the command is gone (404) after the
        # restart, and this Prowlarr doesn't say when it started
        FakeArr.state.update(start_time=None, cmd_message="Restarting Prowlarr to apply updates", gone_at=70)
        self.updater = (3, 65)
        rc, msg, frm, to = self.lib.arr_update("prowlarr")
        self.assertEqual((rc, frm, to), (1, "2.6.5.1", None), msg)
        self.assertIn("restarted still on 2.6.5.1", msg)
        self.assertIn("2.7.0.1", msg)
        self.assertLess(self.elapsed(), 150)          # not the full 15 minutes

    def test_restart_seen_from_its_start_time(self):
        FakeArr.state.update(restart_at=60)
        self.updater = (3, 55)
        rc, msg, _, _ = self.lib.arr_update("prowlarr")
        self.assertEqual(rc, 1, msg)
        self.assertIn("restarted still on 2.6.5.1", msg)
        self.assertLess(self.elapsed(), 150)

    def test_completed_without_restart_or_updater_is_unchanged(self):
        FakeArr.state.update(cmd_message="No update available")
        rc, msg, frm, to = self.lib.arr_update("prowlarr")
        self.assertEqual((rc, frm, to), (100, "2.6.5.1", "2.6.5.1"))
        self.assertEqual(msg, "No update available")
        self.assertGreaterEqual(self.elapsed(), 180)
        self.assertLess(self.elapsed(), 240)


class UpdaterProcess(Base):
    def test_updater_is_found_by_its_name(self):
        self.assertFalse(self.lib.arr_updater_running("prowlarr"))
        p = subprocess.Popen(["bash", "-c", "exec -a /tmp/prowlarr_update/Prowlarr.Update sleep 30"])
        try:
            for _ in range(100):
                if self.lib.arr_updater_running("prowlarr"):
                    break
                threading.Event().wait(0.05)
            self.assertTrue(self.lib.arr_updater_running("prowlarr"))
            self.assertFalse(self.lib.arr_updater_running("sonarr"))
        finally:
            p.kill()
            p.wait()


if __name__ == "__main__":
    unittest.main(verbosity=2)
