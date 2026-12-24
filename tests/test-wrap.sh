#!/bin/sh
# Source after loading switcher functions, in a private test directory.
# A real file descriptor writes over a full log. All radio and stack
# operations are replaced with recording stubs. Only fixture paths used.
UD=$PWD
APP=$UD/ring.log
RUN=$UD/runtest
INI=$UD/boxsettings.ini
GOOD=$UD/boxsettings.good
BT=$UD/bluetooth/bt_config.conf
LOG=$UD/wrap.log
now() { echo "$t"; }
pidof() { echo $$; }
send_bt() { echo "$1" >> "$UD/sent"; }
stop_stack() { echo 'unexpected stack stop'; exit 2; }
start_stack() { exit 3; }
fail() { echo "FAIL $*"; cat "$LOG"; exit 1; }
mkdir -p "$RUN"
read_conf
t=0
: > "$LOG"
: > sent
save_ini || fail ini
clear_session
expected= quiet_until=0
exec 7> "$APP"
# Stale records past the new cursor must not trigger a handoff.
awk 'BEGIN{for(i=0;i<4095;i++) printf "%063d\n",i;printf "%063d\n",0;printf "%070d\n",0}' >&7
prime
poll_app
[ "$bytes" = 262215 ] || fail initial-size
exec 7>&-
exec 7<> "$APP"
for r in '0 16500 211' '16500 18600 237' '18600 20500 241' '20500 20825 242' '20825 20864 243' '20864 21279 350' '21279 27408 365'; do
    set -- $r
    dd if=car-head.log bs=1 skip=$1 count=$(($2-$1)) >&7 2>/dev/null
    t=$3
    poll_app
    tick
    [ "$(size "$APP")" = 262215 ] || fail unexpected-size-change
    case "$t" in
        242) [ -z "$active" ] || fail partial-line ;;
        243) [ "$active" = 020000000001 ] && [ "$(cat sent)" = P1 ] || fail missed-fold ;;
        # No P1 acknowledgment existed in the failed car run, so expect
        # one bounded retry while the Fold is still active.
        350) [ "$(grep -c '^P1$' sent)" = 2 ] || fail missing-retry ;;
        365) [ "$active" = 020000000002 ] && [ "$(grep -c '^P1$' sent)" = 3 ] || fail missed-motorola ;;
    esac
done
poll_app
tick
[ "$(grep -c '^P1$' sent)" = 3 ] && [ "$bytes" = 27408 ] || fail duplicate
echo '[366.123] [403] [403] D [BT] read goc_serial line:IS1 len:3' >&7
t=366
poll_app
tick
[ "$ready" = 368 ] || fail not-armed
echo '[374.123] [403] [403] D [BT] read goc_serial line:IB020000000001 len:14' >&7
t=374
poll_app
tick
[ "$pending" = 020000000001 ] || fail missed-request
cat "$LOG"
echo 'PASS: wrapped 262215-byte log, partial write, both phones, no duplicate events'
