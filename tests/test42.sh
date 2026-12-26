#!/bin/sh
# Synthetic replay of both Bluetooth-only starts; no real serial/stack access.
UD=$PWD RUN=$PWD/run APP=$PWD/input LOG=$PWD/trace
BT=$UD/bluetooth/bt_config.conf INI=$UD/boxsettings.ini GOOD=$UD/boxsettings.good
now() { echo "$t"; }
writer_pos() { pos=$(size "$APP"); }
startup_idle() { [ "$idle" = 1 ]; }
send_bt() { echo "$1" >> commands; }
stop_stack() { echo stop >> commands; [ "$stop_ok" = 1 ]; }
start_stack() { echo start >> commands; }
pidof() { echo 403; }
set_preference() { fail preference; }
fail() { echo "FAIL: $*"; cat "$LOG" commands; exit 1; }
step() { t=$1; poll_app || fail poll; tick; }
feed() { sed -n "$1,$2 p" startup.log >> "$APP"; step "$3"; }
mkdir -p "$RUN"
cp "$INI" original
cp "$BT" bonds
begin() {
    rmdir "$RUN/startup-restarted" 2>/dev/null || :
    : > "$LOG"
    : > "$APP"
    : > commands
    cp original "$INI"
    cp bonds "$BT"
    idle=1 stop_ok=1 fast= expected= quiet_until=0 t=2
    read_conf
    clear_session
    save_ini || fail settings
    candidates
    prime
    startup_init
}
retry() {
    feed 9 16 24
    feed 17 18 25
    feed 19 20 26
}
begin
feed 1 8 4
step 6
[ ! -s commands ] || fail too-early
step 7
step 11
[ "$(cat commands)" = AU020000000002 ] || fail early-page
retry
step 33
[ "$(cat commands)" = AU020000000002 ] || fail interrupted
step 34
printf 'AU020000000002\nstop\nstart\n' > wanted
cmp -s commands wanted && cmp -s "$INI" original && cmp -s "$BT" bonds || fail recovery
feed 1 8 40
feed 9 20 61
step 71
cmp -s commands wanted || fail repeated
# Other capture: IS1 before USB; a short-lived link immediately before
# timeout must not count toward the next attempt's eight seconds.
begin
feed 8 8 4
feed 1 7 7
feed 19 20 26
feed 9 16 27
feed 17 20 29
step 36
[ ! -s commands ] || fail stale
step 37
[ "$(grep -c stop commands)" = 1 ] || fail missed
begin
feed 1 8 4
feed 19 20 6
sed -n '1,11p' car4.log >> "$APP"
step 10
step 30
[ "$active" = 020000000002 ] && [ ! -s commands ] || fail healthy
for reason in pc no-hu disabled other-phone carplay active progress slow tcp wifi wrong-page \
              disconnect off busy changed missing handoff expiry already-restarted stop-failed; do
    begin
    case "$reason" in
        pc) feed 8 8 4 ;;
        no-hu) feed 2 8 4 ;;
        disabled) STARTUP=0; feed 1 8 4 ;;
        *) feed 1 8 4 ;;
    esac
    retry
    case "$reason" in
        other-phone) event ib 020000000001 ;;
        carplay) event carplay ;;
        active) active=020000000002 ;;
        progress) event sv 020000000002 ;;
        slow) event start ;;
        tcp) event tcp 17 ;;
        wifi) event wifi_ok ;;
        wrong-page) event page 020000000001 ;;
        disconnect) echo 'read goc_serial line:IA020000000002 len:14' >> "$APP" ;;
        off) event off ;;
        busy) idle=0 ;;
        changed) sed -i 's/LastType=2/LastType=1/' "$INI" ;;
        missing) sed -i '/LinkKey/d' "$BT" ;;
        handoff) expected=020000000001 fast=1 deadline=100 page_at=99 ;;
        expiry) step 91 ;;
        already-restarted) mkdir "$RUN/startup-restarted" ;;
        stop-failed) stop_ok=0 ;;
    esac
    step 35
    step 40
    if [ "$reason" = stop-failed ]; then
        [ "$(cat commands)" = stop ] || fail stop-failed
    else
        [ ! -s commands ] || fail "$reason"
    fi
done
# A stock timeout before the head-unit handshake must not block the later
# fallback from arming its early reconnect.
begin
feed 9 16 4
feed 1 8 6
grep -q 'startup: car detected; waiting for wireless AA' "$LOG" ||
    fail timeout-before-car
[ ! -s commands ] || fail timeout-before-early
step 8
[ ! -s commands ] || fail timeout-before-too-early
step 9
[ "$(cat commands)" = AU020000000002 ] || fail timeout-before-page
echo 'PASS: both Bluetooth-only starts, healthy AA, single restart, preserved settings and safety exclusions'
