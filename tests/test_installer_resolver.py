"""Source guards for tools/Install-AMCAdminMod.ps1.

These are source-level assertions, not behavioural tests: the CI host is Linux
and does not carry PowerShell, so the installer itself is exercised on the game
PC. Each assertion pins a defect that was found in the field, so the same
mistake cannot come back silently:

* ``Resolve-GameBinDir`` must accept a plain game root
  (``<...>\\Motor Town\\MotorTown``). It previously tried only the Steam root
  and the parent folder, then fell through to ``return $Root`` -- which
  installed a whole duplicate ``ue4ss\\`` tree one directory above
  ``Binaries\\Win64`` instead of failing.
* A path that is not a Win64 folder must fail loudly, never fall back to
  ``$Root``.
* ``ue4ss\\Mods\\mods.txt`` belongs to the operator: a reinstall merges the
  package entries instead of overwriting the file, which used to drop
  hand-added mod lines.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / "tools" / "Install-AMCAdminMod.ps1"


class InstallerResolverTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        assert INSTALLER.is_file(), f"missing {INSTALLER}"
        cls.src = INSTALLER.read_text(encoding="utf-8", errors="replace")

    def test_accepts_plain_game_root(self) -> None:
        """An explicit ``<...>\\Motor Town\\MotorTown`` must resolve to Win64."""
        self.assertIn(
            r"(Join-Path $Root 'Binaries\Win64')",
            self.src,
            "resolver must try <Root>\\Binaries\\Win64 (the plain game root)",
        )

    def test_never_falls_back_to_root(self) -> None:
        """A non-Win64 path must return $null, not install into $Root."""
        # Comments may mention the old fallback; only a real statement is a bug.
        statements = [
            line.strip()
            for line in self.src.splitlines()
            if not line.strip().startswith("#")
        ]
        self.assertNotIn(
            "return $Root",
            statements,
            "resolver must not fall back to $Root: that installs into the wrong directory",
        )
        self.assertIn(
            "GameRoot does not resolve to a Motor Town Binaries\\Win64 folder",
            self.src,
            "a bad -GameRoot must throw with a clear message",
        )

    def test_mods_txt_is_merged_not_overwritten(self) -> None:
        """mods.txt keeps operator lines and gains only missing package entries."""
        self.assertIn(
            "ue4ss\\Mods\\mods.txt",
            self.src,
            "installer must special-case ue4ss\\Mods\\mods.txt",
        )
        self.assertIn(
            "merged   ",
            self.src,
            "installer must report the mods.txt merge",
        )


if __name__ == "__main__":
    unittest.main(verbosity=2)
