#!/usr/bin/env python3
"""panel-box and panel-box-run end to end, with a fake box in a temp dir (no root, no systemd, no apps):
catalogue and refusals, install (options in the environment, answers, a question no one can answer, whiptail
stopping the job), removal keeping a hard-link copy, putting it back after a new install, discard, prune,
cancel, and the claim token never reaching a command line or staying on disk.

    python3 .github/scripts/test-panel-box.py
"""
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BOXPY = os.path.join(ROOT, "scripts", "panel-box")
RUNPY = os.path.join(ROOT, "scripts", "panel-box-run")

FAKE_BOX = r"""#!/bin/bash
# box install|remove <app> for the tests: the app's "installer" is install/<app>.sh in the fake scripts dir
. "%(ask)s"
action=$1 app=$2
echo "fake box $action $app"
echo "env QBITTORRENT_VERSION=${QBITTORRENT_VERSION:-} TERM=$TERM UNATTENDED=$SWIZZIN_UNATTENDED"
if [[ $action == install ]]; then
    bash "%(scripts)s/install/$app.sh" || exit $?
    touch "$SWZ_BOX_LOCKS/.$app.lock"
else
    bash "%(scripts)s/remove/$app.sh" || exit $?
    rm -f "$SWZ_BOX_LOCKS/.$app.lock"
fi
"""


class PanelBox(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.mkdtemp()
        j = lambda *a: os.path.join(self.t, *a)   # noqa: E731
        for d in ("scripts/install", "scripts/remove", "locks", "state", "homes/alice/.config", "homes/bob"):
            os.makedirs(j(d))
        self.scripts, self.locks, self.state, self.homes = j("scripts"), j("locks"), j("state"), j("homes")
        with open(j("htpasswd"), "w") as f:
            f.write("alice:x\nbob:y\n")
        with open(j("master"), "w") as f:
            f.write("alice:pw\n")
        # sonarr: installs its config, removal deletes it (as swizzin's script does)
        self.script("install", "sonarr", 'mkdir -p "%s/alice/.config/Sonarr" && echo v1 > "%s/alice/.config/Sonarr/config.xml"'
                    % (self.homes, self.homes))
        self.script("remove", "sonarr", 'ask "Would you like to purge the configuration?" Y && rm -rf "%s/alice/.config/Sonarr"'
                    % self.homes)
        self.script("install", "qbittorrent", 'echo "picked $QBITTORRENT_VERSION"; ask "Do you agree? Vendor customizations" && echo agreed')
        self.script("install", "plex", 'read claim; echo "claim was ${claim:-empty}"')
        self.script("install", "emby", 'ask "Do you want to disable jellyfin?" Y || exit 1; echo disabled-it')
        self.script("install", "jellyfin", "true")
        self.script("install", "deluge", 'ask "Pick something?"; echo "never here"')            # no default
        self.script("install", "rtorrent", 'v=$(whiptail --title "Choose an rTorrent version" --menu x 1 1 1); echo "never here $v"')
        self.script("install", "radarr", "sleep 30")
        self.script("remove", "radarr", "true")
        self.script("install", "letsencrypt", "true")
        self.script("install", "someweird", "true")
        self.box = j("box")
        with open(self.box, "w") as f:
            f.write(FAKE_BOX % {"ask": os.path.join(ROOT, "sources", "functions", "ask"), "scripts": self.scripts})
        os.chmod(self.box, 0o755)
        self.env = dict(os.environ, SWZ_BOX_TEST="1", SWZ_BOX_STATE=self.state, SWZ_BOX_SCRIPTS=self.scripts,
                        SWZ_BOX_LOCKS=self.locks, SWZ_BOX_HTPASSWD=j("htpasswd"), SWZ_BOX_MASTER=j("master"),
                        SWZ_BOX_HOMES=self.homes, SWZ_BOX_BIN=self.box, SWZ_BOX_LOCK=j("lock"),
                        SWZ_BOX_SHIMS=os.path.join(ROOT, "scripts", "panel-box.d"))

    def tearDown(self):
        shutil.rmtree(self.t, ignore_errors=True)

    def script(self, kind, app, body):
        with open(os.path.join(self.scripts, kind, app + ".sh"), "w") as f:
            f.write("#!/bin/bash\n" + body + "\n")

    def box_cmd(self, *args, stdin=None, env=None):
        r = subprocess.run([sys.executable, "-I", BOXPY] + list(args), input=stdin, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, universal_newlines=True, env=dict(self.env, **(env or {})))
        return r.returncode, r.stdout.strip(), r.stderr.strip()

    def run_job(self, jid, wait=True):
        p = subprocess.Popen([sys.executable, "-I", RUNPY, jid], env=self.env, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, universal_newlines=True)
        if wait:
            p.communicate(timeout=60)
        return p

    def job(self, jid):
        with open(os.path.join(self.state, "jobs", jid + ".json")) as f:
            return json.load(f)

    def log(self, jid):
        with open(os.path.join(self.state, "jobs", jid + ".log")) as f:
            return f.read()

    def lock(self, app, on=True):
        p = os.path.join(self.locks, "." + app + ".lock")
        if on:
            open(p, "w").close()
        elif os.path.exists(p):
            os.unlink(p)

    # ------------------------------------------------------------------ catalogue and refusals
    def test_catalogue(self):
        rc, out, _ = self.box_cmd("catalog")
        self.assertEqual(rc, 0)
        c = json.loads(out)
        self.assertTrue(c["apps"]["sonarr"]["install"])
        self.assertFalse(c["apps"]["letsencrypt"]["install"])
        self.assertIn("SSH", c["apps"]["letsencrypt"]["why"])
        self.assertFalse(c["apps"]["someweird"]["install"])          # not on the list: asks things
        self.assertIn("box install someweird", c["apps"]["someweird"]["why"])
        self.assertIn("latest", c["apps"]["qbittorrent"]["options"]["version"])

    def test_refusals(self):
        self.assertEqual(self.box_cmd("install", "nope")[0], 2)               # not a swizzin app
        self.assertEqual(self.box_cmd("install", "../etc")[0], 2)
        self.assertEqual(self.box_cmd("install", "letsencrypt")[0], 7)        # SSH only
        self.assertEqual(self.box_cmd("install", "someweird")[0], 7)
        self.assertEqual(self.box_cmd("install", "sonarr", "--version", "1")[0], 2)   # no options for it
        self.assertEqual(self.box_cmd("install", "qbittorrent", "--version", "9.9")[0], 2)
        self.assertEqual(self.box_cmd("install", "sonarr", "--by", "Bad User")[0], 2)
        self.lock("sonarr")
        self.assertEqual(self.box_cmd("install", "sonarr")[0], 3)             # already installed
        self.assertEqual(self.box_cmd("remove", "radarr")[0], 3)              # not installed
        self.assertEqual(self.box_cmd("remove", "sonarr", env={"SWZ_BOX_TEST_BUSY": "An app upgrade is running"})[0], 4)
        self.assertEqual(self.box_cmd("bogus")[0], 2)
        self.assertEqual(self.box_cmd("plan", "install", "x/y")[0], 2)

    def test_conflicts_and_needs(self):
        self.lock("jellyfin")
        rc, out, _ = self.box_cmd("plan", "install", "emby", env={"SWZ_BOX_TEST_ACTIVE": "jellyfin"})
        self.assertEqual(json.loads(out)["conflicts_running"], ["jellyfin"])
        rc, _, err = self.box_cmd("install", "emby", env={"SWZ_BOX_TEST_ACTIVE": "jellyfin"})
        self.assertEqual(rc, 8)
        self.assertIn("replace-running", err)
        rc, jid, _ = self.box_cmd("install", "emby", "--replace-running", env={"SWZ_BOX_TEST_ACTIVE": "jellyfin"})
        self.assertEqual(rc, 0)
        self.run_job(jid)
        self.assertEqual(self.job(jid)["state"], "done")
        self.assertIn("disabled-it", self.log(jid))
        self.script("install", "rutorrent", "true")
        rc, _, err = self.box_cmd("install", "rutorrent")
        self.assertEqual(rc, 8)
        self.assertIn("nginx and rtorrent", err)

    # ------------------------------------------------------------------ install
    def test_install_with_options_and_answers(self):
        rc, jid, _ = self.box_cmd("install", "qbittorrent", "--version", "5.1", "--by", "alice")
        self.assertEqual(rc, 0, jid)
        self.assertEqual(self.job(jid)["state"], "queued")
        self.run_job(jid)
        st, log = self.job(jid), self.log(jid)
        self.assertEqual(st["state"], "done", log)
        self.assertEqual(st["by"], "alice")
        self.assertIn("picked 5.1", log)
        self.assertIn("agreed", log)                          # libtorrent's question, answered
        self.assertIn("TERM=dumb UNATTENDED=1", log)
        self.assertFalse(os.path.exists(os.path.join(self.state, "jobs", jid + ".spec")))

    def test_question_without_answer_stops_the_job(self):
        rc, jid, _ = self.box_cmd("install", "deluge")
        self.run_job(jid)
        st, log = self.job(jid), self.log(jid)
        self.assertEqual(st["state"], "failed")
        self.assertIn("needs an answer only a terminal can give: Pick something?", log)
        self.assertNotIn("never here", log)

    def test_whiptail_stops_the_job(self):
        rc, jid, _ = self.box_cmd("install", "rtorrent")
        self.run_job(jid)
        st, log = self.job(jid), self.log(jid)
        self.assertEqual(st["state"], "failed")
        self.assertIn("Choose an rTorrent version", log)
        self.assertNotIn("never here", log)

    def test_claim_token_from_stdin_only(self):
        self.assertEqual(self.box_cmd("install", "plex", "--claim-stdin", stdin="not a token\n")[0], 2)
        rc, jid, _ = self.box_cmd("install", "plex", "--claim-stdin", stdin="claim-AbCdEf123456\n")
        self.assertEqual(rc, 0)
        spec = os.path.join(self.state, "jobs", jid + ".spec")
        self.assertEqual(os.stat(spec).st_mode & 0o777, 0o600)
        self.run_job(jid)
        self.assertIn("claim was claim-AbCdEf123456", self.log(jid))
        self.assertFalse(os.path.exists(spec))                # the token doesn't stay on disk
        self.assertNotIn("claim-AbCdEf123456", json.dumps(self.job(jid)))

    # ------------------------------------------------------------------ remove, keep, restore
    def test_remove_keeps_a_copy_and_restore_puts_it_back(self):
        rc, jid, _ = self.box_cmd("install", "sonarr")
        self.run_job(jid)
        cfg = os.path.join(self.homes, "alice", ".config", "Sonarr", "config.xml")
        with open(cfg, "w") as f:
            f.write("my settings")
        plan = json.loads(self.box_cmd("plan", "remove", "sonarr")[1])
        self.assertEqual([k["path"] for k in plan["keep"]], [os.path.dirname(cfg)])
        self.assertEqual(plan["keep_days"], 14)
        rc, rid, _ = self.box_cmd("remove", "sonarr", "--by", "alice")
        self.assertEqual(rc, 0)
        self.run_job(rid)
        st = self.job(rid)
        self.assertEqual(st["state"], "done", self.log(rid))
        self.assertFalse(os.path.exists(cfg))                 # the remove script deleted it
        self.assertEqual(st["copy"], rid)
        with open(os.path.join(self.state, "copies", rid + ".json")) as f:
            copy = json.load(f)
        self.assertEqual(copy["app"], "sonarr")
        self.assertGreater(copy["expires"] - copy["created"], 13 * 86400)
        stored = copy["paths"][0]["stored"]
        with open(os.path.join(stored, "config.xml")) as f:
            self.assertEqual(f.read(), "my settings")
        self.assertEqual(self.box_cmd("restore", rid)[0], 8)  # not installed again yet
        rc, jid2, _ = self.box_cmd("install", "sonarr")
        self.run_job(jid2)
        with open(cfg) as f:
            self.assertEqual(f.read(), "v1\n")                # the new install's own settings
        rc, out, err = self.box_cmd("restore", rid, "--by", "alice")
        self.assertEqual(rc, 0, err)
        with open(cfg) as f:
            self.assertEqual(f.read(), "my settings")
        with open(os.path.join(self.state, "copies", rid + ".json")) as f:
            self.assertEqual(json.load(f)["restored"]["paths"], [os.path.dirname(cfg)])
        self.assertEqual(self.box_cmd("restore", rid)[0], 3)  # only once
        # what the new install had made went into the copy, and discard removes the copy for good
        self.assertTrue(any(n.startswith("replaced-") for n in os.listdir(copy["roots"][0])))
        self.assertEqual(self.box_cmd("discard", rid)[0], 0)
        self.assertFalse(os.path.exists(copy["roots"][0]))
        self.assertEqual(self.box_cmd("discard", rid)[0], 3)

    def test_prune_drops_expired_copies(self):
        self.box_cmd("install", "sonarr")
        jid = sorted(os.listdir(os.path.join(self.state, "jobs")))[0].split(".")[0]
        self.run_job(jid)
        rc, rid, _ = self.box_cmd("remove", "sonarr")
        self.run_job(rid)
        cp = os.path.join(self.state, "copies", rid + ".json")
        with open(cp) as f:
            c = json.load(f)
        self.assertEqual(self.box_cmd("prune")[1], "pruned 0")
        c["expires"] = int(time.time()) - 1
        with open(cp, "w") as f:
            json.dump(c, f)
        self.assertEqual(self.box_cmd("prune")[1], "pruned 1")
        self.assertFalse(os.path.exists(cp))
        self.assertFalse(os.path.exists(c["roots"][0]))

    def test_bad_copy_ids(self):
        self.assertEqual(self.box_cmd("restore", "../../etc")[0], 2)
        self.assertEqual(self.box_cmd("discard", "20260101-000000-remove-x")[0], 3)

    # ------------------------------------------------------------------ cancel
    def test_cancel(self):
        rc, jid, _ = self.box_cmd("install", "radarr")
        p = self.run_job(jid, wait=False)
        for _ in range(50):
            if self.job(jid)["state"] == "running" and "fake box" in self.log(jid):
                break
            time.sleep(0.1)
        p.send_signal(signal.SIGTERM)
        p.communicate(timeout=30)
        st = self.job(jid)
        self.assertEqual(st["state"], "cancelled")
        self.assertIn("Remove cleans it up", st["note"])
        self.assertIn("== Cancelled ==", self.log(jid))


if __name__ == "__main__":
    unittest.main(verbosity=2)
