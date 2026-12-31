#!/bin/bash
# WideAwake privileged helper (v5)
#
# Watches /tmp/wideawake.state (written by the menu-bar app):
#   "1" -> pmset -a disablesleep 1  (lid closed stays awake)
#   "0" -> pmset -a disablesleep 0  (normal sleep)
#
# Behavior:
#   - State "1" with a live app: disables lid-closed sleep (disablesleep 1).
#   - State "0" with a live app and the lid closed: forces sleep once per lid
#     close, so the lid behaves normally even when other apps hold sleep
#     assertions. Waking with the lid still closed does not sleep again until
#     the lid opens and closes, or the toggle is switched back on.
#   - App not running: restores disablesleep 0 and does not force sleep.
#   - Battery floor: on battery at <= BATTERY_FLOOR% with the lid closed,
#     normal sleep is restored and the Mac is put to sleep.
#   - Daemon exit: restores disablesleep 0.

export PATH=/usr/bin:/bin:/usr/sbin:/sbin

STATE_FILE="/tmp/wideawake.state"
PID_FILE="/tmp/wideawake.pid"
LOG_FILE="/var/log/wideawake-helper.log"
BATTERY_FLOOR=15
FLOOR_TRIPPED=0
CLOSE_SLEEP_DONE=0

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

    LID_CLOSED=0
    lid_closed && LID_CLOSED=1

    WANT=0
    if [ "$RAW" = "1" ] && app_alive; then
        WANT=1
    fi

    # A new lid close gets one forced sleep; reset when the lid opens.
    if [ "$LID_CLOSED" = "0" ]; then
        CLOSE_SLEEP_DONE=0
    fi

    # Clear a tripped floor once the situation changes
    if ! on_battery || [ "$LID_CLOSED" = "0" ]; then
        FLOOR_TRIPPED=0
    fi

    # Battery floor check: low battery + lid closed + running on battery
    if [ "$WANT" = "1" ] && [ "$FLOOR_TRIPPED" = "0" ] && [ "$LID_CLOSED" = "1" ] && on_battery; then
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

    # Switching Lid-Closed Mode back on arms the next toggle-off sleep.
    if [ "$WANT" = "1" ]; then
        CLOSE_SLEEP_DONE=0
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

    # Lid closed and WideAwake is not keeping it awake: sleep once per lid close,
    # even if other apps hold sleep assertions.
    if [ "$WANT" = "0" ] && [ "$LID_CLOSED" = "1" ] && [ "$CLOSE_SLEEP_DONE" = "0" ] && app_alive; then
        log "lid closed, forcing sleep"
        /usr/bin/pmset sleepnow >/dev/null 2>&1
        CLOSE_SLEEP_DONE=1
        sleep 10 & wait $!
        continue
    fi

    sleep 2 & wait $!
done
