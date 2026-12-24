#!/bin/sh
# Offline only: replay the second v3.2 car boot with mocked serial and stack.
UD=$PWD
RUN=$UD/late-run
APP=$UD/input
BT=$UD/bluetooth/bt_config.conf
INI=$UD/boxsettings.ini
GOOD=$UD/boxsettings.good
LOG=$UD/late.trace
now() { echo "$t"; }
writer_pos() { pos=$(size "$APP"); }
send_bt() { echo "$1" >> "$UD/writes"; }
start_stack() { exit 2; }
stop_stack() { exit 3; }
fail() { echo "FAIL: $*"; cat "$LOG"; exit 1; }
step() { t=$1; poll_app || fail "poll"; tick; }
feed() { sed -n "$1,$2 p" late.log >> "$APP"; step "$3"; }
begin() {
    clear_session
    expected= quiet_until=0
    : > "$APP"
    : > "$UD/writes"
    : > "$LOG"
    prime
    feed 383 407 184
    feed 408 428 187
}
mkdir -p "$RUN"
read_conf
save_ini || fail ini
candidates
begin
feed 429 433 188
feed 434 448 190
[ "$active" = 020000000001 ] && [ "$(cat writes)" = P1 ] || fail missed-late-session
cat "$LOG"
echo '[191.0] [403] [403] D [BT] read goc_serial line:IS1 len:3' >> "$APP"
step 191
echo '[194.0] [403] [403] D [BT] read goc_serial line:IB020000000002 len:14' >> "$APP"
step 194
[ "$pending" = 020000000002 ] || fail missed-synthetic-request
for scenario in expired mismatch no-tcp no-usb no-confirm competing reboot; do
    begin
    case "$scenario" in
        expired) feed 429 448 201 ;;
        mismatch) sed -n '429,448{s/addr:020000000001/addr:020000000002/;p;}' late.log >> "$APP"; step 190 ;;
        no-tcp) feed 430 448 190 ;;
        no-usb) feed 429 447 190 ;;
        no-confirm) feed 429 431 188; feed 433 448 190 ;;
        competing) event ib 020000000002; feed 429 448 190 ;;
        reboot) event reset; feed 429 448 190 ;;
    esac
    [ -z "$active" ] && [ ! -s writes ] || fail "$scenario"
done
echo 'PASS: late session, simulated BT response and request, seven rejection cases'
