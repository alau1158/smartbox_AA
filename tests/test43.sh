#!/bin/sh
# Exercise the real idle guard against a fake proc filesystem and gadget.
UD=$PWD RUN=$PWD/run APP=$PWD/input LOG=$PWD/trace
BT=$UD/bluetooth/bt_config.conf INI=$UD/boxsettings.ini GOOD=$UD/boxsettings.good
PROC=$PWD/proc
now() { echo "$t"; }
send_bt() { echo "$1" >> commands; }
stop_stack() { echo stop >> commands; }
start_stack() { echo start >> commands; }
pidof() { echo 403; }
fail() { echo "FAIL: $*"; cat "$LOG" commands; exit 1; }
step() {
    t=$1
    printf 'pos:\t%s\n' "$(size "$APP")" > "$PROC/403/fdinfo/3"
    poll_app || fail poll
    tick
}
feed() {
    sed -n "$1,$2 p" startup.log >> "$APP"
    step "$3"
}
tcp_empty() {
    printf '%s\n' '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode' > "$PROC/net/tcp"
}
tcp_add() {
    printf '   9: %s 0105A8C0:4321 %s 00000000:00000000 00:00000000 00000000     0        0 %s 1 deadbeef 100 0 0 10 0\n' \
        "$1" "$2" "$3" >> "$PROC/net/tcp"
}
begin() {
    rm -rf "$RUN" "$PROC" "$GADGET"
    mkdir -p "$RUN" "$PROC/403/fd" "$PROC/403/fdinfo" "$PROC/net" "$GADGET/configs/c.1"
    : > "$LOG"
    : > "$APP"
    : > commands
    cp original "$INI"
    cp bonds "$BT"
    tcp_empty
    printf 'pos:\t0\n' > "$PROC/403/fdinfo/3"
    ln -s "$APP" "$PROC/403/fd/3"
    t=2
    read_conf
    clear_session
    expected= quiet_until=0
    prime
    save_ini || fail settings
    candidates
    startup_init
}
retry() {
    feed 1 8 4
    feed 9 16 24
    feed 17 18 25
    feed 19 20 26
}
mkdir -p "$RUN"
cp "$INI" original
cp "$BT" bonds

# A connection to the adapter's web/API port must not look like an active AA
# session when stock has only reconnected the saved phone over Bluetooth.
begin
tcp_add 0105A8C0:0050 01 2222
retry
step 33
[ ! -s commands ] || fail too-early
step 34
printf 'stop\nstart\n' > wanted
cmp -s commands wanted || fail unrelated-socket-blocked
grep -q 'startup: Bluetooth only after stock retry; restarting stack once' "$LOG" ||
    fail restart-log
! grep -q 'startup: waiting to recover' "$LOG" || fail false-wait-log

# A proxy-owned established phone socket still blocks the restart, and the
# reason is logged once instead of silently failing every second.
begin
tcp_add 0105A8C0:9681 01 3333
ln -s 'socket:[3333]' "$PROC/403/fd/4"
retry
step 34
step 35
[ ! -s commands ] || fail active-socket-stopped
[ "$(grep -c 'startup: waiting to recover: AA phone socket active' "$LOG")" = 1 ] ||
    fail active-socket-log

# An attached Android accessory remains a hard stop.
begin
ln -s ../../../../usb_gadget/g1/functions/accessory.usb0 "$GADGET/configs/c.1/accessory.usb0"
retry
step 34
[ ! -s commands ] || fail accessory-stopped
[ "$(grep -c 'startup: waiting to recover: USB accessory attached' "$LOG")" = 1 ] ||
    fail accessory-log

# Failure to inspect the proxy's TCP sockets must also fail closed.
begin
ln -s 'socket:[4444]' "$PROC/403/fd/4"
rm -f "$PROC/net/tcp"
retry
step 34
[ ! -s commands ] || fail socket-check-stopped
grep -q 'startup: waiting to recover: socket check unavailable' "$LOG" ||
    fail socket-check-log

echo 'PASS: real idle guard ignores non-AA sockets and blocks/logs AA socket and accessory'
