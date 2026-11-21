#!/usr/bin/env bash
# Audits a built GustyShot.app against the promises in the README. Anyone can run it against
# their own build:
#   • Entitlements: an allowlist. The App Sandbox must be on, and nothing beyond the Pictures
#     folder, user-chosen files/folders (and their bookmarks), the microphone and the camera may
#     be granted.
#   • Info.plist: the only privacy prompts the app may declare are the microphone and the camera.
#     The camera's entitlement and its prompt must come together (both or neither).
#   • Binary: no networking, event-tap / Input Monitoring, synthesized input, Accessibility,
#     global event monitors, Apple Events / scripting, process spawning, code loading or web views.
# The summary at the end is printed from these results. Exits non-zero if anything fails.
set -euo pipefail
APP="${1:-build/GustyShot.app}"
BIN="$APP/Contents/MacOS/GustyShot"
PLIST="$APP/Contents/Info.plist"
fail=0
pass() { echo "✓ $*"; }
flag() { echo "✗ $*"; fail=1; }

if [[ ! -f "$BIN" ]]; then
    echo "✗ No app binary at $BIN — build it first with 'make app'."
    exit 1
fi

WORK="$(mktemp -d -t gustyshot-verify)"
trap 'rm -rf "$WORK"' EXIT

# Top-level keys of a plist file, one per line (PlistBuddy indents them by exactly four spaces).
plist_keys() {
    /usr/libexec/PlistBuddy -c Print "$1" 2>/dev/null | sed -n 's/^    \([^ =][^=]*\) = .*$/\1/p'
}
plist_value() {
    /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null || true
}

# ── Entitlements ─────────────────────────────────────────────────────────────────────────────
echo "── Entitlements enforced by macOS ──"
ENT="$WORK/entitlements.plist"
codesign -d --entitlements - --xml "$APP" >"$ENT" 2>/dev/null || true
if [[ ! -s "$ENT" ]]; then
    flag "Couldn't read entitlements from the code signature (is the app signed?)"
    printf '%s' '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict/></plist>' >"$ENT"
else
    plutil -p "$ENT" || true
fi
echo

ALLOWED_ENTITLEMENTS=(
    com.apple.security.app-sandbox                    # the App Sandbox itself
    com.apple.security.assets.pictures.read-write     # default save folder ~/Pictures/GustyShot
    com.apple.security.files.user-selected.read-write # folders/files you pick in an Open/Save panel
    com.apple.security.files.bookmarks.app-scope      # remembering the folder you picked
    com.apple.security.device.audio-input             # microphone, only with the microphone on
    com.apple.security.device.camera                  # camera, only with the camera on
)
is_allowed() {
    local key="$1" allowed
    for allowed in "${ALLOWED_ENTITLEMENTS[@]}"; do [[ "$key" == "$allowed" ]] && return 0; done
    return 1
}

sandbox_on=0
entitlements_ok=1
microphone_entitled=0
camera_entitled=0
while IFS= read -r key; do
    [[ -z "$key" ]] && continue
    value="$(plist_value "$ENT" "$key")"
    if ! is_allowed "$key"; then
        flag "Unexpected entitlement: $key = $value"
        entitlements_ok=0
    elif [[ "$value" != "true" ]]; then
        if [[ "$key" == "com.apple.security.app-sandbox" ]]; then continue; fi
        flag "Entitlement $key has an unexpected value: $value"
        entitlements_ok=0
    elif [[ "$key" == "com.apple.security.app-sandbox" ]]; then
        sandbox_on=1
    elif [[ "$key" == "com.apple.security.device.audio-input" ]]; then
        microphone_entitled=1
    elif [[ "$key" == "com.apple.security.device.camera" ]]; then
        camera_entitled=1
    fi
done < <(plist_keys "$ENT")

if [[ $sandbox_on == 1 ]]; then
    pass "App Sandbox is ON"
else
    flag "App Sandbox is OFF (com.apple.security.app-sandbox isn't true — a SANDBOX=0 dev build?)"
fi
if [[ $entitlements_ok == 1 ]]; then
    pass "Only allowlisted entitlements: no network, location, contacts, photos, Downloads,"
    echo "  Apple Events, JIT, debugging or library-validation exceptions"
fi

# ── Privacy prompts declared in Info.plist ───────────────────────────────────────────────────
echo
echo "── Privacy prompts declared in Info.plist ──"
microphone_declared=0
camera_declared=0
prompts_ok=1
while IFS= read -r key; do
    case "$key" in
        NSMicrophoneUsageDescription) microphone_declared=1 ;;
        NSCameraUsageDescription) camera_declared=1 ;;
        NS*UsageDescription) flag "Unexpected privacy prompt: $key"; prompts_ok=0 ;;
    esac
done < <(plist_keys "$PLIST")
if [[ $prompts_ok == 1 ]]; then
    declared=""
    [[ $microphone_declared == 1 ]] && declared="the microphone"
    [[ $camera_declared == 1 ]] && declared="${declared:+$declared and }the camera"
    pass "None${declared:+ besides $declared}"
fi
camera_ok=1
if [[ $camera_entitled != "$camera_declared" ]]; then
    flag "The camera entitlement and NSCameraUsageDescription must come together (entitlement: $camera_entitled, prompt: $camera_declared)"
    camera_ok=0
fi

# ── APIs referenced by the binary ────────────────────────────────────────────────────────────
echo
echo "── APIs referenced by the binary ──"
SYMBOLS="$WORK/symbols.txt"
if ! nm -u "$BIN" >"$SYMBOLS" 2>/dev/null; then
    flag "Couldn't list the binary's symbols with nm"
fi

# check <description> <extended regex over undefined symbols>
check() {
    local what="$1" pattern="$2" hits
    hits="$(grep -E "$pattern" "$SYMBOLS" || true)"
    if [[ -z "$hits" ]]; then
        pass "No $what"
        return 0
    fi
    flag "$what found:"
    sed 's/^/    /' <<<"$hits"
    return 1
}

network_ok=1; input_ok=1; ax_ok=1; automation_ok=1; spawn_ok=1; personal_ok=1
check "networking APIs" \
    'URLSession|NSURLConnection|NSURLDownload|_nw_|NWConnection|NWListener|NWBrowser|NWPathMonitor|\$s7Network|CFSocket|CFStream.*Socket|_socket$|_connect$|_getaddrinfo|CFHTTP|CFNetService|NSNetService|WKWebView|_OBJC_CLASS_\$_WebView' \
    || network_ok=0
check "event taps, synthesized input or Input Monitoring APIs" \
    '_CGEventTapCreate|_CGEventPost|_CGEventCreate(Keyboard|Mouse|ScrollWheel)Event|_CG(Preflight|Request)(Listen|Post)EventAccess|_IOHID(RequestAccess|CheckAccess|Manager)' \
    || input_ok=0
if grep -aq "addGlobalMonitorForEventsMatchingMask" "$BIN"; then
    flag "global event monitor found (NSEvent.addGlobalMonitorForEvents)"
    input_ok=0
else
    pass "No global event monitors"
fi
check "Accessibility APIs" '_AX(IsProcessTrusted|UIElement|Observer|APIEnabled|MakeProcessTrusted)' || ax_ok=0
check "Apple Events or scripting APIs" \
    'NSAppleScript|NSUserAppleScriptTask|NSUserScriptTask|NSUserAutomatorTask|_AESend|_AECreateAppleEvent|_AEDeterminePermissionToAutomateTarget|SBApplication' \
    || automation_ok=0
check "process spawning or code loading" '_posix_spawn|_fork$|_vfork$|_exec[lv]|_system$|_popen$|NSTask|_dlopen$|_NSCreateObjectFileImage' \
    || spawn_ok=0
check "location, contacts, calendar or photo library APIs" 'CLLocationManager|CNContactStore|EKEventStore|PHPhotoLibrary' \
    || personal_ok=0

# ── Summary, from the results above ──────────────────────────────────────────────────────────
echo
echo "── Privacy permissions the app can ask for ──"
echo "• Screen & System Audio Recording (required to take screenshots)"
if [[ $microphone_entitled == 1 && $microphone_declared == 1 ]]; then
    echo "• Microphone (only when you record with the microphone on)"
fi
if [[ $camera_entitled == 1 && $camera_declared == 1 ]]; then
    echo "• Camera (only when you record with the camera on)"
fi
personal="location, contacts, calendars or photo library"
[[ $camera_entitled == 0 && $camera_declared == 0 ]] && personal="camera, $personal"
cannot=()
[[ $sandbox_on == 1 && $entitlements_ok == 1 && $network_ok == 1 ]] && cannot+=("connect to the network")
[[ $input_ok == 1 && $ax_ok == 1 ]] && cannot+=("use Accessibility or Input Monitoring")
[[ $sandbox_on == 1 && $entitlements_ok == 1 && $prompts_ok == 1 && $camera_ok == 1 && $personal_ok == 1 ]] \
    && cannot+=("reach your $personal")
[[ $sandbox_on == 1 && $entitlements_ok == 1 && $automation_ok == 1 ]] && cannot+=("control other apps")
[[ $spawn_ok == 1 ]] && cannot+=("launch helper processes or load extra code")
for item in ${cannot[@]+"${cannot[@]}"}; do echo "• Cannot $item"; done

echo
if [[ $fail == 0 ]]; then
    echo "All privacy checks passed."
else
    echo "Some privacy checks FAILED (see ✗ above)."
fi
exit $fail
