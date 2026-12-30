#!/bin/bash
# WideAwake privileged helper (v4)
#
# Watches /tmp/wideawake.state (written by the menu-bar app):
#   "1" -> pmset -a disablesleep 1  (lid closed stays awake)
#   "0" -> pmset -a disablesleep 0  (normal sleep)
#
# Safety rails (so a connected monitor can never trap the Mac awake forever):
#   1. Battery floor: on battery at <= BATTERY_FLOOR% with the lid closed,
#      normal sleep is restored and the Mac is put to sleep.
#      The floor clears when the Mac is plugged in or the lid is opened.
#   2. If the state file says "0" or the menu-bar app is no longer running,
#      disablesleep is restored to 0.
#   3. When this daemon stops, disablesleep is restored to 0.

export PATH=/usr/bin:/bin:/usr/sbin:/sbin

STATE_FILE="/tmp/wideawake.state"
PID_FILE="/tmp/wideawake.pid"
LOG_FILE="/var/log/wideawake-helper.log"
BATTERY_FLOOR=15
FLOOR_TRIPPED=0

restore_on_exit() {
    /usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1
    exit 0
}
trap restore_on_exit TERM INT HUP

log() {
    echo "$(/bin/date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG_FILE" 2>/dev/null
}

# True only if the PID file is a regular file (not a symlink) holding the PID
# of a live process. Prevents a stale/forged PID file from keeping sleep disabled.
app_alive() {
    local pid
    [ -f "$PID_FILE" ] && [ ! -L "$PID_FILE" ] || return 1
    pid=$(head -c 16 "$PID_FILE" 2>/dev/null | tr -d '[:space:]')
    case "$pid" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$pid" -gt 1 ] || return 1
    kill -0 "$pid" 2>/dev/null
}

# Read the app's requested state, refusing symlinks and capping the read size.
read_state() {
    local raw=""
    if [ -f "$STATE_FILE" ] && [ ! -L "$STATE_FILE" ]; then
        raw=$(head -c 16 "$STATE_FILE" 2>/dev/null | tr -d '[:space:]')
    fi
    echo "$raw"
}

lid_closed() {
    /usr/sbin/ioreg -r -k AppleClamshellState -d 4 2>/dev/null | grep -q '"AppleClamshellState" = Yes'
}

on_battery() {
    /usr/bin/pmset -g batt 2>/dev/null | grep -q "Battery Power"
}

battery_percent() {
    /usr/bin/pmset -g batt 2>/dev/null | grep -oE '[0-9]+%' | head -1 | tr -d '%'
}

current_disablesleep() {
    local v
    v=$(/usr/bin/pmset -g 2>/dev/null | awk '/SleepDisabled/ {print $2}' | head -1)
    [ -z "$v" ] && v=0
    echo "$v"
}

# Start clean on load
/usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1

while true; do
    RAW=$(read_state)

    WANT=0
    if [ "$RAW" = "1" ] && app_alive; then
        WANT=1
    fi

    # Clear a tripped floor once the situation changes
    if ! on_battery || ! lid_closed; then
        FLOOR_TRIPPED=0
    fi

    # Battery floor check: low battery + lid closed + running on battery
    if [ "$WANT" = "1" ] && [ "$FLOOR_TRIPPED" = "0" ] && on_battery && lid_closed; then
        PCT=$(battery_percent)
        if [ -n "$PCT" ] && [ "$PCT" -le "$BATTERY_FLOOR" ]; then
            log "battery floor reached (${PCT}%), restoring normal sleep"
            FLOOR_TRIPPED=1
        fi
    fi

    # Floor trip overrides the awake request
    if [ "$FLOOR_TRIPPED" = "1" ]; then
        WANT=0
    fi

    # Apply disablesleep if it changed
    CURRENT=$(current_disablesleep)
    if [ "$CURRENT" != "$WANT" ]; then
        /usr/bin/pmset -a disablesleep "$WANT" >/dev/null 2>&1
    fi

    # Put the Mac to sleep while the battery floor is tripped
    if [ "$FLOOR_TRIPPED" = "1" ]; then
        /usr/bin/pmset sleepnow >/dev/null 2>&1
        sleep 10 & wait $!
        continue
    fi

    sleep 2 & wait $!
done
