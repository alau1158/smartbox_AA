#!/bin/sh
# Source with switcher functions in a scratch directory containing dummy
# bonds, the v3.2 config and the recorded v3.1 car log. No live operations.
UD=$PWD
APP=$UD/replay.log
LOG=$UD/replay.trace
INI=$UD/boxsettings.ini
GOOD=$UD/boxsettings.good
BT=$UD/bluetooth/bt_config.conf
RUN=$UD/replay
WEB=$UD/web
now() { echo "$t"; }
writer_pos() { pos=$(size "$APP"); }
send_bt() { echo "$1" >> "$UD/replay.commands"; }
stop_stack() { echo stop >> "$UD/replay.commands"; }
start_stack() { echo start >> "$UD/replay.commands"; }
sync() { :; }
fail() { echo "FAIL: $*"; cat "$LOG"; exit 1; }
step() { t=$1; poll_app || fail "poll at $t"; tick; }
segment() { sed -n "$1,$2 p" car31.log >> "$APP"; step "$3"; }
fold=020000000001
moto=020000000002
apple=020000000003
t=0
grep -q '^LinkKey = f-test$' "$BT" || exit 1
mkdir -p "$RUN"
: > "$LOG"
: > "$APP"
: > "$UD/replay.commands"
read_conf
save_ini || fail ini
candidates
clear_session
expected= quiet_until=0
prime

# Original request #1: 173s was ignored by v3.1 until the 185s repeat.
segment 524 581 164
segment 582 592 169
[ "$ready" = 171 ] || fail guard
segment 593 602 173
[ "$pending" = "$fold" ] && [ "$due" = 176 ] || fail fold-request
step 176
[ "$expected" = "$fold" ] || fail fold-switch
# Play the recorded wrong-phone race and the subsequent successful retry.
segment 608 835 204
[ "$expected" = "$fold" ] && [ "$retries" = 1 ] || fail retry
segment 836 1075 239
segment 1076 1081 241
[ "$active" = "$fold" ] && [ "$ready" = 247 ] || fail confirmed
# Original request #2: one SV/IB/connected burst, then a second SV.
segment 1082 1091 245
[ -z "$pending" ] && [ "$early" = "$moto" ] || fail one-burst
step 247
[ -z "$pending$early$expected" ] || fail unsolicited
segment 1092 1096 257
[ "$pending" = "$moto" ] && [ "$due" = 260 ] || fail moto-request
step 260
[ "$expected" = "$moto" ] || fail moto-switch
segment 1102 1348 305
segment 1349 1354 307
segment 1355 1360 355
step 358
[ "$expected" = "$fold" ] || fail third
segment 1361 1607 392
segment 1608 1613 394
segment 1614 1628 412
[ -z "$pending" ] || fail same-phone
segment 1629 1637 421
step 424
[ "$expected" = "$moto" ] || fail fourth
segment 1638 1920 455
segment 1921 1926 457
[ "$active" = "$moto" ] && [ -z "$expected" ] || fail final
[ "$(grep -c 'switch confirmed' "$LOG")" = 4 ] || fail confirmations
[ "$(grep -c '^stop$' replay.commands)" = 5 ] || fail restart-count

# Separate synthetic cooldown cases, including cancellation and revalidation.
setup_guard() {
    clear_session
    expected= active=$moto quiet_until=508 t=502 tries=1
    candidates
    cp "$RUN/phones" "$RUN/paired"
    event on
    event sv "$fold"
    event ib "$fold"
    event bt "$fold"
    t=503
    event sv "$fold"
    event ib "$apple"
    event sv 112233445566
    [ -z "$pending" ] || fail duplicate
    t=504
    event sv "$fold"
    [ "$pending" = "$fold" ] && [ "$due" = 508 ] || fail not-queued
}
setup_guard
event reset
step 510
[ -z "$active$pending$expected" ] || fail stale-reset
setup_guard
event off
step 510
[ -z "$pending$expected" ] || fail stale-power
setup_guard
ENABLE=0
step 510
ENABLE=1
[ -z "$pending$expected" ] || fail stale-disabled
setup_guard
cp "$BT" saved-bonds
sed -i '/^\[02:00:00:00:00:01\]/,$d' "$BT"
step 508
[ -z "$pending$expected" ] || fail removed-phone
cp saved-bonds "$BT"
setup_guard
step 507
[ -z "$expected" ] || fail too-early
step 508
[ "$expected" = "$fold" ] || fail no-queued-switch
cat "$LOG"
echo 'PASS: four recorded handoffs, wrong-phone retry, cooldown repeats, deduplication and cancellation'
