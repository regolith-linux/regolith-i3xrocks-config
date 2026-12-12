#!/bin/bash
# run.sh runs this on a private session bus (dbus-run-session), where a
# python-dbusmock service stands in for gnome-settings-daemon's power plugin.
set -euo pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
BLOCK=$SCRIPT_DIR/../scripts/brightness
export label_icon=B label_color=grey color=white font=mono
unset button BLOCK_BUTTON BLOCK_INTERVAL
[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]
WORK=$(mktemp -d)
MOCK=''
BLOCK_PID=''
to_block=''
cleanup() {
    [ -z "$BLOCK_PID" ] || kill "$BLOCK_PID" 2> /dev/null || true
    [ -z "$MOCK" ] || kill "$MOCK" 2> /dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

SCREEN=org.gnome.SettingsDaemon.Power.Screen

line() {
    echo "<span color=\"grey\" font_desc=\"mono\">B</span><span color=\"white\" font_desc=\"mono\"> $1%</span>"
}

# check WHAT EXPECTED: one run of the block, with the environment given, prints EXPECTED
check() {
    local output
    output=$("$BLOCK")
    if [ "$output" != "$2" ]; then
        echo "brightness: $1: expected '$2', got '$output'" >&2
        return 1
    fi
}

mock() {
    gdbus call --session --dest org.gnome.SettingsDaemon.Power --object-path /org/gnome/SettingsDaemon/Power \
        --method "org.freedesktop.DBus.Mock.$1" "${@:2}" > /dev/null
}

# The power plugin with no Screen interface, as gnome-settings-daemon runs on a
# machine without a backlight
start_mock() {
    # Without the write end of the block's input, which would keep it open
    if [ -n "$to_block" ]; then
        python3 -m dbusmock --session org.gnome.SettingsDaemon.Power \
            /org/gnome/SettingsDaemon/Power org.gnome.SettingsDaemon.Power {to_block}>&- &
    else
        python3 -m dbusmock --session org.gnome.SettingsDaemon.Power \
            /org/gnome/SettingsDaemon/Power org.gnome.SettingsDaemon.Power &
    fi
    MOCK=$!
    for _ in $(seq 100); do
        gdbus introspect --session --dest org.gnome.SettingsDaemon.Power \
            --object-path /org/gnome/SettingsDaemon/Power > /dev/null 2>&1 && return 0
        sleep 0.1
    done
    return 1
}

# A backlight at PERCENT, stepped by 5 as the brightness keys step it. The mock
# gets its Screen interface after taking its name, so it announces the
# brightness as gnome-settings-daemon announces a change.
add_backlight() {
    mock AddProperty "$SCREEN" Brightness "<int32 $1>"
    set_brightness "$1"
    local step="v = max(0, min(100, self.Get('$SCREEN', 'Brightness') %s 5)); self.UpdateProperties('$SCREEN', {'Brightness': dbus.Int32(v)}); ret = (dbus.Int32(v), 'eDP-1')"
    # shellcheck disable=SC2059
    mock AddMethod "$SCREEN" StepUp '' is "$(printf "$step" +)"
    # shellcheck disable=SC2059
    mock AddMethod "$SCREEN" StepDown '' is "$(printf "$step" -)"
}

set_brightness() {
    mock UpdateProperties "$SCREEN" "{'Brightness': <int32 $1>}"
}

# Without the power plugin, or without a backlight, the block is hidden
check "no power plugin" ""
start_mock
check "no backlight" ""
add_backlight 30
check "backlight at 30%" "$(line 30)"
set_brightness -1
check "negative brightness" ""
set_brightness 30

# An interval block steps the brightness for a wheel click, then shows it
button=4 check "wheel up" "$(line 35)"
button=5 check "wheel down" "$(line 30)"
BLOCK_BUTTON=5 check "wheel down (BLOCK_BUTTON)" "$(line 25)"
button=1 check "left click" "$(line 25)"
set_brightness 30

# wait_line N EXPECTED: the persistent block's Nth line is EXPECTED, within five seconds
wait_line() {
    local got=''
    for _ in $(seq 50); do
        got=$(sed -n "${1}p" "$WORK/out")
        [ "$(wc -l < "$WORK/out")" -ge "$1" ] && [ "$got" = "$2" ] && return 0
        sleep 0.1
    done
    echo "brightness (persistent): line $1: expected '$2', got '$got'; all output:" >&2
    cat "$WORK/out" >&2
    return 1
}

# A persistent block follows the power plugin and takes clicks on its input
mkfifo "$WORK/in"
BLOCK_INTERVAL=persist "$BLOCK" < "$WORK/in" > "$WORK/out" &
BLOCK_PID=$!
exec {to_block}> "$WORK/in"
wait_line 1 "$(line 30)"
set_brightness 60
wait_line 2 "$(line 60)"
echo 4 >&"$to_block"
wait_line 3 "$(line 65)"
echo 5 >&"$to_block"
wait_line 4 "$(line 60)"
# A middle click changes nothing and prints nothing new
echo 2 >&"$to_block"
sleep 0.5
[ "$(wc -l < "$WORK/out")" -eq 4 ]
# The power plugin goes away and comes back, as on a restart of
# gnome-settings-daemon; the block is hidden meanwhile
kill "$MOCK"
wait "$MOCK" 2> /dev/null || true
MOCK=''
wait_line 5 ""
start_mock
add_backlight 40
wait_line 6 "$(line 40)"
# The end of its input (the bar has gone) ends the block and its monitor
exec {to_block}>&-
for _ in $(seq 50); do
    kill -0 "$BLOCK_PID" 2> /dev/null || break
    sleep 0.1
done
if kill -0 "$BLOCK_PID" 2> /dev/null; then
    echo "brightness (persistent): still running after its input ended" >&2
    exit 1
fi
BLOCK_PID=''
sleep 0.2
if pgrep -f "gdbus monitor --session --dest org.gnome.SettingsDaemon.Power" > /dev/null; then
    echo "brightness (persistent): gdbus monitor left running" >&2
    exit 1
fi
echo "brightness: all checks passed"
