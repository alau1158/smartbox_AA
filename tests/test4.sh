#!/bin/sh
# Offline only. Use fake configfs entries, phone sockets and stock commands.
UD=$PWD
APP=$UD/input LOG=$UD/trace RUN=$UD/run
BT=$UD/bluetooth/bt_config.conf INI=$UD/boxsettings.ini GOOD=$UD/boxsettings.good
GADGET=$UD/g1 CONTROLLER=$UD/udc
conf=$GADGET/configs/c.1
fold=020000000001 moto=020000000002
now() { echo "$t"; }
send_bt() { echo "$1" >> commands; }
stop_stack() { echo stop >> commands; }
start_stack() { echo start >> commands; }
sync() { :; }
writer_pos() { pos=$(size "$APP"); }
live_phone() { [ "$client_fd" = 14 ] && phone_socket 'socket:[180]' "$UD/sockets"; }
fail() { echo "FAIL: $*"; cat "$LOG" commands; exit 1; }
step() { t=$1; poll_app || fail poll; tick; }
feed() { sed -n "$1,$2 p" car.log >> "$APP"; step "$3"; }
bind_usb() { echo 10030000.dwc3 > "$GADGET/UDC"; }
bound() { [ "$(cat "$GADGET/UDC")" = 10030000.dwc3 ]; }
mkdir -p "$RUN" "$conf" "$CONTROLLER"
ln -s "$UD" "$conf/accessory.usb0" || exit 1
grep -q '^LinkKey = f-test$' "$BT" || exit 1
cp "$BT" original.conf
cp "$INI" original.ini
begin() {
    cp original.conf "$BT"
    cp original.ini "$INI"
    : > "$LOG"
    : > "$APP"
    : > commands
    bind_usb
    echo 0x18d1 > "$GADGET/idVendor"
    echo 0x2d00 > "$GADGET/idProduct"
    echo configured > "$CONTROLLER/state"
    echo '0: 0105A8C0:ABCD 0A05A8C0:0123 01 0 0 0 0 0 180' > sockets
    clear_session
    fast_failed= fast= expected= quiet_until=0
    read_conf
    [ "$SESSION" = 1 ] || fail session-config
    save_ini || fail ini
    candidates
    prime
    feed 190 243 34
    event on
    step 37
    [ "$active" = "$fold" ] && [ "$client_fd" = 14 ] || fail startup
    feed 394 403 40
    [ "$pending" = "$moto" ] && [ "$addr" = "$moto" ] || fail candidate
    echo '[42.2] [403] [403] D [GalProxy] Auto tcp server accept phone client:19, but auto is connected, close socket' >> "$APP"
    step 42
    [ -z "$expected" ] && bound || fail grace
}
release() {
    step 43
    [ "$fast" = 1 ] && [ "$expected" = "$moto" ] && [ -z "$active$tcp" ] &&
        [ "$usb" = 0 ] && ! bound && ! grep -q stop commands || fail release
}
begin
release
bind_usb
# Recorded direct-mode reset and new session. The old page goes to Fold6.
feed 348 393 44
step 45
grep -q "^AU$moto$" commands || fail page
feed 394 417 46
event usb
feed 418 443 50
[ -z "$active" ] && [ "$tcp" = "$moto" ] || fail premature
feed 444 444 51
[ "$active" = "$moto" ] && [ -z "$fast$expected" ] && [ "$quiet_until" = 59 ] &&
    ! grep -q stop commands && grep -q 'without stack restart' "$LOG" || fail fast-switch
cmp -s "$BT" original.conf && cmp -s "$INI" original.ini || fail preferences
begin
release
bind_usb
event page "$moto"
step 46
! grep -q '^AU' commands || fail duplicate-page
step 48
step 57
[ "$(grep -c '^AU' commands)" = 1 ] && [ "$fast" = 1 ] || fail repeated-page
step 58
[ -z "$fast" ] && [ "$fast_failed" = 1 ] && [ "$expected" = "$moto" ] &&
    [ "$(grep -c '^stop$' commands)" = 1 ] || fail timeout
step 178
[ -z "$expected" ] && [ "$(ini_val LastAADevAddr)" = "$fold" ] || fail rollback
begin
release
step 46
[ "$fast" = 1 ] && ! bound && ! grep -q stop commands || fail early-watchdog
step 58
grep -q 'no confirmed AA' "$LOG" && grep -q stop commands || fail stuck
begin
release
bind_usb
feed 190 243 51
[ "$retries" = 1 ] && [ -z "$fast" ] && grep -q stop commands || fail wrong-phone
feed 190 243 63
[ "$active" = "$fold" ] && [ -z "$expected" ] &&
    [ "$(grep -c '^stop$' commands)" = 1 ] || fail retry-limit
begin
release
bind_usb
event carplay
step 65
[ -z "$fast$expected" ] && ! grep -q stop commands || fail carplay
for reason in adb wrong-target closed wrong-socket loopback disabled failed web; do
    begin
    case "$reason" in
        adb) echo 0x4ee1 > "$GADGET/idProduct" ;;
        wrong-target) event address "$fold" ;;
        closed) sed -i 's/ 01 / 08 /' sockets ;;
        wrong-socket) sed -i 's/ 180$/ 181/' sockets ;;
        loopback) sed -i 's/0A05A8C0/0100007F/' sockets ;;
        disabled) SESSION=0 ;;
        failed) fast_failed=1 ;;
        web) handoff "$moto" web ;;
    esac
    step 43
    bound && [ -z "$fast" ] && grep -q stop commands || fail "unsafe: $reason"
done
echo 'PASS: session switch, fresh USB, paging, timeout, rollback, retry, CarPlay and eight fallback cases'
