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
#      blank page.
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
#   the .../functions/v1/auth-landing?code=... page it redirects to
#
# The last one is the interesting case. Opening the landing page in the
# simulator works, because Safari there forwards into the app, but going
# straight to the app skips a hop and a redirect that can only be spent once.
URL=$(python3 -c '
import sys, urllib.parse as u
raw = sys.argv[1].strip()
parts = u.urlparse(raw)

# Gmail wraps links for click tracking.
if parts.netloc.endswith("google.com") and parts.path == "/url":
    raw = u.parse_qs(parts.query).get("q", [""])[0] or raw
    parts = u.urlparse(raw)

# Already on the landing page: take the deep link straight out of it rather
# than loading the page again. A PKCE code is good once.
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
echo "url:    ${URL:0:90}..."
xcrun simctl openurl "$DEVICE" "$URL"
echo "Opened. Safari on the simulator should bounce it into the app."
