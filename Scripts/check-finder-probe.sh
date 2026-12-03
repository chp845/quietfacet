#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
case "${1:-}" in
    "") check_group=true; check_menu=false ;;
    --menu) check_group=true; check_menu=true ;;
    --menu-only) check_group=false; check_menu=true ;;
    *) printf '%s\n' "Usage: $0 [--menu|--menu-only]" >&2; exit 2 ;;
esac

identifier=local.quietfacet.FinderProbe.FinderSync
extension_point=com.apple.FinderSync
if [ "$check_group" = true ]; then
    app="$(Scripts/build-finder-probe.sh)"
else
    app="$(Scripts/build-finder-probe.sh --menu-only)"
fi
extension="$app/Contents/PlugIns/QuietFacetFinderSyncProbe.appex"
plist="$extension/Contents/Info.plist"
run_id="$(plutil -extract FinderProbeRunID raw "$plist")"
watched_directory="$(plutil -extract FinderProbeDirectory raw "$plist")"
opened=false

unregister() {
    pluginkit -e ignore -i "$identifier" >/dev/null 2>&1 || :
    pluginkit -r "$extension" >/dev/null 2>&1 || :
}

cleanup() {
    if [ "$opened" = true ]; then
        pluginkit -e ignore -i "$identifier" >/dev/null 2>&1 || :
        open -g -n -W "$app" --args --finder-probe-cleanup >/dev/null 2>&1 || :
    fi
    unregister
}
trap cleanup 0
trap 'exit 130' INT
trap 'exit 143' TERM

probe_events() {
    /usr/bin/log show --last "$1" --style compact \
        --predicate 'subsystem == "local.quietfacet.FinderProbe"' | grep -F "$run_id" || :
}

await_event() {
    expected="$1"
    timeout="$2"
    window="$3"
    deadline=$(($(date +%s) + timeout))
    events=
    while [ "$(date +%s)" -lt "$deadline" ]; do
        events="$(probe_events "$window")"
        if printf '%s\n' "$events" | grep -Fq "$expected $run_id"; then
            printf '%s\n' "$events" | grep -F "$expected $run_id"
            return 0
        fi
        if printf '%s\n' "$events" | grep -Eq 'probe (host failure|extension group failure)' ; then
            break
        fi
        sleep 1
    done
    printf 'Missing probe event: %s\n%s\n' "$expected" "$events" >&2
    return 1
}

# Launch Services registers extensions through their containing app.
unregister
if [ "$check_group" = true ]; then
    open -g -n -W "$app"
    opened=true
    await_event "probe host published settings" 10 1m
else
    open -g -n -W "$app" --args --finder-probe-menu-only
fi
for attempt in 1 2 3 4 5 6 7 8 9 10; do
    registration="$(pluginkit -m -vv -p "$extension_point" -i "$identifier")"
    if printf '%s\n' "$registration" | grep -Fq "Path = $extension"; then
        break
    fi
    sleep 1
done
if ! printf '%s\n' "$registration" | grep -Fq "Path = $extension"; then
    printf '%s\n' "Finder Sync probe was not registered." >&2
    exit 1
fi

pluginkit -e use -i "$identifier"
open "$watched_directory"
await_event "probe extension initialized" 10 1m
await_event "probe directory observation started" 10 1m
if [ "$check_group" = true ]; then
    await_event "probe extension acknowledged observation" 10 1m
    open -g -n -W "$app" --args --finder-probe-verify observation
    await_event "probe host verified observation" 10 1m
fi

if [ "$check_menu" = true ]; then
    printf 'Right-click “QuietFacet Finder Probe.txt” in %s and choose “QuietFacet Finder 验证”.\n' "$watched_directory"
    await_event "probe contextual action invoked" 180 4m
    await_event "probe contextual menu requested" 10 4m
    if [ "$check_group" = true ]; then
        await_event "probe extension acknowledged menuAction" 10 4m
        open -g -n -W "$app" --args --finder-probe-verify menuAction
        await_event "probe host verified menuAction" 10 4m
    fi
fi
