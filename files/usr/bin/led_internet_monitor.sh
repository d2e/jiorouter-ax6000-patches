#!/bin/sh
# LED Internet & Status Monitor for JioRouter AX6000
#
# States (in priority order):
#   Booting:                Red Blinking
#   Offline / No Route:     Red Solid    (critical: active during Night Mode)
#   WAN Up, DNS Failing:    Amber Solid  (critical: active during Night Mode)
#   Night / Stealth Mode:   All Off      (23:00-07:00 local time when healthy)
#   USB / Cellular Failover:Purple Solid (Red + Blue)
#   VPN Active (WG/TS/TUN): Blue Solid
#   Internet Connected:     Green Solid

PATH="${PATH:-/usr/sbin:/usr/bin:/sbin:/bin}"

[ -r /etc/default/led_internet_monitor ] && . /etc/default/led_internet_monitor

PING_TARGET="${PING_TARGET:-1.1.1.1}"
PING_TIMEOUT="${PING_TIMEOUT:-2}"
DNS_TEST_HOST="${DNS_TEST_HOST:-one.one.one.one}"
DNS_TIMEOUT="${DNS_TIMEOUT:-3}"
DNS_CHECK_EVERY="${DNS_CHECK_EVERY:-3}"
REQUIRED_SUCCESS="${REQUIRED_SUCCESS:-2}"
REQUIRED_FAILURE="${REQUIRED_FAILURE:-2}"
REQUIRED_DNS_FAILURE="${REQUIRED_DNS_FAILURE:-2}"
CHECK_INTERVAL="${CHECK_INTERVAL:-3}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-30}"

NIGHT_MODE_ENABLED="${NIGHT_MODE_ENABLED:-1}"
NIGHT_START="${NIGHT_START:-23}"
NIGHT_END="${NIGHT_END:-7}"
NIGHT_TZ="${NIGHT_TZ:-IST-5:30}"

LED_RED="${LED_RED:-/sys/class/leds/red:status}"
LED_GREEN="${LED_GREEN:-/sys/class/leds/green:status}"
LED_BLUE="${LED_BLUE:-/sys/class/leds/blue:status}"

log_msg()
{
    logger -t internet-led "$*"
}

led_exists()
{
    [ -d "$1" ] && [ -f "$1/brightness" ]
}

if ! led_exists "$LED_RED" || ! led_exists "$LED_GREEN"; then
    log_msg "ERROR: Required status LEDs (red/green) are missing"
    exit 1
fi

led_trigger_none()
{
    local led="$1"
    [ -f "$led/trigger" ] && echo none > "$led/trigger" 2>/dev/null || true
}

led_set()
{
    local led="$1"
    local val="$2"
    led_exists "$led" || return 0
    led_trigger_none "$led"
    echo "$val" > "$led/brightness" 2>/dev/null || true
}

set_rgb()
{
    led_set "$LED_RED" "$1"
    led_set "$LED_GREEN" "$2"
    led_set "$LED_BLUE" "$3"
}

set_boot()
{
    led_set "$LED_GREEN" 0
    led_set "$LED_BLUE" 0

    if [ -f "$LED_RED/trigger" ]; then
        echo timer > "$LED_RED/trigger" 2>/dev/null || true
        [ -f "$LED_RED/delay_on" ] && echo 500 > "$LED_RED/delay_on" 2>/dev/null || true
        [ -f "$LED_RED/delay_off" ] && echo 500 > "$LED_RED/delay_off" 2>/dev/null || true
    else
        led_set "$LED_RED" 1
    fi
}

apply_state()
{
    local state="$1"
    local dev="$2"

    case "$state" in
        OFFLINE)
            log_msg "State -> OFFLINE (No route / ping failed) -> LED RED"
            set_rgb 1 0 0
            ;;
        DNS_FAIL)
            log_msg "State -> DNS_FAIL (WAN $dev up, DNS failing) -> LED AMBER"
            set_rgb 1 1 0
            ;;
        NIGHT_QUIET)
            log_msg "State -> NIGHT_QUIET (Stealth hours) -> LED OFF"
            set_rgb 0 0 0
            ;;
        USB_WAN)
            log_msg "State -> USB_WAN (Cellular/USB failover via $dev) -> LED PURPLE"
            set_rgb 1 0 1
            ;;
        VPN)
            log_msg "State -> VPN (Tunnel active, route via $dev) -> LED BLUE"
            set_rgb 0 0 1
            ;;
        ONLINE)
            log_msg "State -> ONLINE (Connected via $dev, DNS healthy) -> LED GREEN"
            set_rgb 0 1 0
            ;;
    esac
}

get_route_device()
{
    local route
    local dev

    route="$(ip -4 route get "$PING_TARGET" 2>/dev/null)"
    [ -n "$route" ] || return 1

    dev="$(echo "$route" | sed -n 's/.* dev \([^ ]*\).*/\1/p' | awk '{print $1}')"
    [ -n "$dev" ] && echo "$dev"
}

check_internet()
{
    local dev="$1"
    [ -n "$dev" ] || return 1
    ping -4 -c 1 -W "$PING_TIMEOUT" -I "$dev" "$PING_TARGET" >/dev/null 2>&1
}

check_dns()
{
    if command -v timeout >/dev/null 2>&1; then
        timeout "$DNS_TIMEOUT" nslookup "$DNS_TEST_HOST" >/dev/null 2>&1
    else
        nslookup "$DNS_TEST_HOST" >/dev/null 2>&1
    fi
}

is_usb_wan()
{
    case "$1" in
        usb*|wwan*|rndis*|eth[1-9]*) return 0 ;;
        *) return 1 ;;
    esac
}

is_vpn_active()
{
    case "$1" in
        tailscale*|wg*|tun*|tap*) return 0 ;;
    esac

    ip -o link show up 2>/dev/null | grep -qE '^[0-9]+: (tailscale|wg|tun|tap)[0-9]*[:@]'
}

is_night_time()
{
    local hour

    [ "$NIGHT_MODE_ENABLED" = "1" ] || return 1
    hour="$(TZ="$NIGHT_TZ" date +%H 2>/dev/null)" || return 1
    hour="${hour#0}"
    [ -n "$hour" ] || hour=0

    if [ "$NIGHT_START" -gt "$NIGHT_END" ]; then
        [ "$hour" -ge "$NIGHT_START" ] || [ "$hour" -lt "$NIGHT_END" ]
    elif [ "$NIGHT_START" -lt "$NIGHT_END" ]; then
        [ "$hour" -ge "$NIGHT_START" ] && [ "$hour" -lt "$NIGHT_END" ]
    else
        return 1
    fi
}

log_msg "Starting JioRouter LED Status Monitor (5-state + Night Mode)"
set_boot

LAST_STATE="BOOTING"
SUCCESS_COUNT=0
FAILURE_COUNT=0
DNS_FAIL_COUNT=0
DNS_CHECK_COUNTER=0

while true; do
    UPTIME="$(awk '{print int($1)}' /proc/uptime 2>/dev/null || echo 0)"
    ROUTE_DEV="$(get_route_device)"
    TARGET_STATE=""

    if [ -n "$ROUTE_DEV" ] && check_internet "$ROUTE_DEV"; then
        SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
        FAILURE_COUNT=0
    else
        FAILURE_COUNT=$((FAILURE_COUNT + 1))
        SUCCESS_COUNT=0
        DNS_FAIL_COUNT=0
        DNS_CHECK_COUNTER=0
    fi

    if [ "$SUCCESS_COUNT" -ge "$REQUIRED_SUCCESS" ]; then
        if [ "$DNS_FAIL_COUNT" -gt 0 ] || [ "$DNS_CHECK_COUNTER" -eq 0 ]; then
            if check_dns; then
                DNS_FAIL_COUNT=0
            else
                DNS_FAIL_COUNT=$((DNS_FAIL_COUNT + 1))
            fi
        fi
        DNS_CHECK_COUNTER=$(( (DNS_CHECK_COUNTER + 1) % DNS_CHECK_EVERY ))

        if [ "$DNS_FAIL_COUNT" -ge "$REQUIRED_DNS_FAILURE" ]; then
            TARGET_STATE="DNS_FAIL"
        elif is_night_time; then
            TARGET_STATE="NIGHT_QUIET"
        elif is_usb_wan "$ROUTE_DEV"; then
            TARGET_STATE="USB_WAN"
        elif is_vpn_active "$ROUTE_DEV"; then
            TARGET_STATE="VPN"
        else
            TARGET_STATE="ONLINE"
        fi
    elif [ "$FAILURE_COUNT" -ge "$REQUIRED_FAILURE" ] && [ "$UPTIME" -ge "$BOOT_TIMEOUT" ]; then
        TARGET_STATE="OFFLINE"
    fi

    if [ -n "$TARGET_STATE" ] && [ "$TARGET_STATE" != "$LAST_STATE" ]; then
        apply_state "$TARGET_STATE" "$ROUTE_DEV"
        LAST_STATE="$TARGET_STATE"
    fi

    sleep "$CHECK_INTERVAL"
done
