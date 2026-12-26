# smartBox Android Auto switcher v4.3

Experimental phone switching for the **HW601** wireless adapter with application
firmware **2026081801**. The stock firmware still chooses the startup phone.
Once Android Auto is running, tap the adapter in Bluetooth settings on another
previously paired Android phone. Leave Wi-Fi and Bluetooth on both phones enabled.

Test only while parked. Wait about 10 seconds after Android Auto appears before
trying a switch. A brief USB disconnection is expected. If the tap fails, try the
phone buttons at `http://192.168.5.1/` from a phone on the adapter's Wi-Fi.

## Startup recovery (experimental)

v4.3 fixes two startup recovery failures found in v4.2: a stock timeout before
the head-unit handshake no longer disables the early reconnect, and unrelated
web/API TCP clients on `192.168.5.1` no longer block the one-time stack restart.
An attached accessory, a proxy-owned AA phone socket, a stale log cursor or
unreadable socket state still blocks recovery and logs
`startup: waiting to recover: <reason>`.

v4.2 addresses starts where Bluetooth connects but the phone never opens the
Android Auto channel needed for Wi-Fi setup. **In-car validation is pending.**
The supplied `switcher.conf` enables `startup_recovery=1`. When upgrading
with an older configuration, add that setting to opt in.

- During the first 90 seconds, the switcher watches for the head unit's USB
  handshake and the stock proxy's fallback to Android mode. If the firmware
  hasn't already tried connecting, the switcher requests the last-used
  bonded Android phone after three seconds.
- If a stock timeout and retry leave that phone connected only over Bluetooth
  for eight seconds, the switcher can restart the connection software once
  per boot. This briefly interrupts Bluetooth and Wi-Fi and preserves the
  saved phone preference.
- Recovery stops on Android Auto negotiation, a different phone, CarPlay or
  a handoff. To disable it, set `startup_recovery=0` and power-cycle.

For a parked cold-start test, allow 75 seconds without tapping or unplugging.
Check `startup:` entries in `switcher.log` and confirm Android Auto appears
on the head unit.

## How it works

- The `gocsdk2` shell wrapper starts the original Bluetooth program and
  `switcher.sh`. The daemon follows the stock app's circular log and reopens
  Bluetooth when the firmware turns it off during Android Auto.
- Requests must come from a different bonded phone. The switcher excludes
  Apple manufacturer ID 76 and the saved CarPlay address. A phone may reconnect
  automatically and look like a tap. Reopening Bluetooth can make the adapter
  discoverable.
- After a three-second grace period, the switcher checks the firmware's target,
  the active phone's TCP socket and the Android USB accessory. If they match,
  it releases the accessory to let the stock proxy start a new session.
- In direct mode the proxy can leave USB unbound while waiting for the phone.
  The switcher allows 15 seconds after release for the target TCP connection. Once it
  arrives the firmware has at least seven seconds to restore USB, up to 22
  seconds total from release. These are deadlines, not measured handoff times.
- If USB is still unbound three seconds after a new mode selection, the switcher
  can reattach the existing USB configuration once. This requires the target
  phone's live TCP socket, two observations of the unbound controller and
  a matching USB function and device ID. Rebinding alone cannot confirm a
  handoff.
- A timed-out session attempt falls back to a stack restart and disables
  session switching for that boot. The web buttons use the restart path
  directly.
- The handoff restart path stops the stack before updating phone preferences. It retries
  a wrong phone once and requests the previous phone after a 120-second timeout.
  The switcher requires both phone TCP and car USB before confirming a session.

## Files and recovery

This repository contains custom scripts only. It requires the original firmware,
its startup behavior and the existing `/mnt/UDISK` layout. Other builds may use
different USB IDs, paths or log formats. Back up the existing files privately
and confirm you can recover via ADB before making changes.

| File | Adapter location |
| --- | --- |
| `gocsdk2` (executable wrapper) | `/mnt/UDISK/bin/gocsdk2` |
| `switcher.sh` (executable) | `/mnt/UDISK/switcher.sh` |
| `switcher.conf` | `/mnt/UDISK/switcher.conf` |

Keep `/mnt/app/bin/gocsdk2` intact. Set `session_switch=0` to use the restart
method for all switches. To disable the modification, rename the **UDISK
wrapper** to `gocsdk2.disabled` and power-cycle. Restore just the three custom
files to roll back a release. Keep current pairing records.

`/mnt/UDISK/logs/switcher.log` records requests, fallbacks and confirmations.
Logs and adapter backups can contain private identifiers and credentials.
Keep them out of Git and public issues.

## Offline tests

Run `python3 tests/replay.py` on Linux with Python 3.9+ and a POSIX shell that
supports `local` (e.g. dash or BusyBox ash). The runner reconstructs event
streams from selected firmware messages with dummy addresses and simulated
device operations. Run the Python entry point only; the shell fragments expect
a disposable directory. An in-car test is needed to measure display timing.
