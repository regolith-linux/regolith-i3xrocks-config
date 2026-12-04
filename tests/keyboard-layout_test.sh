#!/bin/bash
# run.sh runs this on a private session bus (dbus-run-session), where a
# python-dbusmock service stands in for gnome-flashback's input sources.
set -euo pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
export PATH="$SCRIPT_DIR/fixtures/keyboard-layout:$PATH"
export color=white font=mono
unset button TEST_SOURCES TEST_MRU_SOURCES TEST_CURRENT
[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]

# check EXPECTED: the block prints EXPECTED as the layout, on a single line
check() {
    local output
    output=$("$SCRIPT_DIR/../scripts/keyboard-layout")
    if [ "$output" != "<span color=\"white\" font_desc=\"mono\">$1</span>" ]; then
        echo "keyboard-layout: expected '$1', got: $output" >&2
        return 1
    fi
}

US_DE="('xkb', 'us'), ('xkb', 'de')"

# No gnome-flashback on the bus: the most recently used source that is still
# configured, whatever the deprecated current key says
TEST_SOURCES=$US_DE TEST_MRU_SOURCES="('xkb', 'de'), ('xkb', 'us')" check de
TEST_SOURCES="$US_DE, ('ibus', 'mozc-jp')" TEST_MRU_SOURCES="('xkb', 'fr'), ('ibus', 'mozc-jp'), ('xkb', 'us')" check mozc-jp
# Only the current key: that source, or the first one when it is out of range
TEST_SOURCES=$US_DE TEST_CURRENT=1 check de
TEST_SOURCES="$US_DE, ('xkb', 'de+neo')" TEST_CURRENT=2 check de+neo
TEST_SOURCES=$US_DE TEST_CURRENT=7 check us
# No input sources configured: the same output as before
check '[]'

python3 -m dbusmock --session org.gnome.Flashback.InputSources \
    /org/gnome/Flashback/InputSources org.gnome.Flashback.InputSources &
MOCK=$!
trap 'kill "$MOCK"' EXIT
for _ in $(seq 100); do
    gdbus introspect --session --dest org.gnome.Flashback.InputSources \
        --object-path /org/gnome/Flashback/InputSources > /dev/null 2>&1 && break
    sleep 0.1
done

# flashback_replies REPLY: GetInputSources returns REPLY (a Python value)
flashback_replies() {
    gdbus call --session --dest org.gnome.Flashback.InputSources \
        --object-path /org/gnome/Flashback/InputSources \
        --method org.freedesktop.DBus.Mock.AddMethod \
        '"org.gnome.Flashback.InputSources"' '"GetInputSources"' '""' \
        '"a(ussb)a{sv}"' "\"ret = $1\"" > /dev/null
}

# gnome-flashback's active entry wins over mru-sources and current
flashback_replies "([(0, 'en', 'English (US)', False), (1, 'de', 'German', True)], {'layout': 'de', 'layout-variant': ''})"
TEST_SOURCES=$US_DE TEST_MRU_SOURCES="('xkb', 'us'), ('xkb', 'de')" check de
flashback_replies "([(0, 'en', 'English (US)', True), (1, 'de', 'German', False)], {'layout': 'us', 'layout-variant': ''})"
TEST_SOURCES=$US_DE TEST_MRU_SOURCES="('xkb', 'de'), ('xkb', 'us')" TEST_CURRENT=1 check us
# Display names with commas, parentheses and quotes
flashback_replies "([(0, 'en', 'English (US, intl., with dead keys)', False), (1, 'nqo', \\\"N'Ko (AZERTY)\\\", False), (2, 'de', 'German (Neo 2)', True)], {'layout': 'de', 'layout-variant': 'neo'})"
TEST_SOURCES="('xkb', 'us+intl'), ('xkb', 'nqo'), ('xkb', 'de+neo')" check de+neo
# A source gnome-flashback could not load shifts its numbering: the active
# keyboard layout is matched by name
flashback_replies "([(0, 'en', 'English (US)', False), (1, 'de', 'German (Neo 2)', True)], {'layout': 'de', 'layout-variant': 'neo'})"
TEST_SOURCES="('xkb', 'us'), ('ibus', 'missing'), ('xkb', 'de+neo')" TEST_MRU_SOURCES="('xkb', 'us')" check de+neo
# No active entry in the reply: back to mru-sources
flashback_replies "([], {})"
TEST_SOURCES=$US_DE TEST_MRU_SOURCES="('xkb', 'de'), ('xkb', 'us')" check de
# No input sources configured, even with gnome-flashback running: as before
flashback_replies "([(0, 'en', 'English (US)', True)], {'layout': 'us', 'layout-variant': ''})"
check '[]'
