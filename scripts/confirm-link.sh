#!/bin/bash
# Hand a Supabase sign-in or confirmation link to the simulator.
#
# Clicking it on a Mac cannot work, for two separate reasons:
#
#   1. The token is PKCE. The matching code verifier was generated inside the
#      app and never left the device, so only that device can finish the
#      exchange. A browser on the Mac does not have it.
#   2. The chain ends at edu.harvard.cs1066.imposter://, and a desktop
#      browser has nothing registered for that scheme.
#
# On a real phone neither applies: the mail is read on the device that holds
# the verifier, and iOS knows the scheme. This is only for the simulator.
#
#   ./scripts/confirm-link.sh "<paste the link from the email>"
#
# Paste it exactly as copied. Gmail wraps links in google.com/url?q=... and
# this unwraps that itself.

set -euo pipefail

APP_SCHEME="edu.harvard.cs1066.imposter://"

RAW="${1:-}"
if [ -z "$RAW" ]; then
    echo "usage: $0 \"<sign-in link>\"" >&2
    exit 1
fi

# Three shapes arrive here and all of them should work:
#
#   the google.com/url?q=... wrapper Gmail puts around links
#   the supabase .../auth/v1/verify?token=... link from the email
#   the .../functions/v1/auth-landing?code=... hop it passes through
URL=$(python3 -c '
import sys, urllib.parse as u
raw = sys.argv[1].strip()
parts = u.urlparse(raw)

# Gmail wraps links for click tracking.
if parts.netloc.endswith("google.com") and parts.path == "/url":
    raw = u.parse_qs(parts.query).get("q", [""])[0] or raw
    parts = u.urlparse(raw)

# Already at the redirect hop: build the deep link from its query rather than
# asking the server to redirect us again. A PKCE code is good once.
if parts.path.endswith("/auth-landing"):
    raw = "edu.harvard.cs1066.imposter://auth-callback?" + parts.query

print(raw)
' "$RAW")

# Follow the redirects here rather than letting the simulator's Safari do it.
#
# Safari does work, but it ends by asking "Open in Imposter?", and answering
# that needs a visible simulator window. There is not always one: a device
# booted by simctl has no GUI unless Simulator.app is installed and running.
# Resolving the chain ourselves means the app is handed its deep link
# directly and nothing has to be clicked.
#
# This spends the token, exactly as Safari would have. It is good once either
# way, so there is nothing to be careful about beyond not running it twice.
case "$URL" in
    http://*|https://*)
        hop=0
        while [ "$hop" -lt 5 ]; do
            LOC=$(curl -sS -o /dev/null -D - "$URL" \
                  | awk 'tolower($1) == "location:" { print $2 }' \
                  | tr -d '\r')
            if [ -z "$LOC" ]; then
                echo "No redirect from:" >&2
                echo "  $URL" >&2
                echo "The server answered with a body instead. Run it again" >&2
                echo "with curl to read what it said." >&2
                exit 1
            fi
            URL="$LOC"
            case "$URL" in "$APP_SCHEME"*) break ;; esac
            hop=$((hop + 1))
        done
        case "$URL" in
            "$APP_SCHEME"*) ;;
            *) echo "Redirects never reached $APP_SCHEME; stopped at:" >&2
               echo "  $URL" >&2
               exit 1 ;;
        esac
        ;;
esac

# Supabase reports a dead link by putting the reason in the query rather than
# by failing, so say so here instead of letting the app shrug.
case "$URL" in
    *error=*|*error_code=*)
        echo "That link did not verify. Supabase sent back:" >&2
        echo "  $URL" >&2
        echo "Ask the app for a new one. They are good once, and expire." >&2
        exit 1 ;;
esac

DEVICE=$(xcrun simctl list devices | grep Booted | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
if [ -z "$DEVICE" ]; then
    echo "No booted simulator. Start one first." >&2
    exit 1
fi

echo "device: $DEVICE"
# Printed whole, deliberately. An elided form reads as a URL and is not one:
# pasted into a browser it loses type= and the server answers "Verify
# requires a verification type", which looks like the link is broken when the
# link is fine.
echo "url:    $URL"
xcrun simctl openurl "$DEVICE" "$URL"
echo "Handed to the app. Check Profile."
