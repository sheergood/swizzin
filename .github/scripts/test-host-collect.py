#!/usr/bin/env python3
# CI: panel-host-collect reads memory modules and the board's slot count from dmidecode type 17
# (empty slots counted as slots, left out of the module list).
import importlib.machinery
import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
_l = importlib.machinery.SourceFileLoader("hostcollect", os.path.join(HERE, "..", "..", "scripts", "panel-host-collect"))
_s = importlib.util.spec_from_loader("hostcollect", _l)
hc = importlib.util.module_from_spec(_s)
_l.exec_module(hc)


def dev(size, loc, extra=""):
    return "Handle 0x00{0}, DMI type 17, 92 bytes\nMemory Device\n\tSize: {1}\n\tLocator: {2}\n{3}".format(loc[-1], size, loc, extra)


class Modules(unittest.TestCase):
    def test_slots_include_empty_ones(self):
        out = "\n\n".join([dev("32 GB", "DIMM_A1", "\tType: DDR5\n\tManufacturer: Micron\n"), dev("No Module Installed", "DIMM_A2"),
                           dev("32 GB", "DIMM_B1", "\tType: DDR5\n"), dev("No Module Installed", "DIMM_B2")])
        mods, slots = hc.memory_modules(out)
        self.assertEqual(slots, 4)
        self.assertEqual([m["slot"] for m in mods], ["DIMM_A1", "DIMM_B1"])
        self.assertEqual(mods[0]["size"], 32 * 2 ** 30)

    def test_nothing_reported(self):
        self.assertEqual(hc.memory_modules(""), ([], None))


if __name__ == "__main__":
    unittest.main()
