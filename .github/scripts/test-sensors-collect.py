#!/usr/bin/env python3
# Tests for scripts/panel-sensors-collect (no root needed):
#   - the Intel DH67BL's real readings: CPU package + hottest core, PECI, SYSTIN/CPUTIN, chipset; AUXTIN (127)
#     and the 0 inputs dropped; drivetemp/nvme left to SMART; ACPI zone only when nothing else covers the board
#   - Dell, HPE and Supermicro controller (IPMI) output grouped right, disabled/discrete sensors skipped
#   - a chip's own limit is kept once the reading has passed it (it doesn't fall back to a higher default)
#   - history: one line per run, hourly min/average/max exactly right, 48 hours / 31 days kept, files 0640;
#     one run with the clock in the future doesn't stop the roll-ups or the 48-hour trim
#   - the driver probe: nothing on a virtual machine, controller drivers (not board chips) when there's a BMC,
#     board-chip drivers kept only when they find a chip
import importlib.machinery
import importlib.util
import json
import os
import shutil
import stat
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "..", "scripts", "panel-sensors-collect")


def load(env):
    os.environ.update(env)
    loader = importlib.machinery.SourceFileLoader("panel_sensors_collect", SCRIPT)
    spec = importlib.util.spec_from_loader("panel_sensors_collect", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def chip(root, n, name, temps, device=None):
    d = os.path.join(root, "hwmon%d" % n)
    os.makedirs(d)
    with open(os.path.join(d, "name"), "w") as f:
        f.write(name + "\n")
    if device:
        dev = os.path.join(root, "devices", device)
        os.makedirs(dev, exist_ok=True)
        os.symlink(dev, os.path.join(d, "device"))
    for i, (label, v, *crit) in enumerate(temps, 1):
        with open(os.path.join(d, "temp%d_input" % i), "w") as f:
            f.write("%d\n" % v)
        if label:
            with open(os.path.join(d, "temp%d_label" % i), "w") as f:
                f.write(label + "\n")
        if crit:
            with open(os.path.join(d, "temp%d_crit" % i), "w") as f:
                f.write("%d\n" % crit[0])
    return d


def jload(path):
    with open(path) as f:
        return json.load(f)


def tread(path):
    with open(path) as f:
        return f.read()


def set_temp(d, i, v):
    with open(os.path.join(d, "temp%d_input" % i), "w") as f:
        f.write("%d\n" % v)


DELL = """Inlet Temp,04h,ok,7.1,20 degrees C
Exhaust Temp,01h,ok,7.1,39 degrees C
Temp,0Eh,ok,3.1,41 degrees C
Temp,0Fh,ok,3.2,40 degrees C
Temp,10h,ns,3.3,Disabled
"""
HPE = """01-Inlet Ambient,01h,ok,55.1,30 degrees C
02-CPU 1,02h,ok,3.1,40 degrees C
03-CPU 2,03h,ns,3.2,No Reading
04-P1 DIMM 1-3,04h,ok,32.1,34 degrees C
12-P/S 1,0Ch,ok,10.1,35 degrees C
08-HD Max,08h,ok,4.1,33 degrees C
19-LOM,13h,ok,7.1,51 degrees C
"""
SUPERMICRO = """CPU Temp,01h,ok,3.1,59 degrees C
CPU1 Temp,02h,ok,3.1,0x0
System Temp,11h,ok,7.1,30 degrees C
Peripheral Temp,12h,ok,7.1,29 degrees C
PCH Temp,0Ah,ok,3.1,43 degrees C
VRMABCD Temp,13h,ok,7.1,34 degrees C
DIMMA1 Temp,B0h,ok,32.64,36 degrees C
DIMMB1 Temp,B4h,ns,32.65,No Reading
"""


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="swz-sens-")
        self.hw = os.path.join(self.tmp, "hwmon")
        self.smart = os.path.join(self.tmp, "smart")
        self.base = os.path.join(self.tmp, "sensors")
        os.makedirs(self.hw)
        os.makedirs(self.smart)
        os.environ.pop("SWZ_IPMITOOL", None)
        self.lib = load({"SWZ_HWMON": self.hw, "SWZ_SMART_DIR": self.smart, "SWZ_SENSORS_DIR": self.base,
                         "SWZ_MODLOAD": os.path.join(self.tmp, "modules-load.d", "swizzin-sensors.conf")})

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def dh67bl(self):
        self.core = chip(self.hw, 0, "coretemp", [("Package id 0", 39000, 98000), ("Core 0", 37000, 98000),
                                                  ("Core 1", 34000, 98000), ("Core 2", 36000, 98000), ("Core 3", 37000, 98000)],
                         device="coretemp.0")
        self.nct = chip(self.hw, 1, "nct6775", [("PCH_CPU_TEMP", 0), ("PCH_MCH_TEMP", 0), ("SYSTIN", 35000), ("CPUTIN", 29000),
                                                ("AUXTIN", 127000), ("PECI Agent 0", 35000), ("PCH_CHIP_TEMP", 47000), ("PECI Agent 1", 0)],
                        device="nct6775.656")
        chip(self.hw, 2, "drivetemp", [("", 36000)], device="0:0:0:0")
        chip(self.hw, 3, "acpitz", [("", 27800)])
        for name, temp, rot, serial in (("sda", 36, 7200, "WD-1"), ("sdb", 37, 0, "S3Z")):
            with open(os.path.join(self.smart, name + ".json"), "w") as f:
                json.dump({"device": {"protocol": "ATA"}, "rotation_rate": rot, "temperature": {"current": temp},
                           "serial_number": serial, "model_name": "Disk " + name}, f)
        old = os.path.join(self.smart, "sdc.json")
        with open(old, "w") as f:
            json.dump({"temperature": {"current": 40}, "serial_number": "OLD"}, f)
        os.utime(old, (time.time() - 3600, time.time() - 3600))


class Reading(Base):
    def test_dh67bl(self):
        self.dh67bl()
        got = {(s["group"], s["label"], s["c"]) for s in self.lib.read_all()}
        self.assertEqual(got, {
            ("cpu", "CPU package", 39.0), ("cpu", "Hottest core", 37.0), ("cpu", "CPU 1 (PECI)", 35.0),
            ("motherboard", "System (SYSTIN)", 35.0), ("motherboard", "Near the CPU socket (CPUTIN)", 29.0),
            ("chipset", "Chipset (PCH)", 47.0),
            ("drives", "sda · Disk sda", 36.0), ("drives", "sdb · Disk sdb", 37.0)})
        lim = {s["label"]: s["limit"] for s in self.lib.read_all()}
        self.assertEqual(lim["CPU package"], 98.0)                 # the chip's own critical limit
        self.assertEqual(lim["Chipset (PCH)"], 95)                 # the group's default
        self.assertEqual(lim["sda · Disk sda"], 60)                # HDD
        self.assertEqual(lim["sdb · Disk sdb"], 70)                # SSD
        ids = [s["id"] for s in self.lib.read_all()]
        self.assertIn("hw:coretemp:coretemp.0:Package id 0", ids)
        self.assertIn("smart:WD-1", ids)

    def test_limit_kept_past_it(self):
        chip(self.hw, 0, "coretemp", [("Package id 0", 99000, 98000), ("Core 0", 99000, 98000), ("Core 1", 60000, 98000)],
             device="coretemp.0")
        chip(self.hw, 1, "nct6775", [("SYSTIN", 77000, 75000), ("CPUTIN", 50000, 20000)], device="nct6775.656")
        lim = {s["label"]: s["limit"] for s in self.lib.read_all()}
        self.assertEqual(lim["CPU package"], 98.0)                 # not the CPU group's 95
        self.assertEqual(lim["Hottest core"], 98.0)
        self.assertEqual(lim["System (SYSTIN)"], 75.0)             # not the board's 80
        self.assertEqual(lim["Near the CPU socket (CPUTIN)"], 80)  # a 20 °C "limit" can't be real: the default

    def test_unlabelled_chips_named(self):
        chip(self.hw, 0, "pch_cannonlake", [("", 55000)], device="0000:00:12.2")
        chip(self.hw, 1, "jc42", [("", 38000)], device="0-0018")
        chip(self.hw, 2, "igb", [("", 50000)], device="0000:03:00.0")
        got = {(s["group"], s["label"]) for s in self.lib.read_all()}
        self.assertEqual(got, {("chipset", "Chipset (PCH)"), ("ram", "Memory module 0-0018"), ("network", "Network card 03:00.0 (igb)")})

    def test_acpi_zone_only_when_nothing_else(self):
        chip(self.hw, 0, "coretemp", [("Package id 0", 50000)], device="coretemp.0")
        chip(self.hw, 1, "acpitz", [("", 27800)])
        self.assertIn(("motherboard", "ACPI zone"), {(s["group"], s["label"]) for s in self.lib.read_all()})

    def test_ipmi_vendors(self):
        def groups(text):
            return {(r[2], r[1], r[4]) for r in self.lib.parse_ipmi(text)}
        self.assertEqual(groups(DELL), {("Inlet Temp", "inlet", 20.0), ("Exhaust Temp", "exhaust", 39.0),
                                        ("CPU 1", "cpu", 41.0), ("CPU 2", "cpu", 40.0)})
        self.assertEqual(groups(HPE), {("01-Inlet Ambient", "inlet", 30.0), ("02-CPU 1", "cpu", 40.0),
                                       ("04-P1 DIMM 1-3", "ram", 34.0), ("12-P/S 1", "psu", 35.0),
                                       ("08-HD Max", "drives", 33.0), ("19-LOM", "network", 51.0)})
        self.assertEqual(groups(SUPERMICRO), {("CPU Temp", "cpu", 59.0), ("System Temp", "motherboard", 30.0),
                                              ("Peripheral Temp", "motherboard", 29.0), ("PCH Temp", "chipset", 43.0),
                                              ("VRMABCD Temp", "motherboard", 34.0), ("DIMMA1 Temp", "ram", 36.0)})
        # two Dell CPUs both called "Temp" stay two sensors (the sensor number is part of the id)
        self.assertEqual(len({r[0] for r in self.lib.parse_ipmi(DELL)}), 4)

    def test_ipmi_through_the_tool(self):
        fake = os.path.join(self.tmp, "ipmitool")
        with open(fake, "w") as f:
            f.write("#!/bin/sh\ncat <<'EOF'\n" + DELL + "EOF\n")
        os.chmod(fake, 0o755)
        lib = load({"SWZ_IPMITOOL": fake})
        self.assertEqual(sorted(s["group"] for s in lib.read_all()), ["cpu", "cpu", "exhaust", "inlet"])
        os.environ.pop("SWZ_IPMITOOL")

    def test_impossible_values(self):
        for v in (0, -5, 125, 127, 255, "x", None, "40"):
            self.assertIsNone(self.lib.clean_c(v) if v != "40" else None)
        self.assertEqual(self.lib.clean_c("40.04"), 40.0)
        self.assertEqual(self.lib.clean_c(124.9), 124.9)


class History(Base):
    def test_hourly_rollup_and_retention(self):
        self.dh67bl()
        t0 = 1_800_000_000 - 1_800_000_000 % 3600          # on the hour
        expect = []
        for i in range(90):                                # 3 hours, every 2 minutes
            v = 40000 + (i % 7) * 1000                     # package 40..46
            set_temp(self.core, 1, v)
            self.lib.collect(t0 + i * 120)
            expect.append((t0 + i * 120, v / 1000))
        hdoc = jload(os.path.join(self.base, "hourly.json"))
        pid = "hw:coretemp:coretemp.0:Package id 0"
        for h in (0, 1):                                   # the two finished hours
            vals = [c for t, c in expect if t0 + h * 3600 <= t < t0 + (h + 1) * 3600]
            mn, avg, mx, n = hdoc["hours"][str(t0 + h * 3600)][pid]
            self.assertEqual((mn, mx, n), (min(vals), max(vals), len(vals)))
            self.assertAlmostEqual(avg, round(sum(vals) / len(vals), 1))
        self.assertNotIn(str(t0 + 2 * 3600), hdoc["hours"])  # still under way
        self.assertEqual(hdoc["sensors"][pid]["group"], "cpu")
        lines = tread(os.path.join(self.base, "recent.jsonl")).splitlines()
        self.assertEqual(len(lines), 90)
        cur = jload(os.path.join(self.base, "current.json"))
        self.assertEqual(cur["t"], t0 + 89 * 120)
        for f in ("current.json", "recent.jsonl", "hourly.json"):
            self.assertEqual(stat.S_IMODE(os.stat(os.path.join(self.base, f)).st_mode), 0o640, f)
        # two days later: readings older than 48 h are gone; hours stay
        self.lib.collect(t0 + 51 * 3600)
        lines = tread(os.path.join(self.base, "recent.jsonl")).splitlines()
        self.assertEqual(len(lines), 1)
        hdoc = jload(os.path.join(self.base, "hourly.json"))
        self.assertIn(str(t0 + 2 * 3600), hdoc["hours"])   # the third hour rolled up late, not lost
        # 40 days later: hours older than 31 days are gone
        self.lib.collect(t0 + 40 * 86400)
        hdoc = jload(os.path.join(self.base, "hourly.json"))
        self.assertTrue(all(int(h) >= t0 + 40 * 86400 - 31 * 86400 - 3600 for h in hdoc["hours"]))

    def test_clock_once_in_the_future(self):
        self.dh67bl()
        t0 = 1_800_000_000 - 1_800_000_000 % 3600
        for i in range(30):                                # an hour of normal readings
            self.lib.collect(t0 + i * 120)
        self.lib.collect(t0 + 10 * 365 * 86400)            # one run with the clock ten years ahead
        for i in range(30, 120):                           # then three more hours with the right time
            self.lib.collect(t0 + i * 120)
        hdoc = jload(os.path.join(self.base, "hourly.json"))
        # the hours after it are rolled up again (what the wrong run itself trimmed as "too old" is gone)
        self.assertEqual(sorted(int(h) for h in hdoc["hours"]), [t0 + 3600, t0 + 2 * 3600])
        self.assertEqual(hdoc["rolled"], t0 + 3 * 3600)
        ts = [json.loads(x)["t"] for x in tread(os.path.join(self.base, "recent.jsonl")).splitlines()]
        self.assertLessEqual(max(ts), t0 + 119 * 120)      # the future reading is gone
        self.lib.collect(t0 + 52 * 3600)
        self.assertEqual(len(tread(os.path.join(self.base, "recent.jsonl")).splitlines()), 1)

    def test_recent_trimmed_without_a_rollup(self):
        t = 1_800_000_000 - 1_800_000_000 % 3600 + 600
        os.makedirs(self.base)
        with open(os.path.join(self.base, "recent.jsonl"), "w") as f:
            for ago in (60 * 3600, 50 * 3600, 3600):
                f.write(json.dumps({"t": t - ago, "v": {"a": 40}}) + "\n")
        with open(os.path.join(self.base, "hourly.json"), "w") as f:
            json.dump({"rolled": t - t % 3600, "hours": {}, "sensors": {}}, f)   # this hour already rolled up
        self.lib.collect(t)
        ts = [json.loads(x)["t"] for x in tread(os.path.join(self.base, "recent.jsonl")).splitlines()]
        self.assertEqual(ts, [t - 3600, t])

    def test_broken_lines_skipped(self):
        os.makedirs(self.base)
        with open(os.path.join(self.base, "recent.jsonl"), "w") as f:
            f.write('{"t": 1, "v": {"a": 40}}\nnot json\n{"t": "x", "v": {}}\n["list"]\n{"t": 2, "v": {"a": 41}}\n')
        self.assertEqual([r["t"] for r in self.lib.read_recent()], [1, 2])


class Probe(Base):
    def fake_run(self, answers):
        calls = []

        def run(cmd, timeout=120):
            calls.append(cmd)
            for prefix, rc, out in answers:
                if cmd[:len(prefix)] == prefix:
                    return rc, out
            return 0, ""
        self.lib.run = run
        return calls

    def test_virtual_machine_loads_nothing(self):
        calls = self.fake_run([(["systemd-detect-virt"], 0, "kvm\n")])
        r = self.lib.probe()
        self.assertEqual(r["virtual"], "kvm")
        self.assertEqual(calls, [["systemd-detect-virt"]])
        self.assertFalse(os.path.exists(self.lib.MODLOAD))

    def test_bmc_uses_ipmi_not_board_chips(self):
        calls = self.fake_run([(["systemd-detect-virt"], 1, "none\n"), (["dmidecode"], 0, "IPMI Device Information\n")])
        self.lib.probe()
        self.assertIn(["modprobe", "ipmi_si"], calls)
        self.assertNotIn(["modprobe", "nct6775"], calls)
        self.assertNotIn(["modprobe", "it87"], calls)

    def test_board_chip_kept_only_when_found(self):
        self.dh67bl()                                       # an nct67xx chip with readings is already there
        calls = self.fake_run([(["systemd-detect-virt"], 1, "none\n"), (["dmidecode"], 0, "\n")])
        self.lib.loaded_modules = lambda: set()
        r = self.lib.probe()
        self.assertIn("nct6775", r["modules"])
        self.assertNotIn("it87", r["modules"])
        self.assertIn(["modprobe", "-r", "it87"], calls)    # tried, found nothing, unloaded again
        self.assertEqual(tread(self.lib.MODLOAD).splitlines()[1:], ["nct6775"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
