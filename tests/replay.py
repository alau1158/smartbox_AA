"""Run the switcher offline, using dummy bonds and synthetic event streams."""

from pathlib import Path
import shutil
import subprocess
import tempfile

TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parent


def make_stream(events, scratch):
    """Restore the record numbers used by the shell replays.

    The wrap test uses byte offsets just after each record instead. Preserve
    those boundaries so partial reads still split the USB confirmation.
    """
    stream = bytearray()
    line_no = 0
    for line in events.read_text().splitlines():
        position, message = line.split(" ", 1)
        record = message.encode("ascii") + b"\n"
        if events.stem == "car-head":
            gap = int(position) - len(stream) - len(record)
            assert gap >= 0
            stream.extend(b" " * gap)
        else:
            assert int(position) > line_no
            stream.extend(b"\n" * (int(position) - line_no - 1))
            line_no = int(position)
        stream.extend(record)
    (scratch / (events.stem + ".log")).write_bytes(stream)


def run(test, functions):
    with tempfile.TemporaryDirectory(prefix="smartbox-") as tmp:
        scratch = Path(tmp)
        fixtures = TESTS / "fixtures"
        (scratch / "bluetooth").mkdir()
        shutil.copy(fixtures / "dummy-bonds.txt", scratch / "bluetooth/bt_config.conf")
        shutil.copy(fixtures / "dummy-settings.txt", scratch / "boxsettings.ini")
        shutil.copy(ROOT / "switcher.conf", scratch)
        for events in fixtures.glob("*.events"):
            make_stream(events, scratch)
        overrides = 'GADGET=$PWD/g1 CONTROLLER=$PWD/udc RF=$PWD/mock-serial\n'
        (scratch / "test").write_text(functions + overrides + test.read_text())
        result = subprocess.run(
            ["sh", "test"], cwd=scratch, capture_output=True, text=True, timeout=20
        )
        if result.returncode or "PASS:" not in result.stdout:
            raise SystemExit(f"{test.name} failed:\n{result.stdout}\n{result.stderr}")
        print(test.name, result.stdout.splitlines()[-1])


if __name__ == "__main__":
    source = (ROOT / "switcher.sh").read_text()
    if not source.endswith("\nmain\n"):
        raise SystemExit("Cannot isolate the switcher functions for replay")
    for suite in sorted(TESTS.glob("test*.sh")):
        run(suite, source.removesuffix("main\n"))
