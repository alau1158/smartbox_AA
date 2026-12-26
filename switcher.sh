#!/bin/sh
# smartBox HW601 / 2026081801, v4.3. Started by the gocsdk2 wrapper.
# Keep stock phone selection. Assist only a stalled Android Auto startup.
UD=/mnt/UDISK
LOG=$UD/logs/switcher.log
APP=$UD/logs/app.log
INI=$UD/boxsettings.ini
GOOD=$UD/boxsettings.good
BT=$UD/bluetooth/bt_config.conf
RF=/dev/rf_serial
RUN=/tmp/switcher3
PROC=/proc
WEB=/tmp/boxupdate
PID=/tmp/switcher.pid
GADGET=/sys/kernel/config/usb_gadget/g1
CONTROLLER=/sys/class/udc/10030000.dwc3
now() { cut -d. -f1 < /proc/uptime; }
log() { echo "[$(now)] $*" >> "$LOG"; }
size() { ls -ln "$1" 2>/dev/null | awk 'END {print $5+0}'; }
read_conf() {
    while IFS='=' read -r key val; do
        case "$val" in ''|*[!0-9]*) continue ;; esac
        case "$key" in
            lockout_sec) GUARD=$val ;;
            cooldown_sec) COOL=$val ;;
            bt_takeover) ENABLE=$val ;;
            web_button) BUTTON=$val ;;
            pending_grace_sec) GRACE=$val ;;
            switch_window_sec) WINDOW=$val ;;
            max_retries) LIMIT=$val ;;
            session_switch) SESSION=$val ;;
            startup_recovery) STARTUP=$val ;;
        esac
    done < "$UD/switcher.conf"
}

# Snapshot the eligible phones before reopening BT. Check again at handoff.
# Only export MAC and display name. Never log key material.
candidates() {
    awk '
    function emit() {
        if (length(mac)==12 && mac !~ /[^0-9A-F]/ && name!="" &&
            paired && vendor!="76" && mac!=apple) print mac "|" name
    }
    FNR==NR { if (/^LastCPDevAddr=/) {split($0,a,"="); apple=toupper(a[2]); gsub(/[:\r]/,"",apple)}; next }
    /^\[/ { emit(); mac=toupper($0); gsub(/[^0-9A-Z]/,"",mac)
            name=vendor=""; paired=0; next }
    /^Name = / {name=substr($0,8); gsub(/[\r|]/,"",name)}
    /^LinkKey = [0-9a-fA-F]/ {paired=1}
    /^SdpDiManufacturer = / {vendor=$3; sub(/\r$/,"",vendor)}
    END {emit()}' "$GOOD" "$BT" > "$RUN/phones"
}
listed() {
    case "$1" in ''|*[!0-9A-F]*) return 1 ;; esac
    [ "${#1}" = 12 ] && grep -q "^$1|" "$2"
}
ini_val() { sed -n "s/^$1=//p" "$INI" | tr -d '\r'; }
save_ini() {
    grep -q '^\[General\]' "$INI" && grep -q '^devicename=' "$INI" &&
        grep -q '^LastType=' "$INI" && grep -q '^LastAADevAddr=' "$INI" || return 1
    cmp -s "$INI" "$GOOD" || { cp "$INI" "$GOOD.new" && mv "$GOOD.new" "$GOOD"; }
}
check_web() {
    # Stock server replaces the ini with the POST body. Repair before acting.
    if grep -q '^switcherTrigger=' "$INI"; then
        request=$(ini_val switcherTrigger)
        cp "$GOOD" "$INI.fix" && mv "$INI.fix" "$INI" || return 1
        if [ "$BUTTON" = 1 ] && [ -z "$expected" ] && [ "$request" != "$active" ] &&
           [ "$(ini_val LastType)" = 2 ] && listed "$request" "$RUN/phones"; then
            handoff "$request" web
        else
            log "web request ignored"
        fi
    elif ! save_ini && [ -s "$GOOD" ]; then
        awk -F= 'FILENAME==ARGV[1] {
            if ($1 ~ /^(apchannel|delaystart|audiomode|enabletips|forceshowcarplay|compatibilitymode|gpssync|ledcolor|hwstatus)$/ && $2 ~ /^[0-9]+\r?$/) v[$1]=$2
            next
        }
        $1 in v {print $1 "=" v[$1]; delete v[$1]; next}
        {print}
        END {for(k in v) print k "=" v[k]}' "$INI" "$GOOD" > "$INI.fix" &&
            [ -s "$INI.fix" ] && mv "$INI.fix" "$INI"
    fi
}
patch_web() {
    [ "$BUTTON" = 1 ] || return 0
    for html in "$WEB/index_cptowlcp.html" "$WEB/index_cptowlcp_en.html"; do
        [ -s "$html" ] || continue
        if grep -q 'id="switcherBtn"' "$html" && cmp -s "$RUN/phones" "$RUN/${html##*/}.phones"; then continue; fi
        awk -v phones="$RUN/phones" '
        /<!--switcher3-->/ {skip=1}
        /<!--end-switcher3-->/ {skip=0; next}
        skip {next}
        /<\/body>/ {
            print "<!--switcher3-->"
            print "<div id=\"switcherBtn\" style=\"margin:12px;padding:12px;border:2px solid #07c160\">Switch Android Auto to:<br>"
            while ((getline l < phones)>0) {
                split(l,a,"|"); n=a[2]; gsub(/&/,"\\&amp;",n); gsub(/</,"\\&lt;",n)
                print "<button style=\"padding:12px;margin:4px\" type=\"button\" value=\"" a[1] "\" onclick=\"switcherGo(this.value)\">" n "</button>"
            }
            print "</div><script>function switcherGo(mac){var x=new XMLHttpRequest();x.open(\"POST\",\"/updateboxsettings\",true);x.setRequestHeader(\"Content-Type\",\"application/x-www-form-urlencoded\");x.send(\"switcherTrigger=\"+mac);}</script>"
            print "<!--end-switcher3-->"
        }
        {print}' "$html" > "$RUN/page" && grep -q 'id="switcherBtn"' "$RUN/page" &&
            cat "$RUN/page" > "$html" && cp "$RUN/phones" "$RUN/${html##*/}.phones"
    done
}

send_bt() {
    [ -c "$RF" ] && printf 'AT#%s\r\n' "$1" > "$RF"
}
clear_session() {
    active= addr= starting= tcp= usb=0 power=unknown off_order=0
    tries=0 next_try=0 ready=0 pending= early= last_acl=
    wifi_ok=0 client_fd= usb_mode= unbound_at=
    if [ "$1" != timeout ]; then late= late_tcp=0 late_until=0; fi
}
stop_stack() {
    killall CPAAProxyEx gocsdk2 UpdateServer hostapd 2>/dev/null
    sleep 2
    killall -9 CPAAProxyEx gocsdk2 UpdateServer hostapd 2>/dev/null
    sleep 1
    ! pidof gocsdk2 >/dev/null && ! pidof CPAAProxyEx >/dev/null
}
start_stack() {
    # Inherit the stock PATH, LD_LIBRARY_PATH and hardware variables.
    CPAAProxyEx >/dev/null 2>&1 &
}

# Startup tracking survives the stock 20s timeout/reset cycle, but never
# follows a handoff or an Android Auto negotiation already in progress.
startup_init() {
    boot_target= boot_hu= boot_fallback= boot_on= boot_due= boot_link= boot_page= boot_timeout=
    startup_wait=
    [ "$STARTUP" = 1 ] && [ "$(ini_val LastType)" = 2 ] || return 0
    local saved
    saved=$(ini_val LastAADevAddr)
    listed "$saved" "$RUN/phones" && boot_target=$saved
    return 0
}
startup_event() {
    [ -n "$boot_target" ] || return 0
    case "$1" in
        hu) boot_hu=protocol ;;
        usb) if [ "$boot_hu" = protocol ]; then boot_hu=connected; fi ;;
        proxy_reset)
            # The head unit has tried accessory mode and stock is falling
            # back to direct projection. A PC with ADB never reaches this.
            if [ "$boot_hu" = connected ]; then boot_fallback=1; fi ;;
        usb_mode)
            if [ "$2" = android ] && [ "$boot_fallback" = 1 ] && [ -z "$boot_due" ]; then
                boot_due=$((t + 3))
                log "startup: car detected; waiting for wireless AA"
            fi ;;
        on) boot_on=1 ;;
        usb_timeout) boot_timeout=1; boot_due=; boot_page= boot_link= ;;
        soft_reset|bt_down) boot_link= boot_page= ;;
        page|ib|bt)
            if [ "$2" != "$boot_target" ]; then boot_target=; return 0; fi
            case "$1" in
                page) boot_page=1; boot_due=0 ;;
                ib) boot_due=0 ;;
                bt)
                    boot_due=0
                    if [ -z "$boot_link" ]; then
                        boot_link=$t
                        log "startup: saved phone Bluetooth connected"
                    fi ;;
            esac ;;
        sv|address|start|wifi_ok|tcp)
            log "startup: wireless AA progress ($1); leaving connection to firmware"
            boot_target= ;;
        reset|carplay|disable|off) boot_target= ;;
    esac
}
proxy_busy() {
    # Only established sockets held by the proxy count as an AA session.
    # Web/API clients on 192.168.5.1 belong to other daemons.
    local link ino sockets= busy
    [ -d "$PROC/$1/fd" ] || return 2
    for link in "$PROC/$1"/fd/*; do
        link=$(readlink "$link") || continue
        case "$link" in
            socket:\[*\])
                ino=${link#socket:[}
                ino=${ino%]}
                case "$ino" in ''|*[!0-9]*) continue ;; esac
                sockets="$sockets $ino" ;;
        esac
    done
    [ -n "$sockets" ] || return 1
    busy=$(awk -v sockets="$sockets" '
        BEGIN { n=split(sockets, a, " "); for (i=1; i<=n; i++) held[a[i]]=1 }
        $4=="01" && $2 ~ /^0105A8C0:/ && ($10 in held) {busy=1}
        END {print busy+0}' "$PROC/net/tcp" 2>/dev/null) || return 2
    case "$busy" in
        0) return 1 ;;
        1) return 0 ;;
        *) return 2 ;;
    esac
}
startup_idle() {
    # Fail closed on a stale/partial log, another proxy, an attached
    # accessory or a live AA phone socket. Never stop a projecting session.
    local proxy
    idle_reason=
    proxy=$(pidof CPAAProxyEx)
    case "$proxy" in ''|*[!0-9]*) idle_reason="proxy unavailable"; return 1 ;; esac
    case "$info" in "$PROC/$proxy"/fdinfo/*) ;; *) idle_reason="stale proxy log"; return 1 ;; esac
    if [ "$(readlink "$PROC/$proxy/fd/${info##*/}")" != "$APP" ]; then
        idle_reason="proxy log changed"; return 1
    fi
    if [ -L "$GADGET/configs/c.1/accessory.usb0" ]; then
        idle_reason="USB accessory attached"; return 1
    fi
    proxy_busy "$proxy"
    case $? in
        0) idle_reason="AA phone socket active"; return 1 ;;
        1) ;;
        *) idle_reason="socket check unavailable"; return 1 ;;
    esac
    if ! writer_pos; then
        idle_reason="proxy log unavailable"; return 1
    fi
    if [ "$pos" != "$bytes" ]; then
        idle_reason="log follower behind"; return 1
    fi
    return 0
}
startup_tick() {
    [ -n "$boot_target" ] || return 0
    if [ "$STARTUP" != 1 ] || [ "$t" -gt 90 ] || [ -n "$active$expected$pending$tcp$starting$late$fast" ]; then
        boot_target= startup_wait=
        return 0
    fi
    [ "$boot_fallback" = 1 ] && [ "$boot_on" = 1 ] && [ "$usb" = 0 ] || { startup_wait=; return 0; }
    local action
    if [ "${boot_due:-0}" -gt 0 ] && [ "$t" -ge "$boot_due" ] && [ "$t" -le "$((boot_due + 3))" ]; then
        action=page
    elif [ "$boot_timeout" = 1 ] && [ "$boot_page" = 1 ] && [ -n "$boot_link" ] &&
         [ "$t" -ge "$((boot_link + 8))" ] && [ ! -d "$RUN/startup-restarted" ]; then
        action=restart
    else
        startup_wait=
        return 0
    fi
    candidates
    if [ "$(ini_val LastType)" != 2 ] || [ "$(ini_val LastAADevAddr)" != "$boot_target" ] ||
       ! listed "$boot_target" "$RUN/phones"; then
        boot_target= startup_wait=
        return 0
    fi
    if ! startup_idle; then
        if [ "$startup_wait" != "$idle_reason" ]; then
            log "startup: waiting to recover: $idle_reason"
            startup_wait=$idle_reason
        fi
        return 0
    fi
    startup_wait=
    if [ "$action" = page ]; then
        boot_due=0
        if send_bt "AU$boot_target"; then log "startup: early reconnect sent"
        else log "startup: early reconnect unavailable"; fi
        return 0
    fi
    # Stock has already disconnected/re-paged the same phone, yet no
    # RFCOMM service opened. Reinitialize once, without set_preference.
    mkdir "$RUN/startup-restarted" 2>/dev/null || return 0
    boot_target=
    log "startup: Bluetooth only after stock retry; restarting stack once"
    if ! stop_stack; then
        log "startup: incomplete stop; no further recovery"
        pidof CPAAProxyEx >/dev/null || start_stack
        return 0
    fi
    clear_session
    prime
    start_stack
    log "startup: stock stack relaunched; preferences untouched"
}
set_preference() {
    # Only edit after gocsdk2 exits: it flushes cached state on shutdown.
    # Never remove or rewrite the contents of any paired phone section.
    local colon
    colon=$(echo "$1" | tr A-F a-f | sed 's/../&:/g;s/:$//')
    grep -q "^\\[$colon\\]" "$BT" && grep -q '^LastConnDev = ' "$BT" || return 1
    sed -i "s/^LastConnDev = .*/LastConnDev = $colon/" "$BT" &&
        sed -i "s/^LastAADevAddr=.*/LastAADevAddr=$1/;s/^LastType=.*/LastType=2/" "$INI" &&
        grep -q "^LastConnDev = $colon" "$BT" && [ "$(ini_val LastAADevAddr)" = "$1" ] && save_ini
}
restart_for() {
    local dest
    dest=$1
    fast=
    clear_session
    if ! stop_stack; then
        log "stop failed; leaving preferences untouched"
        pidof CPAAProxyEx >/dev/null || start_stack
        expected=
        return 1
    fi
    if ! set_preference "$dest"; then
        log "preference update failed for $dest"
        [ -z "$previous" ] || set_preference "$previous"
        expected=
    fi
    sync
    prime
    start_stack
    deadline=$(($(now) + WINDOW))
    page_at=0
}
# Only release a configured Android accessory. The stock app responds to
# the accessory closing by resetting AA and reconfiguring the gadget.
release_accessory() {
    local conf
    conf=$GADGET/configs/c.1
    [ -L "$conf/accessory.usb0" ] && [ ! -L "$conf/ffs.adb" ] &&
        [ "$(cat "$GADGET/idVendor")" = 0x18d1 ] &&
        [ "$(cat "$GADGET/idProduct")" = 0x2d00 ] &&
        [ "$(cat "$CONTROLLER/state")" = configured ] &&
        [ "$(cat "$GADGET/UDC")" = 10030000.dwc3 ] &&
        echo "" > "$GADGET/UDC"
}
phone_socket() {
    # Match the logged client descriptor to an established connection
    # on the adapter's Wi-Fi subnet, excluding listeners and loopback.
    awk -v sock="$1" '
        $4=="01" && $2 ~ /^0105A8C0:/ && $3 ~ /^..05A8C0:/ &&
        ("socket:[" $10 "]") == sock {ok=1}
        END {exit !ok}' "$2"
}
live_phone() {
    local proxy socket
    case "$client_fd" in ''|*[!0-9]*) return 1 ;; esac
    proxy=$(pidof CPAAProxyEx)
    case "$proxy" in ''|*[!0-9]*) return 1 ;; esac
    case "$info" in "$PROC/$proxy"/fdinfo/*) ;; *) return 1 ;; esac
    [ "$(readlink "$PROC/$proxy/fd/${info##*/}")" = "$APP" ] || return 1
    socket=$(readlink "$PROC/$proxy/fd/$client_fd") || return 1
    phone_socket "$socket" "$PROC/net/tcp"
}
try_session() {
    [ "$SESSION" = 1 ] && [ -z "$fast_failed" ] && [ "$1" = bt ] || return 1
    if [ "$addr" != "$expected" ] || [ "$(ini_val LastType)" != 2 ]; then
        log "restart: firmware target $addr differs from $expected or mode changed"
        return 1
    fi
    if [ "$active" != "$tcp" ] || [ "$usb" != 1 ] || [ "$power" != on ] || ! live_phone; then
        log "restart: AA client fd=$client_fd not verified"
        return 1
    fi
    release_accessory || { log "restart: Android accessory unavailable"; return 1; }
    # Never carry the incumbent's TCP or USB flags across the release.
    clear_session
    fast=1
    released=$t
    rebound= phone_seen=
    page_at=$((t + 2))
    deadline=$((t + 15))
    log "released AA accessory for $expected; waiting for stock reconnect"
    return 0
}
# In direct mode the firmware can leave USB unbound until a phone connects.
# Only reattach the exact configuration it selected AFTER accepting new TCP.
usb_ready() {
    local conf fn current link
    conf=$GADGET/configs/c.1
    case "$usb_mode" in
        android) fn=ffs.adb; [ "$(cat "$GADGET/idProduct")" = 0x4ee1 ] || return 1 ;;
        aoa) fn=accessory.usb0; [ "$(cat "$GADGET/idProduct")" = 0x2d00 ] || return 1 ;;
        *) return 1 ;;
    esac
    [ -r "$CONTROLLER/state" ] && [ "$(cat "$GADGET/idVendor")" = 0x18d1 ] &&
        [ "$(readlink "$conf/$fn")" = "../../../../usb_gadget/g1/functions/$fn" ] || return 1
    for link in "$conf"/*; do
        if [ -L "$link" ] && [ "$link" != "$conf/$fn" ]; then return 1; fi
    done
    for link in "$GADGET"/configs/*; do [ "$link" = "$conf" ] || return 1; done
    current=$(cat "$GADGET/UDC") && [ -z "$current" ]
}
recover_usb() {
    [ -z "$rebound" ] && [ -n "$usb_mode" ] || return 0
    if [ "$addr" != "$expected" ] || ! usb_ready; then
        unbound_at=
        return 0
    fi
    # Wait for two observations and give the stock USB scripts 3 seconds.
    if [ -z "$unbound_at" ]; then unbound_at=$t; return 0; fi
    [ "$t" -gt "$unbound_at" ] && [ "$t" -ge "$((mode_at + 3))" ] &&
        [ "$SESSION" = 1 ] && [ "$ENABLE" = 1 ] &&
        [ "$(ini_val LastType)" = 2 ] && listed "$expected" "$RUN/phones" &&
        live_phone && usb_ready || return 0
    rebound=1
    if echo 10030000.dwc3 > "$GADGET/UDC" &&
       [ "$(cat "$GADGET/UDC")" = 10030000.dwc3 ]; then
        log "USB rebind verified: $usb_mode for $expected"
    else
        log "USB rebind failed: $usb_mode for $expected"
    fi
}
fallback() {
    log "session switch fallback: $1; restarting for $expected"
    fast_failed=1
    restart_for "$expected"
}
handoff() {
    candidates
    pending=
    listed "$1" "$RUN/phones" && [ "$1" != "$active" ] && [ -z "$expected" ] || return 0
    previous=${active:-$(ini_val LastAADevAddr)}
    listed "$previous" "$RUN/phones" || return 0
    boot_target=
    expected=$1 retries=0
    log "switch $previous -> $expected via $2"
    try_session "$2" || restart_for "$expected"
}
arm() {
    [ "$ENABLE" = 1 ] && [ -n "$active" ] && [ -z "$expected" ] &&
        [ "$power" = on ] && [ "$ready" = 0 ] || return 0
    [ "$off_order" = 0 ] || [ "$tries" -gt 0 ] || return 0
    ready=$((t + GUARD))
    [ "$ready" -ge "$quiet_until" ] || ready=$quiet_until
    log "BT enabled for $active; accepting paired requests at $ready"
}
intent() {
    local first
    [ "$ENABLE" = 1 ] && [ -n "$active" ] && [ "$active" != "$1" ] &&
        [ -z "$expected" ] && [ -z "$pending" ] && [ "$ready" -gt 0 ] &&
        [ "$power" = on ] && listed "$1" "$RUN/paired" || return 0
    # One connection commonly produces SV2, IB and Bluetooth connected.
    # Count only a second occurrence of the same signal, two seconds apart,
    # as a repeat during cooldown. A single early reconnect expires.
    if [ "$t" -lt "$ready" ]; then
        if [ "$early" != "$1" ]; then
            early=$1 first_sv= first_ib= first_bt=
            log "early reconnect from $1 via $2; waiting for repeat until $ready"
        fi
        case "$2" in
            sv) first=$first_sv; first_sv=${first:-$t} ;;
            ib) first=$first_ib; first_ib=${first:-$t} ;;
            bt) first=$first_bt; first_bt=${first:-$t} ;;
            *) return 0 ;;
        esac
        [ -n "$first" ] && [ $((t - first)) -ge 2 ] || return 0
        pending=$1 due=$((t + GRACE)) early=
        [ "$due" -ge "$ready" ] || due=$ready
        log "queued repeat from $pending via $2, active=$active due=$due"
        return 0
    fi
    pending=$1 due=$((t + GRACE)) early=
    log "paired request from $pending via $2, active=$active"
}
event() {
    startup_event "$1" "$2"
    # The firmware can time out after Wi-Fi setup and still accept the
    # same phone's TCP connection a second later. Only keep the candidate
    # across that reset, never the previous session or pending switch.
    if [ -n "$late" ] && [ "$t" -gt "$late_until" ]; then late=; fi
    case "$1" in
        reset) clear_session ;;
        carplay)
            if [ -n "$expected" ]; then log "cancelled switch: CarPlay selected"; fi
            expected= fast=
            clear_session ;;
        soft_reset|proxy_reset)
            if [ -n "$late" ] && [ "$late_tcp" = 0 ]; then clear_session timeout
            else clear_session; fi ;;
        address) addr=$2; late= ;;
        start) starting=$addr; tcp=; wifi_ok=0; late=; client_fd=; usb_mode= unbound_at= ;;
        wifi_ok) wifi_ok=1 ;;
        usb_timeout)
            late=
            if [ "$wifi_ok" = 1 ] && [ -z "$active$tcp" ] && [ "$starting" = "$addr" ] &&
               listed "$starting" "$RUN/phones"; then
                late=$starting late_until=$((t + 4)) late_tcp=0
            fi ;;
        tcp)
            tcp=$starting; starting=; client_fd=$2
            if [ "$fast" = 1 ]; then usb=0 usb_mode= unbound_at=; fi
            if [ -z "$tcp" ] && [ -n "$late" ]; then late_tcp=1; fi ;;
        usb_mode)
            if [ "$fast" = 1 ] && [ -n "$client_fd" ]; then
                usb_mode=$2 mode_at=$t unbound_at=
            fi ;;
        page)
            if [ "$fast" = 1 ]; then
                log "stock reconnect target $2, requested $expected"
                if [ "$2" = "$expected" ] && [ "$page_at" -le "$deadline" ]; then
                    page_at=$((released + 5))
                fi
            fi ;;
        last_aa)
            if [ -n "$late" ] && [ "$late_tcp" = 1 ]; then
                if [ "$late" = "$2" ]; then
                    tcp=$late
                    log "late AA phone TCP after USB timeout: $tcp"
                fi
                late=
            fi ;;
        usb) usb=1 ;;
        disable) off_order=1 ;;
        enable) off_order=0 ;;
        off) power=off; ready=0; early=; pending= ;;
        on) power=on; arm ;;
        ib|sv|bt)
            if [ "$late" != "$2" ]; then late=; fi
            intent "$2" "$1" ;;
    esac
}
tick() {
    startup_tick
    # A new address or RFCOMM alone is not a working AA session.
    if [ "$usb" = 1 ] && [ -n "$tcp" ] && [ "$tcp" != "$active" ]; then
        candidates
        if listed "$tcp" "$RUN/phones"; then
            pending= early= ready=0
            active=$tcp
            cp "$RUN/phones" "$RUN/paired"
            log "AA connected $active (phone TCP + car USB)"
            if [ "$expected" = "$active" ]; then
                if [ "$fast" = 1 ]; then
                    log "session switch completed in $((t - released))s without stack restart"
                fi
                log "switch confirmed $active"
                expected= fast= quiet_until=$((t + COOL))
            elif [ -n "$expected" ]; then
                if [ "$retries" -lt "$LIMIT" ]; then
                    retries=$((retries + 1))
                    log "wrong phone; retry $retries for $expected"
                    restart_for "$expected"
                    return
                fi
                log "retry limit reached; keeping $active"
                expected= fast= quiet_until=$((t + COOL))
            fi
        fi
    fi
    if [ -n "$expected" ]; then
        if [ "$fast" = 1 ]; then
            # Keep the 15s deadline without TCP. A late target gets 7s for
            # USB, once per handoff, even if the firmware resets again.
            if [ "$tcp" = "$expected" ] && [ -z "$phone_seen" ] && [ "$t" -le "$deadline" ]; then
                phone_seen=1
                [ "$deadline" -ge "$((t + 7))" ] || deadline=$((t + 7))
                log "target TCP accepted after $((t - released))s; waiting for USB until $deadline"
            fi
            if [ "$t" -ge "$deadline" ]; then
                fallback "no confirmed AA after $((t - released))s, tcp=${tcp:-none} mode=${usb_mode:-none} rebind=${rebound:-0}"
            elif [ "$tcp" = "$expected" ]; then
                recover_usb
            elif [ "$t" -ge "$page_at" ] && [ "$power" != off ] && [ -z "$tcp$starting" ]; then
                send_bt "AU$expected" && log "session reconnect requested for $expected"
                page_at=$((released + 23))
            fi
            return
        fi
        if [ "$t" -ge "$deadline" ]; then
            log "switch timed out, returning to $previous"
            expected= quiet_until=$((t + COOL))
            restart_for "$previous"
        elif [ "$power" = on ] && [ -z "$tcp$starting" ]; then
            if [ "$page_at" = 0 ]; then
                page_at=$((t + 3))
            elif [ "$t" -ge "$page_at" ]; then
                send_bt "AU$expected" && log "requested reconnect to $expected"
                page_at=$((deadline + 1))
            fi
        fi
        return
    fi
    if [ "$ENABLE" != 1 ] || [ -z "$active" ]; then
        pending= early= ready=0
        return 0
    fi
    arm
    [ "$t" -lt "$ready" ] || early=
    if [ "$off_order" = 1 ] && [ "$power" = off ] && [ "$tries" -lt 2 ] && [ "$t" -ge "$next_try" ]; then
        tries=$((tries + 1))
        next_try=$((t + 5))
        if send_bt P1; then log "P1 sent after AA shutdown of BT (try $tries)"
        else log "P1 write failed"; fi
    fi
    # Persist only link state for diagnosis; a low-level ACL is not enough
    # to initiate a switch. The original bt.log lives in RAM.
    if [ "$power" = on ] && [ -s /tmp/logs/bt.log ]; then
        acl=$(awk '/acl_state_changed_cb/ {s=$0} END{print s}' /tmp/logs/bt.log)
        if [ -n "$acl" ] && [ "$acl" != "$last_acl" ]; then
            last_acl=$acl
            log "BT link: ${acl##*acl_state_changed_cb}"
        fi
    fi
    if [ -n "$pending" ] && [ "$t" -ge "$due" ]; then
        handoff "$pending" bt
    fi
}

# CPAAProxyEx rewinds its open log at 256 KiB. Once it wraps, the file
# size stays constant. Only the writer's position marks the end of fresh data.
writer_pos() {
    local pid fd key
    if [ -z "$info" ] || [ ! -r "$info" ]; then
        info=
        for pid in $(pidof CPAAProxyEx); do
            for fd in "$PROC/$pid/fd/3" "$PROC/$pid/fd/"*; do
                [ "$(readlink "$fd")" = "$APP" ] || continue
                info=$PROC/$pid/fdinfo/${fd##*/}
                break 2
            done
        done
    fi
    [ -n "$info" ] && read -r key pos < "$info" && [ "$key" = pos: ] || return 1
    case "$pos" in ''|*[!0-9]*) return 1 ;; esac
}
prime() {
    info=
    if writer_pos; then bytes=$pos; else bytes=$(size "$APP"); fi
}
consume() {
    local first end kind value
    [ "$1" -gt "$bytes" ] || return 0
    first=$((bytes / 4096))
    end=$((($1 + 4095) / 4096))
    dd if="$APP" bs=4096 skip="$first" count=$((end - first)) 2>/dev/null |
    LC_ALL=C awk -v base=$((first * 4096)) -v start="$bytes" -v limit="$1" '
    function norm(s) {gsub(/[:\r]/,"",s); return toupper(s)}
    BEGIN {done=start}
    {
        # A record can straddle two polls. Do not consume an incomplete
        # line or bytes beyond the cursor (old log contents after a wrap).
        prev=base; base+=length($0)+1
        if (base>limit) exit
        if (base<=start) next
        done=base
        if (prev<start) $0=substr($0,start-prev+1)
    }
    /CPAAProxe .* start!/ {print "reset"}
    /updateConnectionDevAddr type:1/ {print "carplay"}
    /HU reported protocol version/ {print "hu"}
    /resetAutoConnection proxyMode/ {print "proxy_reset"; next}
    /stop auto session|resetAutoConnection/ {print "soft_reset"}
    /blueToothDisconnected|read goc_serial line:IA/ {print "bt_down"}
    /Received WifiStartResponse successed/ {print "wifi_ok"}
    /wait usb connect timeout/ {print "usb_timeout"}
    /getLastConnDevAddr type:2 addr:/ {sub(/^.*addr:/,""); print "last_aa",norm($0)}
    /updateConnectionDevAddr type:2 addr:/ {sub(/^.*addr:/,""); print "address",norm($0)}
    /start wireless auto session/ {print "start"}
    /Auto tcp server accept phone client:[0-9]+\r?$/ {sub(/^.*client:/,""); print "tcp",norm($0)}
    /switch usb to android mode/ {print "usb_mode android"}
    /switch usb to aoa mode/ {print "usb_mode aoa"}
    /write cmd:AT#AU/ {sub(/^.*AT#AU/,""); print "page",norm(substr($0,1,12))}
    /auto usb connected/ {print "usb"}
    /write cmd:AT#P0/ {print "disable"}
    /write cmd:AT#P1/ {print "enable"}
    /read goc_serial line:IS0 / {print "off"}
    /read goc_serial line:IS1 / {print "on"}
    /read goc_serial line:IB/ {sub(/^.*line:IB/,""); print "ib",norm(substr($0,1,12))}
    /read goc_serial line:SV2[0-9]0/ {sub(/^.*line:SV2[0-9]0/,""); print "sv",norm(substr($0,1,12))}
    /Bluetooth connected:/ {print "bt",norm($NF)}
    END {print "bytes",done}' > "$RUN/events" || return 1
    while read -r kind value; do
        if [ "$kind" = bytes ]; then bytes=$value; else event "$kind" "$value"; fi
    done < "$RUN/events"
}
poll_app() {
    local eof
    writer_pos || return 0
    if [ "$pos" -lt "$bytes" ]; then
        eof=$(size "$APP")
        # Finish the old tail before consuming the new head. If the
        # firmware replaced the file outright there is no old tail.
        if [ "$eof" -ge 262144 ] && [ "$bytes" -ge 245760 ]; then
            consume "$eof"
        fi
        log "app.log rewind to $pos; following writer"
        bytes=0
    fi
    consume "$pos"
}
main() {
    if [ -s "$PID" ] && kill -0 "$(cat "$PID")" 2>/dev/null; then exit 0; fi
    # The firmware wrapper inherits the proxy's app.log and listening
    # sockets. Do not hold them open or pass a stale cursor to a new proxy.
    if [ "$(readlink /proc/$$/fd/3)" = "$APP" ]; then
        exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-
    fi
    echo $$ > "$PID"
    mkdir -p "$RUN"
    GUARD=2 COOL=8 ENABLE=1 BUTTON=1 GRACE=3 WINDOW=120 LIMIT=1 SESSION=0 STARTUP=0
    read_conf
    clear_session
    expected= quiet_until=0
    prime
    save_ini || [ -s "$GOOD" ] || exit 1
    candidates
    startup_init
    log "switcher v4.3 pid=$$ writer=$info offset=$bytes guard=$GUARD cooldown=$COOL session=$SESSION startup=$STARTUP"
    refresh=0
    while :; do
        sleep 1
        t=$(now)
        if [ "$t" -ge "$refresh" ]; then
            read_conf
            candidates
            patch_web
            refresh=$((t + 5))
            if [ "$(size "$LOG")" -gt 48000 ]; then mv "$LOG" "$LOG.prev"; fi
        fi
        check_web
        poll_app
        tick
    done
}
main
