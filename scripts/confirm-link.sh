#!/bin/bash
# Hand a Supabase confirmation link to the simulator.
#
# Clicking it on a Mac cannot work, for two separate reasons:
#
#   1. The token is PKCE. The matching code verifier was generated inside the
#      app and never left the device, so only that device can complete the
#      exchange.
#   2. The link ends by redirecting to edu.harvard.cs1066.imposter://, and a
#      desktop browser has nothing registered for that scheme. Hence the
#      error page.
#
# On a real phone neither applies: the email is opened on the same device that
# holds the verifier, and iOS knows the scheme. This is only for the simulator.
#
#   ./scripts/confirm-link.sh "<paste the link from the email>"
#
# Paste it exactly as copied. Gmail wraps links in google.com/url?q=... and
# this unwraps that itself.

set -euo pipefail

RAW="${1:-}"
if [ -z "$RAW" ]; then
    echo "usage: $0 \"<confirmation link>\"" >&2
    exit 1
fi

# Three shapes arrive here and all of them should work:
#
#   the google.com/url?q=... wrapper Gmail puts around links
#   the supabase .../auth/v1/verify?token=... link from the email
#   the .../functions/v1/auth-landing?code=... hop it passes through
#
# The last one is the interesting case. That hop is a bare 303 into the app
# scheme, so the simulator's Safari would follow it correctly on its own, but
# going straight to the app saves a round trip on a code that is good once.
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

DEVICE=$(xcrun simctl list devices | awk '/\(Booted\)/ {match($0, /\(([0-9A-F-]{36})\)/, m); print m[1]; exit}' 2>/dev/null || true)
if [ -z "$DEVICE" ]; then
    DEVICE=$(xcrun simctl list devices | grep Booted | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
fi
if [ -z "$DEVICE" ]; then
    echo "No booted simulator. Start one first." >&2
    exit 1
fi

echo "device: $DEVICE"
# Printed whole, deliberately. This used to be elided to 90 characters, which
# reads as a URL and is not one: pasted into a browser it loses type= and the
# server answers "Verify requires a verification type", which looks like the
# link is broken when the link is fine.
echo "url:    $URL"
xcrun simctl openurl "$DEVICE" "$URL"
echo "Opened. If that was a verify link, Safari will bounce it into the app."
