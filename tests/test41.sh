#!/bin/sh
# Only run in a scratch directory with fake bonds and mock configfs.
UD=$PWD RUN=$PWD/run APP=$PWD/input LOG=$PWD/trace
BT=$UD/bluetooth/bt_config.conf INI=$UD/boxsettings.ini GOOD=$UD/boxsettings.good
GADGET=$UD/g1 CONTROLLER=$UD/udc
conf=$GADGET/configs/c.1
fold=020000000001 moto=020000000002
now() { echo "$t"; }
writer_pos() { pos=$(size "$APP"); }
live_phone() { [ "$live" = 1 ] && { [ "$client_fd" = 15 ] || [ "$client_fd" = 19 ]; }; }
send_bt() { echo "$1" >> commands; }
stop_stack() { echo stop >> commands; }
start_stack() { echo start >> commands; }
sync() { :; }
fail() { echo "FAIL: $*"; cat "$LOG" commands; exit 1; }
step() { t=$1; poll_app || fail poll; tick; }
feed() { sed -n "$1,$2 p" car4.log >> "$APP"; step "$3"; }
bound() { [ "$(cat "$GADGET/UDC")" = 10030000.dwc3 ]; }
mode() {
    rm -f "$conf/ffs.adb" "$conf/accessory.usb0"
    echo "$1" > "$GADGET/idProduct"
    ln -s "../../../../usb_gadget/g1/functions/$2" "$conf/$2" || exit 1
}
grep -q '^LinkKey = f-test$' "$BT" || exit 1
mkdir -p "$RUN" "$conf" "$CONTROLLER"
read_conf
begin() {
    : > "$LOG"
    : > "$APP"
    : > commands
    echo 0x18d1 > "$GADGET/idVendor"
    mode 0x2d00 accessory.usb0
    echo configured > "$CONTROLLER/state"
    echo 10030000.dwc3 > "$GADGET/UDC"
    clear_session
    live=1 fast_failed= fast= expected= quiet_until=0
    save_ini || fail ini
    candidates
    prime
    # Last car run through v4's three-second watchdog.
    feed 1 11 153
    feed 12 12 155
    feed 13 13 157
    feed 14 15 180
    step 183
    [ "$fast" = 1 ] && ! bound || fail release
    echo 'not attached' > "$CONTROLLER/state"
    feed 16 22 184
    step 186
    [ "$fast" = 1 ] && [ "$expected" = "$fold" ] && ! bound &&
        ! grep -q stop commands || fail premature-fallback
}
begin
step 188
step 191
[ "$(grep -c "^AU$fold" commands)" = 1 ] && ! bound || fail before-tcp
# Simulated continuation using the later Fold6 events at new poll times.
feed 23 26 193
feed 27 30 197
mode 0x4ee1 ffs.adb
step 198
step 199
! bound && [ "$fast" = 1 ] || fail late-phone
step 200
bound && [ -z "$active" ] || fail rebind
mode 0x2d00 accessory.usb0
feed 31 33 201
feed 34 34 202
[ "$active" = "$fold" ] && [ -z "$fast$expected" ] &&
    ! grep -q stop commands || fail confirmation
begin
feed 23 31 189
step 191
step 192
bound || fail accessory-rebind
echo "" > "$GADGET/UDC"
step 193
step 196
! bound || fail duplicate-rebind
step 198
grep -q stop commands && [ "$fast_failed" = 1 ] || fail timeout
for reason in stale wrong-phone carplay reset dead-socket unknown-id ambiguous already-bound; do
    begin
    feed 23 30 189
    case "$reason" in
        stale) : ;; # The accessory left by the old phone is still present.
        wrong-phone) event usb_mode aoa; event address "$moto" ;;
        carplay) event usb_mode aoa; event carplay ;;
        reset) event usb_mode aoa; event soft_reset ;;
        dead-socket) event usb_mode aoa; live=0 ;;
        unknown-id) event usb_mode aoa; echo 0x1234 > "$GADGET/idVendor" ;;
        ambiguous) event usb_mode aoa; ln -s nowhere "$conf/ffs.adb" ;;
        already-bound) event usb_mode aoa; echo other > "$GADGET/UDC" ;;
    esac
    step 190
    step 192
    step 194
    ! bound && ! grep -q 'USB rebind' "$LOG" || fail "$reason"
done
echo 'PASS: v4 car watchdog replay, delayed TCP, one rebind in each USB mode, timeout and eight exclusions'
