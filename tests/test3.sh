#!/bin/sh
# Run with switcher3.sh functions loaded, on a throwaway directory.
UD=$PWD
APP=$UD/test.log
LOG=$UD/trace
INI=$UD/boxsettings.ini
GOOD=$UD/boxsettings.good
BT=$UD/bluetooth/bt_config.conf
RUN=$UD/run
WEB=$UD/web
now() { echo "$t"; }
writer_pos() { pos=$(size "$APP"); }
send_bt() { echo "$1" >> "$UD/commands"; }
stop_stack() { echo stop >> "$UD/commands"; }
start_stack() { echo start >> "$UD/commands"; }
sync() { :; }
fail() { echo "FAIL: $*"; cat "$LOG" "$UD/commands"; exit 1; }
step() { t=$1; poll_app || fail "poll at $t"; tick; }
fold=020000000001
moto=020000000002
apple=020000000003
t=0
mkdir -p "$RUN" "$WEB"
echo '<body>' > "$WEB/index_cptowlcp.html"
echo '</body>' >> "$WEB/index_cptowlcp.html"
cp "$BT" original.conf
cp "$INI" original.ini
: > "$LOG"
: > "$UD/commands"
read_conf
[ "$GUARD" = 2 ] && [ "$COOL" = 8 ] && [ "$LIMIT" = 1 ] || fail configuration
save_ini || fail save
candidates
listed "$fold" "$RUN/phones" && listed "$moto" "$RUN/phones" || fail phones
listed "$apple" "$RUN/phones" && fail apple
patch_web
patch_web
grep -q "$moto" "$WEB/index_cptowlcp.html" && grep -q "Phone A" "$WEB/index_cptowlcp.html" || fail buttons
grep -q "$apple" "$WEB/index_cptowlcp.html" && fail apple-button
clear_session
expected= quiet_until=0
cp car.log "$APP"
prime
step 1
[ -z "$active$expected" ] && [ ! -s commands ] || fail historical
upto=0
replay() {
    sed -n "$((upto+1)),$1 p" car.log >> "$APP"
    upto=$1
    step "$2"
}
replay 203 32
[ ! -s commands ] || fail early
replay 243 34
[ "$active" = "$fold" ] && [ "$(cat commands)" = P1 ] || fail fold
echo '[35.4] [403] [403] D [BT] read goc_serial line:IS1 len:3' >> "$APP"
step 35
replay 306 106
[ -z "$active$pending" ] || fail reset
replay 344 108
[ "$active" = "$fold" ] || fail reconnect
replay 444 135
[ "$active" = "$moto" ] && [ "$(grep -c '^P1$' commands)" = 3 ] && ! grep -q stop commands || fail natural
echo '[136.1] [403] [403] D [BT] read goc_serial line:IS1 len:3' >> "$APP"
echo '[136.2] [403] [403] D [BT] read goc_serial line:IB020000000001 len:14' >> "$APP"
step 136
[ -z "$pending" ] || fail guard
echo '[144] [403] [403] D [BT] read goc_serial line:IB020000000003 len:14' >> "$APP"
echo '[144] [403] [403] D [BT] read goc_serial line:SV210112233445566 len:17' >> "$APP"
echo '[144] [403] [403] D [BT] Bluetooth connected:Phone B 02:00:00:00:00:02' >> "$APP"
step 144
[ -z "$pending" ] || fail foreign
echo '[145] [403] [403] D [BT] read goc_serial line:SV210020000000001 len:17' >> "$APP"
echo '[145] [403] [403] D [GalProxy] updateConnectionDevAddr type:2 addr:02:00:00:00:00:01' >> "$APP"
step 145
[ "$pending" = "$fold" ] && [ "$active" = "$moto" ] || fail pending
step 148
grep -q '^LastConnDev = 02:00:00:00:00:01' "$BT" && [ "$(ini_val LastAADevAddr)" = "$fold" ] || fail target
[ "$expected" = "$fold" ] || fail expected
sed -n '190,243p' car.log >> "$APP"
step 155
[ "$active" = "$fold" ] && [ -z "$expected" ] || fail confirm
echo '[156] [403] [403] D [BT] read goc_serial line:IS1 len:3' >> "$APP"
step 156
event ib "$moto"
[ -z "$pending" ] || fail cooldown
echo '[181] [403] [403] D [BT] read goc_serial line:IB020000000002 len:14' >> "$APP"
step 181
step 185
[ "$expected" = "$moto" ] || fail reverse
step 306
[ -z "$expected" ] && [ "$(ini_val LastAADevAddr)" = "$fold" ] || fail rollback
echo "switcherTrigger=$apple" > "$INI"
check_web
[ -z "$expected" ] && [ "$(ini_val LastAADevAddr)" = "$fold" ] || fail web-apple
echo "switcherTrigger=$moto" > "$INI"
check_web
[ "$expected" = "$moto" ] || fail web
cmp -s original.conf "$BT" && cmp -s original.ini "$INI" || fail preservation
cat "$LOG"
echo 'PASS: replay, guard, filtering, both directions, timeout, web, preservation'
