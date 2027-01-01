#!/usr/bin/env python3
# Tests for scripts/panel-metrics-collect (no root needed), on a fake /proc and /sys (SWZ_ROOT) and a fake clock:
#   - one reading's maths: CPU split and total (as the panel counts it), memory as the panel shows it, the
#     default-route interface's bytes, whole physical disks only (no partitions, loop, md, dm, hidden NVMe paths)
#   - roll-ups: 1-minute, 1-hour and 1-day means and maxes exactly right, a bucket only once it has closed,
#     and one left half-done by a crash worked out again from `raw` by the next start
#   - keep times: raw 48 h, m1 30 days, h1 400 days, d1 for good; per-app 8 days, 400 days, for good
#   - per-app use from a fake /sys/fs/cgroup: CPU % and memory less file cache per minute, only units at or over
#     the cut-off (0.5 % CPU or 50 MiB), a restart within the minute no spike, hours and days counting the quiet
#     minutes as nothing, minute rows kept while the database is busy, the tables added to an older database
#   - counters going backwards (reset/wrap) skip that reading only; idle/iowait stepping back doesn't
#   - the default route moving to another interface is followed; meta.iface follows it
#   - the clock jumping back and forward: rows from the wrong clock dropped, roll-ups carry on, rates unaffected
#   - the database deleted, replaced, damaged, busy, or from another version
#   - schema, meta, journal mode and file mode
#   - a short real run against this machine's /proc: rows written, SIGTERM writes what's in memory, and what it
#     costs in CPU time
import importlib.machinery
import importlib.util
import os
import shutil
import signal
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "..", "scripts", "panel-metrics-collect")
FAKE = tempfile.mkdtemp(prefix="swz-metrics-root.")
os.environ["SWZ_ROOT"] = FAKE


def load():
    loader = importlib.machinery.SourceFileLoader("panel_metrics_collect", SCRIPT)
    spec = importlib.util.spec_from_loader("panel_metrics_collect", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


mc = load()
T0 = 1767225600          # 2026-01-01 00:00:00 UTC, a day, hour and minute boundary


def put(rel, text):
    path = os.path.join(FAKE, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)


class Box:
    """A fake machine: counters in /proc, disks in /sys/block."""

    def __init__(self):
        shutil.rmtree(FAKE, ignore_errors=True)
        os.makedirs(FAKE)
        self.cpu = [1000, 100, 500, 10000, 200, 10, 10, 0]
        self.running, self.blocked = 3, 1
        self.load = (0.5, 0.4, 0.3)
        self.net = {"lo": [999, 999], "eth0": [10000, 20000], "eth1": [500, 700]}
        self.route = "eth0"
        self.disks = {"sda": [1000, 2000], "sda1": [900, 1900], "nvme0n1": [100, 200], "nvme0c0n1": [100, 200],
                      "loop0": [50, 50], "md0": [800, 800], "dm-0": [700, 700], "sr0": [5, 0]}
        for name, dev, hidden in (("sda", True, None), ("nvme0n1", True, "0"), ("nvme0c0n1", True, "1"),
                                  ("loop0", False, None), ("md0", False, None), ("dm-0", False, None),
                                  ("sr0", True, None)):
            d = os.path.join(FAKE, "sys", "block", name)
            os.makedirs(os.path.join(d, "device") if dev else d)
            if hidden is not None:
                put("sys/block/{}/hidden".format(name), hidden + "\n")
        # per-service use, as systemd keeps it under /sys/fs/cgroup: [cpu.stat usage_usec, memory.current, file cache]
        MiB = 1024 * 1024
        self.units = {"system.slice/qbittorrent@alice.service": [5000000, 300 * MiB, 100 * MiB],
                      "system.slice/cron.service": [100000, 2 * MiB, 1 * MiB],
                      "user.slice/user-1000.slice": [0, 20 * MiB, 10 * MiB]}
        self.unit_cpu = {"system.slice/qbittorrent@alice.service": 1000000}    # usec of CPU per 5-second step
        self.write()

    def write(self):
        cg = os.path.join(FAKE, "sys", "fs", "cgroup")
        shutil.rmtree(cg, ignore_errors=True)
        for rel, (usec, cur, cache) in self.units.items():
            put("sys/fs/cgroup/{}/cpu.stat".format(rel), "usage_usec {}\nuser_usec 0\nsystem_usec 0\n".format(usec))
            put("sys/fs/cgroup/{}/memory.current".format(rel), "{}\n".format(cur))
            put("sys/fs/cgroup/{}/memory.stat".format(rel), "anon {}\nfile {}\nkernel 0\n".format(cur - cache, cache))
        put("proc/stat", "cpu  {} 0 0\ncpu0 1 1 1 1 1 1 1 1 0 0\ncpu1 1 1 1 1 1 1 1 1 0 0\nintr 12345\n"
            "procs_running {}\nprocs_blocked {}\n".format(" ".join(map(str, self.cpu)), self.running, self.blocked))
        put("proc/meminfo", "MemTotal:        1000 kB\nMemFree:          100 kB\nMemAvailable:     600 kB\n"
            "Buffers:           50 kB\nCached:           200 kB\nSwapCached:         0 kB\nShmem:             10 kB\n"
            "SReclaimable:      30 kB\nSwapTotal:        100 kB\nSwapFree:          40 kB\n")
        put("proc/loadavg", "{} {} {} 2/300 4242\n".format(*self.load))
        put("proc/net/dev", "Inter-|   Receive   |  Transmit\n face |bytes    packets|bytes\n" + "".join(
            "  {}: {} 0 0 0 0 0 0 0 {} 0 0 0 0 0 0 0\n".format(n, rx, tx) for n, (rx, tx) in self.net.items()))
        put("proc/net/route", "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\n" +
            ("{}\t00000000\t0102A8C0\t0003\t0\t0\t0\t00000000\t0\t0\t0\n".format(self.route) if self.route else "") +
            "eth0\t0002A8C0\t00000000\t0001\t0\t0\t0\t00FFFFFF\t0\t0\t0\n")
        put("proc/diskstats", "".join("   8 0 {} 1 0 {} 0 1 0 {} 0 0 0 0\n".format(n, r, w)
                                      for n, (r, w) in self.disks.items()))

    def step(self, cpu=(100, 10, 50, 300, 20, 5, 5, 10), rx=5000, tx=1000, sda=(10, 20), nvme=(20, 40)):
        self.cpu = [a + b for a, b in zip(self.cpu, cpu)]
        self.net[self.route or "eth0"][0] += rx
        self.net[self.route or "eth0"][1] += tx
        # partitions, loop, md, dm and multipath paths move too: none of it may be counted
        for name in ("sda1", "loop0", "md0", "dm-0", "nvme0c0n1"):
            self.disks[name][0] += 1000
            self.disks[name][1] += 1000
        self.disks["sda"][0] += sda[0]
        self.disks["sda"][1] += sda[1]
        self.disks["nvme0n1"][0] += nvme[0]
        self.disks["nvme0n1"][1] += nvme[1]
        for rel, usec in self.unit_cpu.items():
            if rel in self.units:
                self.units[rel][0] += usec
        self.write()


class Clock:
    def __init__(self, t):
        self.t, self.m = float(t), 1000.0

    def wall(self):
        return self.t

    def mono(self):
        return self.m

    def go(self, s, wall=None):
        self.m += s
        self.t = self.t + s if wall is None else wall


def rows(path, table, cols="*"):
    con = sqlite3.connect(path)
    try:
        return con.execute("SELECT {} FROM {} ORDER BY t".format(cols, table)).fetchall()
    finally:
        con.close()


class Base(unittest.TestCase):
    def setUp(self):
        self.box = Box()
        self.dir = tempfile.mkdtemp(prefix="swz-metrics-db.")
        self.db = os.path.join(self.dir, "metrics.sqlite3")
        self.clock = Clock(T0)
        self.c = self.new()

    def tearDown(self):
        self.c.close()
        shutil.rmtree(self.dir, ignore_errors=True)

    def new(self):
        return mc.Collector(self.dir, clock=self.clock.wall, mono=self.clock.mono)

    def run_for(self, seconds, c=None, **step):
        """Readings every 5 s for `seconds`, flushing like the service does."""
        c = c or self.c
        for _ in range(int(seconds // 5)):
            self.clock.go(5)
            self.box.step(**step)
            c.tick()


class OneReading(Base):
    def test_maths(self):
        self.c.sample()
        self.clock.go(5)
        self.box.step()
        r = self.c.sample()
        # CPU deltas: user 100 nice 10 system 50 idle 300 iowait 20 irq 5 softirq 5 steal 10 = 500
        self.assertEqual((r["cpu_user"], r["cpu_system"], r["cpu_iowait"], r["cpu_steal"], r["cpu_other"]),
                         (20.0, 10.0, 4.0, 2.0, 4.0))
        self.assertEqual(r["cpu_total"], 36.0)            # (500 - idle 300 - iowait 20) / 500, like the panel
        self.assertEqual(r["cpu_total_max"], 36.0)
        self.assertEqual((r["load1"], r["load5"], r["load15"]), (0.5, 0.4, 0.3))
        self.assertEqual((r["mem_total"], r["mem_used"], r["mem_available"]), (1024000, 409600, 614400))
        self.assertEqual((r["mem_cached"], r["mem_buffers"]), ((200 + 30 - 10) * 1024, 50 * 1024))
        self.assertEqual((r["swap_total"], r["swap_used"]), (102400, 61440))
        self.assertEqual((r["net_rx"], r["net_tx"], r["net_rx_max"]), (1000.0, 200.0, 1000.0))
        # sda + nvme0n1 only: (10 + 20) and (20 + 40) sectors of 512 bytes over 5 s
        self.assertEqual((r["disk_read"], r["disk_write"]), (30 * 512 / 5, 60 * 512 / 5))
        self.assertEqual((r["procs_running"], r["procs_blocked"]), (2, 1))   # minus the collector itself
        self.assertEqual(r["t"], T0 + 5)
        self.assertEqual(self.c.ncpu, 2)
        self.assertEqual(mc.physical_disks(), {"sda", "nvme0n1", })

    def test_first_reading_has_no_row(self):
        self.assertIsNone(self.c.sample())
        self.assertEqual(self.c.buf, [])

    def test_ipv6_only_and_no_route(self):
        self.assertEqual(mc.default_iface("Iface\tDestination\n", "0" * 32 + " 00 " + "0" * 32 + " 00 " + "0" * 32 +
                                          " 00000400 00000001 00000000 00000003 ens3\n", {}), "ens3")
        self.assertEqual(mc.default_iface("", "", {"lo": (9, 9), "a": (1, 1), "b": (5, 5)}), "b")
        self.assertIsNone(mc.default_iface("", "", {"lo": (9, 9)}))


class Rollups(Base):
    def test_minute_hour_day_means_and_maxes(self):
        B = T0 - 7200                             # two hours before midnight: an hour and a day close soon
        self.clock.t = B
        self.c.sample()
        # first minute: CPU total alternates 36 % and 0 % (all idle) -> mean 18, max 36
        busy = (100, 10, 50, 300, 20, 5, 5, 10)
        idle = (0, 0, 0, 500, 0, 0, 0, 0)
        for i in range(12):
            self.clock.go(5)
            self.box.step(cpu=busy if i % 2 == 0 else idle, rx=5000 * (i + 1))
            self.c.tick()
        self.c.flush()
        # the minute B..B+60 holds readings stamped B+5..B+55 (B+60 opens the next one): 11 readings
        m1 = rows(self.db, "m1", "t, cpu_total, cpu_total_max, net_rx, net_rx_max")
        self.assertEqual(len(m1), 1)
        t, mean, mx, rx, rxmax = m1[0]
        self.assertEqual(t, B)
        exp = [36.0 if i % 2 == 0 else 0.0 for i in range(11)]
        self.assertAlmostEqual(mean, round(sum(exp) / 11, 2))
        self.assertEqual(mx, 36.0)
        self.assertAlmostEqual(rx, round(sum(1000.0 * (i + 1) for i in range(11)) / 11, 2))
        self.assertEqual(rxmax, 11000.0)
        self.assertEqual(rows(self.db, "h1"), [])          # the hour hasn't closed
        # past two hours and midnight: an hour's and a day's mean is the mean of all their 5-second readings
        self.run_for(7200 + 60, cpu=busy, rx=0)
        self.c.flush()
        con = sqlite3.connect(self.db)
        want = con.execute("SELECT ROUND(AVG(cpu_total), 2), MAX(cpu_total_max), ROUND(AVG(net_rx), 2) "
                           "FROM raw WHERE t >= ? AND t < ?", (B, B + 3600)).fetchone()
        got = con.execute("SELECT cpu_total, cpu_total_max, net_rx FROM h1 WHERE t = ?", (B,)).fetchone()
        day = T0 - 86400
        dwant = con.execute("SELECT ROUND(AVG(cpu_total), 2), MAX(disk_read_max), ROUND(AVG(mem_used), 2) "
                            "FROM raw WHERE t >= ? AND t < ?", (day, T0)).fetchone()
        dgot = con.execute("SELECT cpu_total, disk_read_max, mem_used FROM d1 WHERE t = ?", (day,)).fetchone()
        h1 = dict(con.execute("SELECT t, cpu_total FROM h1"))
        m1n = con.execute("SELECT COUNT(*) FROM m1").fetchone()[0]
        d1n = con.execute("SELECT COUNT(*) FROM d1").fetchone()[0]
        con.close()
        self.assertEqual(got, want)
        self.assertLess(got[0], 36.0)              # the alternating first minute is in it
        self.assertEqual(dgot, dwant)
        self.assertEqual((sorted(h1), h1[B + 3600]), ([B, B + 3600], 36.0))
        self.assertEqual(m1n, 2 * 60 + 2)          # B .. B+7260, every closed minute once
        self.assertEqual(d1n, 1)                   # today hasn't closed

    def test_half_done_bucket_after_a_crash(self):
        self.c.sample()
        self.run_for(30)                          # T0+5..T0+30 written (one flush every 15 s)
        self.c.flush()
        self.c.close()                            # "crash": no roll-up of the open minute
        self.assertEqual(rows(self.db, "m1"), [])
        self.clock.go(600)                        # back ten minutes later, new process
        c2 = self.new()
        try:
            c2.sample()
            self.run_for(10, c=c2)
            c2.flush()
            m1 = rows(self.db, "m1", "t")
            self.assertEqual([r[0] for r in m1], [T0])          # the crashed minute, from what raw had
            con = sqlite3.connect(self.db)
            n = con.execute("SELECT COUNT(*) FROM raw WHERE t >= ? AND t < ?", (T0, T0 + 60)).fetchone()[0]
            con.close()
            self.assertEqual(n, 6)
        finally:
            c2.close()


def app_rows(path, table):
    con = sqlite3.connect(path)
    try:
        return con.execute("SELECT t, unit, cpu, cpu_max, mem, mem_max FROM {} ORDER BY t, unit".format(table)).fetchall()
    finally:
        con.close()


MiB = 1024 * 1024


class Apps(Base):
    def test_a_busy_service_gets_a_minute_row(self):
        self.c.sample()
        self.run_for(60)                          # readings at T0+5 .. T0+60: the minute T0 closes at T0+60
        self.c.flush()
        # 1 s of CPU every 5 s on 2 CPUs = 10 %; memory 300 MiB held, 100 MiB of it file cache -> 200 MiB
        self.assertEqual(app_rows(self.db, "app_m1"),
                         [(T0, "system.slice/qbittorrent@alice.service", 10.0, 10.0, 200 * MiB, 200 * MiB)])

    def test_only_busy_units_get_rows(self):
        cron, user = "system.slice/cron.service", "user.slice/user-1000.slice"
        self.box.units["system.slice/nginx.service"] = [0, 60 * MiB, 20 * MiB]      # 40 MiB of its own: quiet
        self.box.unit_cpu = {cron: 50000}          # 0.05 s every 5 s on 2 CPUs = 0.5 %, just at the cut-off
        self.box.units[user][1:] = [60 * MiB, 10 * MiB]                           # 50 MiB, just at the cut-off
        self.box.write()
        self.c.sample()
        self.run_for(60)
        self.c.flush()
        got = {r[1]: (r[2], r[4]) for r in app_rows(self.db, "app_m1")}
        self.assertEqual(got, {cron: (0.5, 1 * MiB), user: (0.0, 50 * MiB),
                               "system.slice/qbittorrent@alice.service": (0.0, 200 * MiB)})   # idle but holding RAM

    def test_an_instance_in_its_template_slice_keeps_its_plain_name(self):
        # systemd runs qbittorrent@bob.service in system.slice/system-qbittorrent.slice unless the unit sets Slice=
        nested = "system.slice/system-qbittorrent.slice/qbittorrent@bob.service"
        self.box.units[nested] = [0, 120 * MiB, 20 * MiB]
        self.box.unit_cpu[nested] = 500000        # 0.5 s every 5 s on 2 CPUs = 5 %
        self.box.write()
        self.c.sample()
        self.run_for(60)
        self.c.flush()
        got = {r[1]: (r[2], r[4]) for r in app_rows(self.db, "app_m1")}
        self.assertEqual(got.get("system.slice/qbittorrent@bob.service"), (5.0, 100 * MiB))
        self.assertNotIn(nested, got)

    def test_a_restart_in_the_minute_is_no_spike(self):
        qb = "system.slice/qbittorrent@alice.service"
        self.c.sample()
        self.run_for(30)                          # readings T0+5 .. T0+30 at 10 %
        self.box.units[qb][0] = 200000            # restarted: its counter starts again from nothing
        self.box.write()
        self.run_for(30)                          # T0+35 (the reading across the restart) .. T0+60
        self.c.flush()
        (t, unit, cpu, cpu_max, _, _), = app_rows(self.db, "app_m1")
        # 11 readings in the minute: 10 at 10 % and the one across the restart, which counts as none
        self.assertEqual((cpu, cpu_max), (round(100.0 / 11, 2), 10.0))

    def test_hour_and_day_count_the_minutes_an_app_wasnt_busy(self):
        qb = "system.slice/qbittorrent@alice.service"
        B = T0 - 7200                             # two hours of readings, then midnight closes the day
        self.clock.t = B
        self.c.sample()
        self.run_for(1795)                        # qBittorrent at 10 % and 200 MiB for the first 30 minutes
        del self.box.units[qb]                    # then it's removed
        self.box.write()
        self.run_for(7200 - 1795 + 60)
        self.c.flush()
        # the hour: 30 busy minutes out of 60 -> 5 %, 100 MiB; the day holds 120 minutes of readings -> 2.5 %, 50 MiB
        self.assertEqual(app_rows(self.db, "app_h1"), [(B, qb, 5.0, 10.0, 100 * MiB, 200 * MiB)])
        self.assertEqual(app_rows(self.db, "app_d1"), [(T0 - 86400, qb, 2.5, 10.0, 50 * MiB, 200 * MiB)])

    def test_a_busy_database_keeps_the_minute_rows(self):
        self.c.sample()
        self.run_for(5)
        self.c.flush()
        connect = sqlite3.connect
        blocker = sqlite3.connect(self.db, isolation_level=None)
        blocker.execute("BEGIN EXCLUSIVE")        # the panel holding the database while the minute closes
        try:
            sqlite3.connect = lambda *a, **k: connect(*a, **dict(k, timeout=0.1))
            self.c.close()
            self.run_for(60)
            self.assertFalse(self.c.flush())
        finally:
            sqlite3.connect = connect
            blocker.execute("ROLLBACK")
            blocker.close()
        self.assertTrue(self.c.flush())
        self.assertEqual([r[:3] for r in app_rows(self.db, "app_m1")],
                         [(T0, "system.slice/qbittorrent@alice.service", 10.0)])


    def test_a_restart_after_a_step_back_keeps_stored_minutes(self):
        qb = "system.slice/qbittorrent@alice.service"
        self.c.sample()
        self.run_for(120)                         # minutes T0 and T0+60 stored at 10 %
        self.c.flush()
        self.c.close()
        before = app_rows(self.db, "app_m1")
        self.clock.go(5, wall=T0 + 90)            # restarted after the clock stepped back 30 s, qBittorrent idle
        self.box.unit_cpu = {}
        self.c = self.new()
        self.c.sample()
        self.run_for(40)                          # the reading before the database is open falls in minute T0+60
        self.c.flush()
        after = [r for r in app_rows(self.db, "app_m1") if r[0] <= T0 + 60]
        self.assertEqual(after, before)
        self.assertEqual({r[2] for r in after if r[1] == qb}, {10.0})

    def test_a_restart_after_a_step_back_adds_no_row_for_a_quiet_unit(self):
        nginx = "system.slice/nginx.service"
        self.box.units[nginx] = [0, 40 * MiB, 0]  # quiet: no row in the minutes already stored
        self.box.write()
        self.c.sample()
        self.run_for(120)
        self.c.flush()
        self.c.close()
        self.clock.go(5, wall=T0 + 90)            # restarted after the clock stepped back 30 s
        self.box.units[nginx][1] = 80 * MiB       # busy now
        self.box.write()
        self.c = self.new()
        self.c.sample()
        self.run_for(40)                          # the reading before the database is open falls in minute T0+60
        self.c.flush()
        self.assertEqual([r[0] for r in app_rows(self.db, "app_m1") if r[1] == nginx and r[0] <= T0 + 60], [])
        self.run_for(60)                          # past the newest stored reading: it counts again
        self.c.flush()
        self.assertTrue([r for r in app_rows(self.db, "app_m1") if r[1] == nginx and r[0] > T0 + 60])

    def test_a_restart_after_a_step_back_with_the_database_busy_adds_no_row_for_a_quiet_unit(self):
        nginx = "system.slice/nginx.service"
        self.box.units[nginx] = [0, 40 * MiB, 0]  # quiet in the minutes already stored
        self.box.write()
        self.c.sample()
        self.run_for(120)
        self.c.flush()
        self.c.close()
        self.clock.go(5, wall=T0 + 90)            # restarted after the clock stepped back 30 s...
        self.box.units[nginx][1] = 80 * MiB
        self.box.write()
        connect = sqlite3.connect
        blocker = sqlite3.connect(self.db, isolation_level=None)
        blocker.execute("BEGIN EXCLUSIVE")        # ...with the database busy until past the newest stored reading
        try:
            sqlite3.connect = lambda *a, **k: connect(*a, **dict(k, timeout=0.1))
            self.c = self.new()
            self.c.sample()
            self.run_for(60)
        finally:
            sqlite3.connect = connect
            blocker.execute("ROLLBACK")
            blocker.close()
        self.assertTrue(self.c.flush())
        self.assertEqual([r[0] for r in app_rows(self.db, "app_m1") if r[1] == nginx and r[0] <= T0 + 60], [])
        self.run_for(120)                         # minute T0+180 closes: it counts again
        self.c.flush()
        self.assertTrue([r for r in app_rows(self.db, "app_m1") if r[1] == nginx and r[0] > T0 + 120])

    def test_a_long_busy_spell_keeps_every_units_minutes(self):
        for i in range(150):                      # a box with many busy containers
            self.box.units["system.slice/docker-{:04d}.scope".format(i)] = [0, 60 * MiB, 0]
        self.box.write()
        self.c.sample()
        for _ in range(8 * 12):                   # eight minutes with the database out of reach
            self.clock.go(5)
            self.box.step()
            self.c.sample()
        self.c.flush()
        self.assertEqual(len(app_rows(self.db, "app_m1")), 8 * 151)

    def test_waiting_minutes_survive_the_clock_jumping_ahead_and_back(self):
        self.c.sample()
        self.run_for(5)
        self.c.flush()
        connect = sqlite3.connect
        blocker = sqlite3.connect(self.db, isolation_level=None)
        blocker.execute("BEGIN EXCLUSIVE")        # the database out of reach the whole time
        try:
            sqlite3.connect = lambda *a, **k: connect(*a, **dict(k, timeout=0.1))
            self.c.close()
            self.run_for(120)                     # minutes T0 and T0+60 waiting
            good = self.clock.t
            self.clock.go(5, wall=good + 2 * 86400)
            self.run_for(120)                     # two minutes with the clock two days ahead
            self.clock.go(5, wall=good + 5)       # NTP puts it right
            self.run_for(120)
        finally:
            sqlite3.connect = connect
            blocker.execute("ROLLBACK")
            blocker.close()
        self.assertTrue(self.c.flush())
        kept = {r[0] for r in app_rows(self.db, "app_m1")}
        self.assertTrue({T0, T0 + 60} <= kept, kept)

    def test_a_per_app_start_written_with_the_clock_ahead_is_put_right(self):
        self.c.close()
        self.clock.go(1, wall=T0 + 3 * 86400)     # first start with the RTC three days ahead
        self.c = self.new()
        self.c.sample()
        self.run_for(60)
        self.c.flush()
        self.clock.go(5, wall=T0 + 60)            # NTP puts it right
        self.c.sample()
        self.run_for(120)
        self.c.flush()
        con = sqlite3.connect(self.db)
        since = int(con.execute("SELECT v FROM meta WHERE k = 'apps_since'").fetchone()[0])
        con.close()
        self.assertLessEqual(since, self.clock.t)


class Retention(Base):
    def test_keep_times(self):
        self.c.sample()
        self.run_for(5)
        self.c.flush()
        now = T0 + 5
        con = sqlite3.connect(self.db)
        for table, ages in (("raw", (48 * 3600 - 60, 48 * 3600 + 60)), ("m1", (30 * 86400 - 60, 30 * 86400 + 60)),
                            ("h1", (400 * 86400 - 3600, 400 * 86400 + 3600)), ("d1", (3000 * 86400,))):
            for a in ages:
                con.execute("INSERT INTO {} (t, cpu_total) VALUES (?, 1)".format(table), (now - a,))
        con.commit()
        con.close()
        self.clock.go(mc.PRUNE_AFTER, wall=self.clock.t + 60)     # running long enough to trim
        self.box.step()
        self.c.tick()
        self.c.flush()
        con = sqlite3.connect(self.db)
        left = {table: [now - r[0] for r in con.execute("SELECT t FROM {} WHERE cpu_total = 1".format(table))]
                for table in ("raw", "m1", "h1", "d1")}
        con.close()
        self.assertEqual(left, {"raw": [48 * 3600 - 60], "m1": [30 * 86400 - 60], "h1": [400 * 86400 - 3600],
                                "d1": [3000 * 86400]})

    def test_app_keep_times(self):
        self.c.sample()
        self.run_for(5)
        self.c.flush()
        now = T0 + 5
        con = sqlite3.connect(self.db)
        for table, ages in (("app_m1", (8 * 86400 - 60, 8 * 86400 + 60)),
                            ("app_h1", (400 * 86400 - 3600, 400 * 86400 + 3600)), ("app_d1", (3000 * 86400,))):
            for a in ages:
                con.execute("INSERT INTO {} (t, unit, cpu) VALUES (?, 'old.service', 1)".format(table), (now - a,))
        con.commit()
        con.close()
        self.clock.go(mc.PRUNE_AFTER, wall=self.clock.t + 60)
        self.box.step()
        self.c.tick()
        self.c.flush()
        con = sqlite3.connect(self.db)
        left = {table: [now - r[0] for r in con.execute("SELECT t FROM {} WHERE unit = 'old.service'".format(table))]
                for table in ("app_m1", "app_h1", "app_d1")}
        con.close()
        self.assertEqual(left, {"app_m1": [8 * 86400 - 60], "app_h1": [400 * 86400 - 3600], "app_d1": [3000 * 86400]})

    def test_trimmed_at_most_once_a_minute(self):
        self.c.sample()
        self.run_for(5)
        self.clock.m += mc.PRUNE_AFTER
        calls = []
        orig = self.c.prune
        self.c.prune = lambda now: (calls.append(now), orig(now))
        for _ in range(11):                       # 55 seconds of flushes, all within one minute or two
            self.clock.go(5)
            self.box.step()
            self.c.tick()
            self.c.flush()
        self.assertLessEqual(len(calls), 1)
        self.assertTrue(calls, "never trimmed")

    def test_a_clock_days_ahead_at_start_doesnt_trim_recent_readings(self):
        self.c.sample()
        self.run_for(120)
        self.c.flush()
        self.c.close()
        kept = rows(self.db, "raw", "t")
        back_at = self.clock.t
        self.clock.go(1, wall=back_at + 3 * 86400)          # rebooted with the RTC three days ahead
        self.c = self.new()
        self.c.sample()
        self.run_for(60)
        self.c.flush()
        self.clock.go(5, wall=back_at + 60)                 # NTP puts it right
        self.c.sample()
        self.run_for(mc.PRUNE_AFTER + 120)
        self.c.flush()
        now = rows(self.db, "raw", "t")
        self.assertTrue(set(kept) <= set(now), "readings from before the reboot were trimmed")
        self.assertLess(max(t for t, in now), back_at + 3 * 86400 - 3600, "readings from the clock ahead stayed")


class Counters(Base):
    def test_reset_and_wrap_skip_one_reading(self):
        self.c.sample()
        self.clock.go(5)
        self.box.step()
        self.assertIsNotNone(self.c.sample())
        for undo in ("cpu", "net", "disk"):
            self.clock.go(5)
            if undo == "cpu":
                self.box.cpu[0] -= 1000           # user time back: a reset
            else:
                self.box.step()                   # everything else moves on, so only this counter is the reset
                if undo == "net":
                    self.box.net["eth0"][0] = 5   # interface counters reset (or a 32-bit wrap)
                else:
                    self.box.disks["sda"][1] = 0  # disk re-plugged
            self.box.write()
            self.assertIsNone(self.c.sample(), undo)
            self.clock.go(5)
            self.box.step()
            self.assertIsNotNone(self.c.sample(), undo + ": the next reading counts again")

    def test_idle_and_iowait_stepping_back_is_not_a_reset(self):
        self.c.sample()
        self.clock.go(5)
        self.box.step(cpu=(100, 0, 100, -5, -3, 0, 0, 0))
        r = self.c.sample()
        self.assertIsNotNone(r)
        self.assertEqual((r["cpu_total"], r["cpu_iowait"]), (100.0, 0.0))

    def test_long_stall_gives_no_rates(self):
        self.c.sample()
        self.clock.go(3600)
        self.box.step()
        self.assertIsNone(self.c.sample())


class Interface(Base):
    def test_route_moves_to_another_interface(self):
        self.c.sample()
        self.run_for(15)
        self.c.flush()
        con = sqlite3.connect(self.db)
        self.assertEqual(con.execute("SELECT v FROM meta WHERE k='iface'").fetchone()[0], "eth0")
        con.close()
        self.box.route = "eth1"
        self.clock.go(5)
        self.box.step(rx=123456)
        self.assertIsNone(self.c.sample())        # eth0's counter against eth1's: no row
        self.clock.go(5)
        self.box.step(rx=2500)
        r = self.c.sample()
        self.assertEqual(r["net_rx"], 500.0)      # eth1's own bytes
        self.c.flush()
        con = sqlite3.connect(self.db)
        self.assertEqual(con.execute("SELECT v FROM meta WHERE k='iface'").fetchone()[0], "eth1")
        con.close()


    def test_default_route_without_a_gateway(self):
        head = "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\n"
        busy = {"eth0": (10 ** 9, 10 ** 9), "ppp0": (10, 10), "lo": (10 ** 12, 0)}
        tunnel = head + "ppp0\t00000000\t00000000\t0001\t0\t0\t0\t00000000\t0\t0\t0\n"
        self.assertEqual(mc.default_iface(tunnel, "", busy), "ppp0")   # wg0/ppp0: up, no gateway
        down = head + "ppp0\t00000000\t00000000\t0000\t0\t0\t0\t00000000\t0\t0\t0\n"
        self.assertEqual(mc.default_iface(down, "", busy), "eth0")     # not up: the busiest one instead
        subnet = head + "ppp0\t00000000\t00000000\t0001\t0\t0\t0\t00FFFFFF\t0\t0\t0\n"
        self.assertEqual(mc.default_iface(subnet, "", busy), "eth0")   # not a default route


class History(Base):
    def started(self):
        con = sqlite3.connect(self.db)
        try:
            return int(con.execute("SELECT v FROM meta WHERE k='started'").fetchone()[0])
        finally:
            con.close()

    def test_a_restart_keeps_when_the_history_began(self):
        self.c.sample()
        self.run_for(30)
        self.c.flush()
        first = self.started()
        self.assertLessEqual(first, min(t for t, in rows(self.db, "raw", "t")))
        self.c.close()
        self.clock.go(7200)
        self.c = self.new()
        self.c.sample()
        self.run_for(15)
        self.c.flush()
        self.assertEqual(self.started(), first, "a restart moved the start of the history")

    def test_a_start_before_ntp_isnt_the_start_of_the_history(self):
        self.clock = Clock(31536000)                        # 1971: started before NTP set the clock
        self.c.close()
        self.c = self.new()
        self.clock.go(5, wall=T0)
        self.c.sample()
        self.run_for(30)
        self.c.flush()
        self.assertEqual(self.started(), min(t for t, in rows(self.db, "raw", "t")))

    def test_a_start_written_by_an_older_collector_is_put_right(self):
        self.c.sample()
        self.run_for(30)
        self.c.flush()
        self.c.close()
        con = sqlite3.connect(self.db)
        con.execute("UPDATE meta SET v = ? WHERE k = 'started'", (str(T0 + 86400),))   # rewritten on every start
        con.commit()
        con.close()
        self.c = self.new()
        self.c.sample()
        self.run_for(5)
        self.c.flush()
        self.assertEqual(self.started(), min(t for t, in rows(self.db, "raw", "t")))


class ClockJumps(Base):
    def test_back_and_forward(self):
        self.c.sample()
        self.run_for(120)
        self.c.flush()
        # the clock was a day ahead for a while (bad RTC), then NTP puts it back
        good = self.clock.t
        self.clock.go(5, wall=good + 86400)
        self.box.step()
        r = self.c.sample()
        self.assertEqual(r["net_rx"], 1000.0)     # rates come from the monotonic clock
        self.run_for(120)
        self.c.flush()
        con = sqlite3.connect(self.db)
        self.assertTrue(con.execute("SELECT COUNT(*) FROM raw WHERE t > ?", (good + 3600,)).fetchone()[0])
        con.close()
        self.clock.go(5, wall=good + 10)
        self.box.step()
        self.c.tick()
        self.run_for(180)
        self.c.flush()
        con = sqlite3.connect(self.db)
        self.assertTrue(con.execute("SELECT COUNT(*) FROM app_m1").fetchone()[0])
        for table in ("raw", "m1", "h1", "d1", "app_m1", "app_h1", "app_d1"):
            n = con.execute("SELECT COUNT(*) FROM {} WHERE t > ?".format(table), (self.clock.t + 3600,)).fetchone()[0]
            self.assertEqual(n, 0, table + " still has rows from the wrong clock")
        m1 = [r[0] for r in con.execute("SELECT t FROM m1 ORDER BY t")]
        con.close()
        # minutes after the jump back are rolled up again
        self.assertTrue(any(t > good for t in m1), m1)
        self.assertLessEqual(max(m1), self.clock.t)


    def test_small_step_back_keeps_the_readings_already_taken(self):
        self.c.sample()
        self.run_for(120, cpu=(100, 10, 50, 300, 20, 5, 5, 10))
        self.c.flush()
        before = dict(rows(self.db, "raw", "t, cpu_total"))
        last = max(before)
        self.clock.go(5, wall=last - 50)          # NTP steps the clock back 55 s
        for _ in range(10):                       # readings up to `last` again: skipped, nothing replaced
            self.clock.go(5)
            self.box.step(cpu=(0, 0, 0, 500, 0, 0, 0, 0))
            self.c.tick()
        self.c.flush()
        after = dict(rows(self.db, "raw", "t, cpu_total"))
        self.assertEqual({t: after[t] for t in before}, before)
        self.assertEqual(max(after), last)
        self.run_for(10)                          # past the newest one: readings count again
        self.c.flush()
        self.assertGreater(max(dict(rows(self.db, "raw", "t, cpu_total"))), last)

    def test_restart_after_step_back_keeps_stored_readings(self):
        self.c.sample()
        self.run_for(60)
        self.c.flush()
        self.c.close()
        before = dict(rows(self.db, "raw", "t, cpu_total"))
        last = max(before)
        self.clock.go(5, wall=last - 30)
        self.c = self.new()
        self.c.sample()
        self.run_for(30, cpu=(0, 0, 0, 500, 0, 0, 0, 0))
        self.c.flush()
        after = dict(rows(self.db, "raw", "t, cpu_total"))
        self.assertEqual({t: after[t] for t in before}, before, "readings from before the restart replaced")


    def test_buckets_closed_early_while_ahead_are_worked_out_again(self):
        busy, idle = (100, 10, 50, 300, 20, 5, 5, 10), (0, 0, 0, 500, 0, 0, 0, 0)
        self.c.sample()
        self.run_for(120, cpu=busy)
        self.c.flush()
        good = self.clock.t
        self.clock.go(5, wall=good + 86400)       # a day ahead: the hour and the day close early
        self.box.step(cpu=busy)
        self.c.tick()
        self.run_for(60, cpu=busy)
        self.c.flush()
        self.assertTrue(rows(self.db, "h1", "t"), "the hour was closed while the clock was ahead")
        self.clock.go(5, wall=good + 10)          # NTP puts it right
        self.box.step(cpu=idle)
        self.c.tick()
        self.run_for(3600, cpu=idle)
        self.c.flush()
        con = sqlite3.connect(self.db)
        hour = con.execute("SELECT cpu_total FROM h1 WHERE t = ?", (T0,)).fetchone()
        mean = con.execute("SELECT ROUND(AVG(cpu_total), 2) FROM raw WHERE t >= ? AND t < ?",
                           (T0, T0 + 3600)).fetchone()
        con.close()
        self.assertIsNotNone(hour)
        self.assertAlmostEqual(hour[0], mean[0], places=2)


class WrongClock(Base):
    def test_clock_years_behind_touches_nothing(self):
        self.c.sample()
        self.run_for(30)
        self.c.flush()
        before = rows(self.db, "raw")
        self.clock.go(5, wall=86400 * 365)       # 1971: a board that lost its clock, before NTP
        self.box.step()
        self.c.tick()
        self.run_for(60)
        self.assertFalse(self.c.flush())
        self.assertEqual(self.c.buf, [])
        self.assertEqual(rows(self.db, "raw"), before, "history kept, nothing written with the wrong time")
        self.clock.go(5, wall=T0 + 600)          # NTP sets it right
        self.box.step()
        self.c.tick()
        self.c.flush()
        self.assertEqual(len(rows(self.db, "raw")), len(before) + 1)


class Database(Base):
    def test_schema_meta_and_modes(self):
        self.c.sample()
        self.run_for(5)
        self.c.flush()
        con = sqlite3.connect(self.db)
        try:
            want = ["t"] + list(mc.COLS)
            for table in ("raw", "m1", "h1", "d1"):
                info = con.execute("PRAGMA table_info({})".format(table)).fetchall()
                self.assertEqual([r[1] for r in info], want, table)
                types = {r[1]: r[2] for r in info}
                self.assertEqual((types["t"], types["procs_running"], types["cpu_total"]), ("INTEGER", "INTEGER", "REAL"))
                self.assertEqual([r[1] for r in info if r[5]], ["t"])
            self.assertEqual(set(want) - {"t"}, {
                "cpu_user", "cpu_system", "cpu_iowait", "cpu_steal", "cpu_other", "cpu_total", "cpu_total_max",
                "load1", "load5", "load15", "mem_total", "mem_used", "mem_cached", "mem_buffers", "mem_available",
                "swap_total", "swap_used", "net_rx", "net_tx", "net_rx_max", "net_tx_max", "disk_read",
                "disk_write", "disk_read_max", "disk_write_max", "procs_running", "procs_blocked"})
            meta = dict(con.execute("SELECT k, v FROM meta"))
            self.assertEqual(meta, {"version": "1", "iface": "eth0", "started": str(T0), "ncpu": "2",
                                    "apps_since": str(T0)})
            for table in ("app_m1", "app_h1", "app_d1"):
                info = con.execute("PRAGMA table_info({})".format(table)).fetchall()
                self.assertEqual([(r[1], r[2], r[5]) for r in info],
                                 [("t", "INTEGER", 1), ("unit", "TEXT", 2), ("cpu", "REAL", 0), ("cpu_max", "REAL", 0),
                                  ("mem", "INTEGER", 0), ("mem_max", "INTEGER", 0)], table)
            self.assertEqual(con.execute("PRAGMA journal_mode").fetchone()[0], "delete")
        finally:
            con.close()
        self.assertEqual(stat.S_IMODE(os.stat(self.db).st_mode), 0o640)
        # the panel's way in: read-only
        ro = sqlite3.connect("file:{}?mode=ro".format(self.db), uri=True)
        self.assertEqual(ro.execute("SELECT COUNT(*) FROM raw").fetchone()[0], 1)
        ro.close()

    def test_deleted_or_replaced(self):
        self.c.sample()
        self.run_for(15)
        self.c.flush()
        os.unlink(self.db)
        self.run_for(10)
        self.c.flush()
        self.assertEqual(len(rows(self.db, "raw")), 2)
        con = sqlite3.connect(self.db)
        self.assertEqual(con.execute("SELECT v FROM meta WHERE k='version'").fetchone()[0], "1")
        con.close()
        # replaced by another file (a restore from backup): the new one is used
        shutil.copy(self.db, self.db + ".x")
        os.replace(self.db + ".x", self.db)
        self.run_for(5)
        self.c.flush()
        self.assertEqual(len(rows(self.db, "raw")), 3)

    def test_damaged(self):
        self.c.sample()
        self.run_for(5)
        self.c.flush()
        self.c.close()
        with open(self.db, "wb") as f:
            f.write(b"this is not a database" * 300)
        self.run_for(5)
        self.c.flush()                            # finds it damaged, moves it aside
        self.run_for(5)
        self.c.flush()
        self.assertTrue(os.path.exists(self.db + ".bad"))
        self.assertGreaterEqual(len(rows(self.db, "raw")), 1)

    def test_busy_keeps_readings(self):
        self.c.sample()
        self.run_for(5)
        self.c.flush()
        mc_timeout = sqlite3.connect
        blocker = sqlite3.connect(self.db, isolation_level=None)
        blocker.execute("BEGIN EXCLUSIVE")
        try:
            sqlite3.connect = lambda *a, **k: mc_timeout(*a, **dict(k, timeout=0.1))
            self.c.close()                        # make it reconnect with the short timeout
            self.run_for(10)
            self.assertFalse(self.c.flush())
            self.assertEqual(len(self.c.buf), 2)
        finally:
            sqlite3.connect = mc_timeout
            blocker.execute("ROLLBACK")
            blocker.close()
        self.assertTrue(self.c.flush())
        self.assertEqual(len(rows(self.db, "raw")), 3)

    def test_app_history_added_to_an_existing_database(self):
        # a database from before per-app history: the new tables are added, nothing else changes, and the app
        # history begins now, not when the server-wide history did
        self.c.sample()
        self.run_for(5)
        self.c.flush()
        self.c.close()
        con = sqlite3.connect(self.db)
        for table in ("app_m1", "app_h1", "app_d1"):
            con.execute("DROP TABLE {}".format(table))
        con.execute("DELETE FROM meta WHERE k = 'apps_since'")
        con.commit()
        con.close()
        self.clock.go(3600)
        c = self.new()
        try:
            c.sample()
            self.run_for(5, c=c)
            c.flush()
        finally:
            c.close()
        con = sqlite3.connect(self.db)
        meta = dict(con.execute("SELECT k, v FROM meta"))
        con.close()
        self.assertEqual((meta["started"], meta["apps_since"]), (str(T0), str(T0 + 3605)))   # the new collector started then
        self.assertEqual(len(rows(self.db, "raw")), 2)

    def test_commit_refused_rolls_back_the_roll_up_marks(self):
        self.c.sample()
        self.run_for(30)
        self.c.flush()
        mc_timeout = sqlite3.connect
        reader = sqlite3.connect(self.db, isolation_level=None)
        try:
            sqlite3.connect = lambda *a, **k: mc_timeout(*a, **dict(k, timeout=0.1))
            self.c.close()                        # make it reconnect with the short timeout
            self.c.open()
            for _ in range(8):                    # past the first minute, without the flushes tick() makes
                self.clock.go(5)
                self.box.step()
                self.c.sample()
            reader.execute("BEGIN")
            reader.execute("SELECT COUNT(*) FROM raw").fetchone()   # a shared lock: COMMIT can't get its own
            self.assertFalse(self.c.flush())
        finally:
            sqlite3.connect = mc_timeout
            reader.execute("ROLLBACK")
            reader.close()
        self.assertEqual(rows(self.db, "m1"), [], "nothing committed")
        self.assertTrue(self.c.flush())
        self.assertEqual([t for t, in rows(self.db, "m1", "t")], [T0], "the minute is rolled up on the retry")

    def test_other_version_moved_aside(self):
        con = sqlite3.connect(self.db)
        con.execute("CREATE TABLE meta (k TEXT PRIMARY KEY, v TEXT)")
        con.execute("INSERT INTO meta VALUES ('version', '2')")
        con.commit()
        con.close()
        self.c.sample()
        self.run_for(5)
        self.c.flush()
        self.assertTrue(os.path.exists(self.db + ".v2"))
        self.assertEqual(len(rows(self.db, "raw")), 1)


class RealRun(unittest.TestCase):
    def run_real(self, seconds, step, flush):
        d = tempfile.mkdtemp(prefix="swz-metrics-real.")
        env = dict(os.environ, SWZ_METRICS_DIR=d, SWZ_METRICS_STEP=str(step), SWZ_METRICS_FLUSH=str(flush))
        env.pop("SWZ_ROOT", None)
        p = subprocess.Popen([sys.executable, SCRIPT], env=env, stderr=subprocess.PIPE, universal_newlines=True)
        time.sleep(seconds)
        with open("/proc/{}/stat".format(p.pid)) as f:
            fields = f.read().rsplit(")", 1)[1].split()
        cpu = (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")
        with open("/proc/{}/status".format(p.pid)) as f:
            rss = [line.split()[1] for line in f if line.startswith("VmRSS")][0]
        p.send_signal(signal.SIGTERM)
        _, err = p.communicate(timeout=20)
        return d, p.returncode, err, cpu, int(rss)

    def test_real_proc(self):
        d, rc, err, cpu, rss = self.run_real(4.5, 1, 60)    # nothing written before SIGTERM but the first flush
        try:
            self.assertEqual(rc, 0, err)
            self.assertIn("stopped", err)
            got = rows(os.path.join(d, "metrics.sqlite3"), "raw", "t, cpu_total, mem_total, mem_used, net_rx")
            self.assertGreaterEqual(len(got), 2, "SIGTERM should have written what was in memory")
            for t, cpu_total, total, used, rx in got:
                self.assertTrue(0 <= cpu_total <= 100 and total > 0 and 0 < used <= total and rx >= 0)
            sys.stderr.write("\n  real run: {:.2f} s of CPU for {} readings (incl. Python start-up), "
                             "{} kB resident\n".format(cpu, len(got) + 1, rss))
        finally:
            shutil.rmtree(d, ignore_errors=True)

    @unittest.skipUnless(os.environ.get("SWZ_METRICS_COST"), "set SWZ_METRICS_COST=seconds to measure the cost")
    def test_cost(self):
        secs = float(os.environ["SWZ_METRICS_COST"])
        d, rc, err, cpu, rss = self.run_real(secs, 5, 15)
        shutil.rmtree(d, ignore_errors=True)
        sys.stderr.write("\n  {:.0f} s at the real 5 s step: {:.3f} s of CPU = {:.3f}% of one CPU (incl. start-up), "
                         "{} kB resident\n".format(secs, cpu, 100 * cpu / secs, rss))
        self.assertEqual(rc, 0, err)
        self.assertLess(cpu / secs, 0.01)


if __name__ == "__main__":
    try:
        rc = unittest.main(verbosity=1, exit=False).result.wasSuccessful()
    finally:
        shutil.rmtree(FAKE, ignore_errors=True)
    sys.exit(0 if rc else 1)
