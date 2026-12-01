#!/usr/bin/env python3
# Tests for scripts/panel-disk-collect on a fake filesystem with the real `du`:
#   - the categories never overlap and, with "other", add up exactly to the used space
#   - a file hard-linked into a library is counted once, as a download
#   - a library folder inside a download folder counts as a library, app settings inside a home folder as
#     apps, each once
#   - a config pointing at / or a symlinked config can't make it count the wrong thing
#   - a folder on a filesystem the panel doesn't list (mergerfs, rclone) is never read or counted (a real
#     tmpfs mount when run as root, a faked device number otherwise)
#   - a user's settings or a symlink in their home can't make it measure another user's folders
#   - a category folder inside another (/var/log in /var) isn't listed among the outer one's biggest folders
#   - history keeps one sample per ~2 hours, drops samples older than 90 days, keeps the history of a disk
#     that isn't mounted this time, and gets over a sample written with the clock in the future
# Run: python3 .github/scripts/test-disk-collect.py   (no root needed; as root it also mounts a tmpfs)
import importlib.machinery
import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "..", "scripts", "panel-disk-collect")


def load(fs, base):
    os.environ["SWZ_FS"] = fs
    os.environ["SWZ_DISK_DIR"] = base
    loader = importlib.machinery.SourceFileLoader("panel_disk_collect", SCRIPT)
    spec = importlib.util.spec_from_loader("panel_disk_collect", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def put(path, kib):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(os.urandom(kib * 1024))


def alloc(paths):
    """Bytes in use by the files under paths, each inode once (what du counts)."""
    seen, total = set(), 0
    for top in paths:
        if not os.path.isdir(top):
            st = os.lstat(top)
            if (st.st_dev, st.st_ino) not in seen:
                seen.add((st.st_dev, st.st_ino))
                total += st.st_blocks * 512
            continue
        for root, dirs, files in os.walk(top):
            for name in dirs + files:
                st = os.lstat(os.path.join(root, name))
                if (st.st_dev, st.st_ino) in seen:
                    continue
                seen.add((st.st_dev, st.st_ino))
                total += st.st_blocks * 512
            if root == top:
                st = os.lstat(root)
                if (st.st_dev, st.st_ino) not in seen:
                    seen.add((st.st_dev, st.st_ino))
                    total += st.st_blocks * 512
    return total


class Collect(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="swz-disk-")
        self.fs = os.path.join(self.tmp, "fs")
        self.base = os.path.join(self.tmp, "out")
        F = lambda x: self.fs + x  # noqa: E731
        self.F = F
        put(F("/home/u/torrents/qbittorrent/show/ep1.mkv"), 300)
        put(F("/home/u/torrents/qbittorrent/movie.mkv"), 500)
        put(F("/home/u/dl2/extra.bin"), 64)                                  # from qBittorrent's config
        os.makedirs(F("/home/u/media/tv"))
        os.link(F("/home/u/torrents/qbittorrent/show/ep1.mkv"), F("/home/u/media/tv/ep1.mkv"))   # *arr hard link
        put(F("/home/u/media/tv/copied.mkv"), 200)                           # a real copy: library space
        put(F("/home/u/torrents/qbittorrent/lib/inside.mkv"), 40)           # a library inside downloads
        put(F("/home/u/.config/qBittorrent/qBittorrent.conf"), 0)
        with open(F("/home/u/.config/qBittorrent/qBittorrent.conf"), "w") as f:
            f.write("[BitTorrent]\nSession\\DefaultSavePath=/home/u/dl2\nDownloads\\SavePath=/\n")
        put(F("/home/u/.config/autobrr/autobrr.db"), 24)
        put(F("/home/u/notes/big.iso"), 128)
        put(F("/var/log/syslog"), 32)
        put(F("/var/lib/jellyfin/metadata/x.jpg"), 48)
        put(F("/var/lib/dpkg/status"), 16)
        put(F("/usr/bin/tool"), 80)
        put(F("/opt/Sonarr/Sonarr.dll"), 56)
        put(F("/swapfile"), 100)                                             # outside every folder: "other"
        self.lib = load(self.fs, self.base)
        self.lib.users = lambda: ["u"]
        self.lib.media_dirs = lambda: ["/home/u/media", "/home/u/torrents/qbittorrent/lib"]
        self.lib.mounts = lambda: ["/"]
        self.counted = alloc([F("/home"), F("/var"), F("/usr"), F("/opt")])
        self.overhead = 7 * 1024 * 1024
        self.used = self.counted + alloc([F("/swapfile")]) + self.overhead
        self.lib.usage = lambda m: (10 * self.used, self.used, 9 * self.used)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def cats(self, out):
        return {c["key"]: c for c in out["mounts"]["/"]["cats"]}

    def test_categories_add_up_and_never_overlap(self):
        out = self.lib.scan(["/"])
        m = out["mounts"]["/"]
        c = self.cats(out)
        total = sum(x["bytes"] for x in m["cats"])
        self.assertEqual(total, self.counted, "every file under the scanned folders counted exactly once")
        self.assertEqual(total + m["other"], m["used"])
        self.assertFalse(m["over"])
        F = self.F
        lib = alloc([F("/home/u/torrents/qbittorrent/lib")])
        # downloads: torrents + dl2 from the config, minus the folder inside it that a library uses
        self.assertEqual(c["downloads"]["bytes"], alloc([F("/home/u/torrents"), F("/home/u/dl2")]) - lib)
        # libraries: the real copy and the library folder inside downloads; the hard-linked episode is a download
        self.assertEqual(c["media"]["bytes"], alloc([F("/home/u/media")]) - alloc([F("/home/u/media/tv/ep1.mkv")]) + lib)
        self.assertEqual(c["mediadata"]["bytes"], alloc([F("/var/lib/jellyfin")]))
        self.assertEqual(c["apps"]["bytes"], alloc([F("/opt"), F("/home/u/.config")]))
        self.assertEqual(c["logs"]["bytes"], alloc([F("/var/log")]))
        self.assertGreaterEqual(c["homes"]["bytes"], alloc([F("/home/u/notes")]))
        self.assertGreaterEqual(c["system"]["bytes"], alloc([F("/usr"), F("/var/lib/dpkg")]))
        # "/" from the config was refused (it would have claimed everything)
        self.assertNotIn("/", [x["path"] for x in c["downloads"]["paths"]])
        # paths shown as on the server, not the test root
        self.assertTrue(all(x["path"].startswith("/home/u/") for x in c["downloads"]["top"]))
        self.assertEqual(c["downloads"]["top"][0]["path"], "/home/u/torrents/qbittorrent")
        st = os.stat(os.path.join(self.base, "disk-usage.json"))
        self.assertEqual(st.st_mode & 0o777, 0o640)

    def test_symlinked_config_is_not_read(self):
        secret = os.path.join(self.tmp, "secret.conf")
        with open(secret, "w") as f:
            f.write("Session\\DefaultSavePath=/var/lib/jellyfin\n")
        conf = self.F("/home/u/.config/qBittorrent/qBittorrent.conf")
        os.unlink(conf)
        os.symlink(secret, conf)
        c = self.cats(self.lib.scan(["/"]))
        self.assertNotIn("/var/lib/jellyfin", [x["path"] for x in c["downloads"]["paths"]])
        self.assertIn("/var/lib/jellyfin", [x["path"] for x in c["mediadata"]["paths"]])

    def test_order_puts_inner_folders_first(self):
        order = self.lib.du_order([("downloads", "/a/t"), ("media", "/a/t/lib"), ("homes", "/a"), ("apps", "/a/.config"),
                                   ("system", "/v"), ("logs", "/v/log")])
        pos = {path: i for i, (_, path) in enumerate(order)}
        self.assertLess(pos["/a/t/lib"], pos["/a/t"])
        self.assertLess(pos["/a/.config"], pos["/a"])
        self.assertLess(pos["/a/t"], pos["/a"])
        self.assertLess(pos["/v/log"], pos["/v"])

    def test_history_spacing_and_age(self):
        t = int(time.time())
        hist = os.path.join(self.base, "disk-history.json")
        os.makedirs(self.base, exist_ok=True)
        with open(hist, "w") as f:
            json.dump({"mounts": {"/": [[t - 100 * 86400, 1, 2, 1], [t - 3 * 3600, 5, 10, 5]]}}, f)
        pts = self.lib.record_history(["/"], t)["/"]
        self.assertEqual([p[0] for p in pts], [t - 3 * 3600, t])          # 100-day-old sample dropped
        pts = self.lib.record_history(["/"], t + 600)["/"]
        self.assertEqual(len(pts), 2)                                      # too soon for another sample
        pts = self.lib.record_history(["/"], t + 2 * 3600)["/"]
        self.assertEqual(len(pts), 3)
        self.assertEqual(pts[-1][1:], [self.used, 10 * self.used, 9 * self.used])

    def test_history_of_a_missing_disk_is_kept(self):
        t = int(time.time())
        hist = os.path.join(self.base, "disk-history.json")
        os.makedirs(self.base, exist_ok=True)
        with open(hist, "w") as f:
            json.dump({"mounts": {"/": [[t - 3 * 3600, 5, 10, 5]], "/mnt/usb": [[t - 5 * 86400, 1, 2, 1]],
                                  "/mnt/gone": [[t - 95 * 86400, 1, 2, 1]]}}, f)
        out = self.lib.record_history(["/"], t)                            # /mnt/usb didn't mount this time
        self.assertEqual(out["/mnt/usb"], [[t - 5 * 86400, 1, 2, 1]])
        self.assertNotIn("/mnt/gone", out)                                 # nothing left within 90 days
        out = self.lib.record_history([], t + 3 * 3600)                    # /proc/mounts unreadable
        self.assertEqual(sorted(out), ["/", "/mnt/usb"])
        self.assertEqual(len(out["/"]), 2)
        out = self.lib.record_history(["/"], t + 86 * 86400)               # ages out like any other sample
        self.assertNotIn("/mnt/usb", out)

    def test_history_after_the_clock_was_in_the_future(self):
        t = int(time.time())
        hist = os.path.join(self.base, "disk-history.json")
        os.makedirs(self.base, exist_ok=True)
        with open(hist, "w") as f:
            json.dump({"mounts": {"/": [[t - 3 * 3600, 5, 10, 5], [t + 400 * 86400, 5, 10, 5]]}}, f)
        pts = self.lib.record_history(["/"], t)["/"]
        self.assertEqual([p[0] for p in pts], [t - 3 * 3600, t])
        pts = self.lib.record_history(["/"], t + 2 * 3600)["/"]
        self.assertEqual(len(pts), 3)

    def test_scan_time_in_the_future_rescans(self):
        os.makedirs(self.base, exist_ok=True)
        with open(os.path.join(self.base, "disk-usage.json"), "w") as f:
            json.dump({"scanned": int(time.time()) + 400 * 86400}, f)
        self.lib.main([])
        with open(os.path.join(self.base, "disk-usage.json")) as f:
            self.assertLessEqual(json.load(f)["scanned"], int(time.time()))

    def test_category_folder_not_in_another_ones_top_list(self):
        c = self.cats(self.lib.scan(["/"]))
        self.assertNotIn("/var/log", [x["path"] for x in c["system"]["top"]])
        self.assertIn("/var/lib", [x["path"] for x in c["system"]["top"]])
        self.assertLessEqual(sum(x["bytes"] for x in c["system"]["top"]), c["system"]["bytes"])
        self.assertNotIn("/home/u/torrents/qbittorrent/lib", [x["path"] for x in c["downloads"]["top"]])

    # ---- folders on a filesystem the panel doesn't list
    def pool(self):
        put(self.F("/mnt/pool/tv/show.mkv"), 256)
        self.lib.media_dirs = lambda: ["/home/u/media", "/home/u/torrents/qbittorrent/lib", "/mnt/pool/tv"]
        seen = []
        real_du = self.lib.run_du
        self.lib.run_du = lambda paths: seen.extend(paths) or real_du(paths)
        return seen

    def check_pool_left_out(self, seen):
        c = self.cats(self.lib.scan(["/"]))
        self.assertNotIn("/mnt/pool/tv", [x["path"] for x in c["media"]["paths"]])
        self.assertFalse([x for x in seen if "/mnt/pool" in x], "du never reads the other filesystem")
        self.assertEqual(sum(x["bytes"] for x in self.lib.scan(["/"])["mounts"]["/"]["cats"]), self.counted)

    def test_other_filesystem_left_out(self):
        seen = self.pool()
        pool, real_dev = self.F("/mnt/pool"), self.lib.dev_of
        self.lib.dev_of = lambda path: 4242 if path.startswith(pool) else real_dev(path)
        self.check_pool_left_out(seen)

    @unittest.skipUnless(os.geteuid() == 0, "mounting a tmpfs needs root")
    def test_other_filesystem_left_out_real_mount(self):
        seen = self.pool()
        os.makedirs(self.F("/mnt/fuse"))
        if subprocess.run(["mount", "-t", "tmpfs", "-o", "size=8m", "swz-test", self.F("/mnt/fuse")]).returncode:
            self.skipTest("can't mount a tmpfs here")
        self.addCleanup(subprocess.run, ["umount", self.F("/mnt/fuse")])
        put(self.F("/mnt/fuse/tv/show.mkv"), 512)
        self.lib.media_dirs = lambda: ["/home/u/media", "/home/u/torrents/qbittorrent/lib", "/mnt/fuse/tv"]
        c = self.cats(self.lib.scan(["/"]))
        self.assertNotIn("/mnt/fuse/tv", [x["path"] for x in c["media"]["paths"]])
        self.assertFalse([x for x in seen if "/mnt/fuse" in x], "du never reads the other filesystem")

    # ---- another user's folders
    def test_other_users_folders_refused(self):
        F = self.F
        put(F("/home/other/private/secret-show/ep.mkv"), 32)
        put(F("/root/x/key.bin"), 16)
        os.symlink(F("/home/other/private"), F("/home/u/Downloads"))      # the symlink trick
        os.symlink(F("/root/x"), F("/home/u/.local"))
        with open(F("/home/u/.config/qBittorrent/qBittorrent.conf"), "a") as f:
            f.write("Session\\TempPath=/root/x\nDownloads\\TempPath=/home/other/private/secret-show\n")
        self.lib.uid_of = lambda u: 54321                                  # owns none of these
        out = self.lib.scan(["/"])
        c = self.cats(out)
        for key in ("downloads", "apps"):
            shown = [x["path"] for x in c[key]["paths"] + c[key]["top"]]
            self.assertFalse([x for x in shown if x.startswith(("/home/other", "/root"))], (key, shown))
        self.assertNotIn("/home/other/private", json.dumps(out))
        self.assertIn("/home/u/dl2", [x["path"] for x in c["downloads"]["paths"]])   # their own still counts

    def test_folder_the_user_owns_outside_home(self):
        put(self.F("/mnt/data/downloads/a.mkv"), 64)
        with open(self.F("/home/u/.config/qBittorrent/qBittorrent.conf"), "a") as f:
            f.write("Session\\TempPath=/mnt/data/downloads\n")
        self.lib.uid_of = lambda u: os.getuid() or 54321
        if os.getuid() == 0:
            os.chown(self.F("/mnt/data/downloads"), 54321, 54321)
        c = self.cats(self.lib.scan(["/"]))
        self.assertIn("/mnt/data/downloads", [x["path"] for x in c["downloads"]["paths"]])
        self.lib.uid_of = lambda u: 54322
        c = self.cats(self.lib.scan(["/"]))
        self.assertNotIn("/mnt/data/downloads", [x["path"] for x in c["downloads"]["paths"]])


if __name__ == "__main__":
    unittest.main(verbosity=2)
