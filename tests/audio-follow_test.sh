#!/bin/bash
set -euo pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
WORK=$(mktemp -d)
FOLLOWER=''
cleanup() {
    if [ -n "$FOLLOWER" ]; then kill -- "-$FOLLOWER" 2> /dev/null || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT
mkdir "$WORK/fixture"
ln -s "$SCRIPT_DIR/xrescat_mock" "$WORK/xrescat"
# A server that always answers and reports the events the test writes. Like a
# real one, it reports each new client to the subscribers. The blocklets'
# other pactl calls go to their fixture.
cat > "$WORK/pactl" <<'PACTL'
#!/bin/bash
case "$1" in
    info)
        printf "Event 'new' on client #7\n" > "$AUDIO_EVENTS"
        exit 0
        ;;
    subscribe) exec cat "$AUDIO_EVENTS" ;;
esac
exec "${0%/*}/fixture/pactl" "$@"
PACTL
# WirePlumber's choice of default devices, as the test writes it.
cat > "$WORK/pw-metadata" <<'METADATA'
#!/bin/sh
exec cat "$AUDIO_METADATA"
METADATA
chmod +x "$WORK/pactl" "$WORK/pw-metadata"
export PATH="$WORK:$PATH"
export AUDIO_STATE="$WORK/state" AUDIO_LOG="$WORK/log" AUDIO_EVENTS="$WORK/events"
export AUDIO_METADATA="$WORK/metadata"
unset BLOCK_INSTANCE BLOCK_BUTTON

# fixture <dir>: the blocklet's wpctl, amixer and real pactl from its fixture
fixture() {
    local name
    for name in wpctl amixer fixture/pactl; do
        ln -sfn "$SCRIPT_DIR/fixtures/$1/audio" "$WORK/$name"
    done
}

# start <blocklet>: run it as i3xrocks runs an interval=persist block, in a
# process group of its own as a bar would
start() {
    rm -f "$WORK/events" "$WORK/clicks" "$WORK/metadata"
    mkfifo "$WORK/events" "$WORK/clicks" "$WORK/metadata"
    exec {events}<> "$WORK/events" {clicks}<> "$WORK/clicks" {metadata}<> "$WORK/metadata"
    : > "$AUDIO_LOG"
    BLOCK_INTERVAL=persist setsid "$SCRIPT_DIR/../scripts/$1" < "$WORK/clicks" > "$WORK/out" \
        {events}>&- {clicks}>&- {metadata}>&- &
    FOLLOWER=$!
}

# shown <value> [<icon>]: the last line printed shows <value> (and <icon>),
# within ten seconds
shown() {
    local deadline=$((SECONDS + 10)) last=''
    while [ "$SECONDS" -lt "$deadline" ]; do
        last=$(tail -n 1 "$WORK/out")
        [[ "$last" == *">${2:-}"*" $1</span>" ]] && return 0
        sleep 0.1
    done
    echo "expected the block to show ${2:+$2 }$1, last line: $last" >&2
    return 1
}

# stopped: the block and everything it started are gone within ten seconds
stopped() {
    local _
    for _ in $(seq 100); do
        kill -0 -- "-$FOLLOWER" 2> /dev/null || break
        sleep 0.1
    done
    if kill -0 -- "-$FOLLOWER" 2> /dev/null; then
        echo 'the persistent block, or one of its helpers, is still running' >&2
        return 1
    fi
    wait "$FOLLOWER" || true
    FOLLOWER=''
    exec {events}>&- {clicks}>&- {metadata}>&-
}

# Run as a persistent block, the volume blocklet keeps running and prints a
# line for each change the server reports and for each click.
fixture volume
printf '#!/bin/sh\nexit 0\n' > "$WORK/lsmod"
chmod +x "$WORK/lsmod"
export AUDIO_BACKEND=wpctl
printf '05 \n' > "$AUDIO_STATE"
start volume
shown 05%
printf '42 \n' > "$AUDIO_STATE"
printf "Event 'change' on sink #40\n" >&"$events"
shown 42%
printf '4\n' >&"$clicks"
shown 47%
[ "$(cat "$AUDIO_LOG")" = 'wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+' ]
# Another default output is shown even when the server reports no change.
printf "update: id:0 key:'default.audio.sink' value:'{\"name\":\"one\"}' type:'Spa:String:JSON'\n" >&"$metadata"
printf '61 \n' > "$AUDIO_STATE"
printf "update: id:0 key:'default.audio.sink' value:'{\"name\":\"two\"}' type:'Spa:String:JSON'\n" >&"$metadata"
shown 61%
[ "$(wc -l < "$WORK/out")" -ge 4 ]
if grep -v '^<span .*</span>$' "$WORK/out"; then exit 1; fi
# It stops once the bar's end of its input closes.
exec {clicks}>&-
stopped

# The microphone blocklet follows the default input the same way.
fixture microphone
rm "$WORK/lsmod"
ln -s "$SCRIPT_DIR/fixtures/microphone/audio" "$WORK/lsmod"
export AUDIO_SERVER=pipewire icon_on=ON icon_mute=MUTED
printf '20 \n' > "$AUDIO_STATE"
start microphone
shown 20%
printf '35 \n' > "$AUDIO_STATE"
printf "Event 'change' on source #51\n" >&"$events"
shown 35%
shown 35% ON
printf '3\n' >&"$clicks"
shown 35% MUTED
[ "$(cat "$AUDIO_LOG")" = 'wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle' ]
# Bars stop their status command with SIGTERM to its process group.
kill -TERM -- "-$FOLLOWER"
stopped
