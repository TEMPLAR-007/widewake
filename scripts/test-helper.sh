#!/bin/bash
# Sandboxed regression tests for helper/helper.sh
#
# Replaces pmset/ioreg with stubs and runs the real helper loop in a temp
# directory. No root privileges or real power settings are touched.
#
# Usage: ./scripts/test-helper.sh

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
HELPER_SRC="$PROJECT_ROOT/helper/helper.sh"

PASS=0
FAIL=0
check() { # check <description> <actual> <expected>
    if [ "$2" = "$3" ]; then
        echo "  ✅ $1"
        PASS=$((PASS + 1))
    else
        echo "  ❌ $1 (expected '$3', got '$2')"
        FAIL=$((FAIL + 1))
    fi
}

run_suite() {
    local sandbox
    sandbox=$(mktemp -d "${TMPDIR:-/tmp}/wideawake-helper-test.XXXXXX")
    local stub="$sandbox/bin"
    mkdir -p "$stub"

    # --- Stub pmset ---
    cat > "$stub/pmset" <<'EOF'
#!/bin/bash
STUB_DIR="$(cd "$(dirname "$0")/.." && pwd)"
echo "pmset $*" >> "$STUB_DIR/pmset.calls"
case "$*" in
    "-a disablesleep 0") echo 0 > "$STUB_DIR/disablesleep" ;;
    "-a disablesleep 1") echo 1 > "$STUB_DIR/disablesleep" ;;
    "-a disablesleep"*) ;;
    "sleepnow") echo "sleepnow" >> "$STUB_DIR/sleepnow.calls" ;;
    "-g batt")
        cat "$STUB_DIR/batt"
        ;;
    "-g")
        if [ "$(cat "$STUB_DIR/disablesleep" 2>/dev/null || echo 0)" = "1" ]; then
            echo " SleepDisabled		1"
        fi
        ;;
esac
exit 0
EOF
    chmod +x "$stub/pmset"

    # --- Stub ioreg ---
    cat > "$stub/ioreg" <<'EOF'
#!/bin/bash
STUB_DIR="$(cd "$(dirname "$0")/.." && pwd)"
if [ "$(cat "$STUB_DIR/lid" 2>/dev/null)" = "closed" ]; then
    echo '    "AppleClamshellState" = Yes'
else
    echo '    "AppleClamshellState" = No'
fi
exit 0
EOF
    chmod +x "$stub/ioreg"

    # --- Build sandbox copy of the helper ---
    local helper="$sandbox/helper.sh"
    sed \
        -e "s|/usr/bin/pmset|$stub/pmset|g" \
        -e "s|/usr/sbin/ioreg|$stub/ioreg|g" \
        -e "s|STATE_FILE=\"/tmp/wideawake.state\"|STATE_FILE=\"$sandbox/wideawake.state\"|" \
        -e "s|PID_FILE=\"/tmp/wideawake.pid\"|PID_FILE=\"$sandbox/wideawake.pid\"|" \
        -e "s|LOG_FILE=\"/var/log/wideawake-helper.log\"|LOG_FILE=\"$sandbox/wideawake-helper.log\"|" \
        -e "s|sleep 2 & wait \$!|sleep 0.15 \& wait \$!|" \
        -e "s|sleep 10 & wait \$!|sleep 0.15 \& wait \$!|" \
        "$HELPER_SRC" > "$helper"
    chmod +x "$helper"

    local state="$sandbox/wideawake.state"
    local pidfile="$sandbox/wideawake.pid"
    local dis="$sandbox/disablesleep"
    local sleepnow="$sandbox/sleepnow.calls"
    local calls="$sandbox/pmset.calls"

    # Defaults: on battery 80%, lid open, live "app" = this test shell
    reset() {
        rm -f "$state" "$pidfile" "$dis" "$sleepnow" "$calls" "$sandbox/lid" "$sandbox/batt"
        echo "Battery Power" > "$sandbox/batt"
        printf " -InternalBattery-0\t80%%; discharging" >> "$sandbox/batt"
        echo "open" > "$sandbox/lid"
        echo "$$" > "$pidfile"
        echo 0 > "$dis"
    }
    set_batt() { printf "Battery Power\n -InternalBattery-0\t%s%%; discharging" "$1" > "$sandbox/batt"; }
    set_ac()   { printf "AC Power\n -InternalBattery-0\t%s%%; charging" "$1" > "$sandbox/batt"; }
    wait_for() { # wait_for <file> <expected> [timeout_tenths]
        local i=0 limit=${3:-20}
        while [ "$i" -lt "$limit" ]; do
            [ "$(cat "$1" 2>/dev/null)" = "$2" ] && return 0
            sleep 0.1; i=$((i + 1))
        done
        return 1
    }
    count_sleepnow() {
        local n
        n=$(grep -c sleepnow "$sleepnow" 2>/dev/null)
        echo "${n:-0}"
    }
    wait_sleepnow() { # wait_sleepnow <min_count> [timeout_tenths]
        local i=0 limit=${2:-60}
        while [ "$i" -lt "$limit" ]; do
            [ "$(count_sleepnow)" -ge "$1" ] && return 0
            sleep 0.1; i=$((i + 1))
        done
        return 1
    }
    wait_first_loop() { # wait until the helper has completed at least one decision pass
        local i=0
        while [ "$i" -lt 80 ]; do
            grep -q '^pmset -g$' "$calls" 2>/dev/null && return 0
            sleep 0.1; i=$((i + 1))
        done
        return 1
    }
    start_helper() {
        "$helper" >/dev/null 2>&1 &
        HELPER_PID=$!
        wait_first_loop
        sleep 0.25
    }
    stop_helper() {
        kill -TERM "$HELPER_PID" 2>/dev/null
        wait "$HELPER_PID" 2>/dev/null
    }

    echo "== Helper sandbox tests =="

    # 1. App alive + state "1" -> disablesleep 1
    reset; echo "1" > "$state"; start_helper
    wait_for "$dis" "1" 60
    check "awake: state 1 + app alive -> disablesleep 1" "$(cat "$dis")" "1"
    stop_helper
    check "exit trap restores disablesleep 0" "$(cat "$dis")" "0"

    # 2. App not running (dead pid) + state "1" -> disablesleep 0
    reset; echo "1" > "$state"; echo "999999" > "$pidfile"; start_helper
    check "app dead: state 1 + dead pid -> disablesleep 0" "$(cat "$dis")" "0"
    stop_helper

    # 3. Missing pid file
    reset; echo "1" > "$state"; rm -f "$pidfile"; start_helper
    check "app missing: state 1 + no pidfile -> disablesleep 0" "$(cat "$dis")" "0"
    stop_helper

    # 4. Malformed / hostile pid values
    reset; echo "1" > "$state"; echo "-1" > "$pidfile"; start_helper
    check "hostile pid '-1' rejected" "$(cat "$dis")" "0"
    stop_helper
    reset; echo "1" > "$state"; echo "1" > "$pidfile"; start_helper
    check "pid '1' rejected" "$(cat "$dis")" "0"
    stop_helper
    reset; echo "1" > "$state"; echo "1; touch $sandbox/pwned" > "$pidfile"; start_helper
    check "injected pid string rejected" "$(cat "$dis")" "0"
    check "injected pid did not execute" "$([ -e "$sandbox/pwned" ] && echo yes || echo no)" "no"
    stop_helper

    # 5. Symlinked pid file / state file are refused
    reset; echo "1" > "$state"; rm -f "$pidfile"; ln -s "$sandbox/realpid" "$pidfile"; echo "$$" > "$sandbox/realpid"; start_helper
    check "symlinked pid file refused" "$(cat "$dis")" "0"
    stop_helper
    reset; echo "1" > "$sandbox/realstate"; ln -s "$sandbox/realstate" "$state"; start_helper
    check "symlinked state file refused" "$(cat "$dis")" "0"
    stop_helper

    # 6. State "0" -> normal sleep
    reset; echo "0" > "$state"; start_helper
    check "state 0 -> disablesleep 0" "$(cat "$dis")" "0"
    stop_helper

    # 7. Helper never modifies the state file
    reset; echo "1" > "$state"; start_helper
    wait_for "$dis" "1" 60
    check "helper leaves state file untouched" "$(cat "$state")" "1"
    stop_helper

    # 8. Lid closed with Lid-Closed Mode off: forces sleep once per lid close
    reset; echo "0" > "$state"; echo "closed" > "$sandbox/lid"; start_helper
    wait_sleepnow 1 40
    check "lid closed + state 0: disablesleep 0" "$(cat "$dis")" "0"
    check "lid closed + state 0: forces sleep once" "$(count_sleepnow)" "1"
    sleep 0.8
    check "lid stays closed: does not re-sleep" "$(count_sleepnow)" "1"
    echo "open" > "$sandbox/lid"; sleep 0.5
    echo "closed" > "$sandbox/lid"
    wait_sleepnow 2 40
    check "new lid close sleeps again" "$(count_sleepnow)" "2"
    echo "1" > "$state"
    wait_for "$dis" "1" 40
    check "re-enabling with lid closed restores disablesleep 1" "$(cat "$dis")" "1"
    stop_helper

    # 9. Toggle off while the lid is already closed (state 1 -> 0) forces sleep
    reset; echo "1" > "$state"; echo "closed" > "$sandbox/lid"; start_helper
    wait_for "$dis" "1" 60
    check "state 1 + lid closed: disablesleep 1" "$(cat "$dis")" "1"
    check "state 1 + lid closed: no forced sleep" "$(count_sleepnow)" "0"
    echo "0" > "$state"
    wait_sleepnow 1 40
    check "switching to state 0 with lid closed forces sleep" "$(count_sleepnow)" "1"
    check "switching to state 0 restores disablesleep 0" "$(cat "$dis")" "0"
    stop_helper

    # 10. App not running: no forced sleep on lid close
    reset; echo "0" > "$state"; echo "closed" > "$sandbox/lid"; echo "999999" > "$pidfile"; start_helper
    sleep 0.6
    check "app dead: no forced sleep on lid close" "$(count_sleepnow)" "0"
    stop_helper

    # 11. Battery floor: lid closed + battery <= 15% on battery -> sleep + disablesleep 0
    reset; set_batt 15; echo "closed" > "$sandbox/lid"; echo "1" > "$state"; start_helper
    wait_sleepnow 1 40
    check "battery floor: disablesleep 0" "$(cat "$dis")" "0"
    floor_count=$(count_sleepnow)
    check "battery floor: forces sleep (>=1)" "$([ "$floor_count" -ge 1 ] && echo yes || echo no)" "yes"
    # 12. Floor stays tripped while unplugged+closed; clears on AC
    wait_sleepnow "$((floor_count + 1))" 60
    later_count=$(count_sleepnow)
    check "floor persists on battery + closed (keeps forcing sleep)" "$([ "$later_count" -gt "$floor_count" ] && echo yes || echo no)" "yes"
    set_ac 14
    wait_for "$dis" "1" 60
    check "plugging in AC clears floor -> disablesleep 1" "$(cat "$dis")" "1"
    stop_helper

    # 13. Lid open at low battery: no floor
    reset; set_batt 10; echo "open" > "$sandbox/lid"; echo "1" > "$state"; start_helper
    wait_for "$dis" "1" 60
    check "lid open at 10%: stays awake" "$(cat "$dis")" "1"
    stop_helper

    # 14. Battery floor clears when lid opened
    reset; set_batt 10; echo "closed" > "$sandbox/lid"; echo "1" > "$state"; start_helper
    wait_sleepnow 1 40
    check "floor tripped when closed at 10%" "$(cat "$dis")" "0"
    echo "open" > "$sandbox/lid"
    wait_for "$dis" "1" 60
    check "opening lid clears floor -> disablesleep 1" "$(cat "$dis")" "1"
    stop_helper

    # 15. Start clean: helper sets disablesleep 0 on load even if it was 1
    reset; echo "1" > "$dis"; echo "0" > "$state"; start_helper
    check "startup resets disablesleep 0" "$(cat "$dis")" "0"
    stop_helper

    rm -rf "$sandbox"
}

run_suite
echo
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
