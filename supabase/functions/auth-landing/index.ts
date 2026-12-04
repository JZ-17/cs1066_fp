// The page a confirmation link lands on.
//
// Before this, redirect_to pointed straight at edu.harvard.cs1066.imposter://.
// That only means something on a device with the app installed. Clicked
// anywhere else, which is most places, a desktop browser finds nothing
// registered for the scheme and renders nothing at all. The confirmation had
// already worked server side by then, so the account was fine and the person
// was staring at a blank tab with no way to tell.
//
// So: a real page, on https, that works in any browser. It forwards straight
// into the app when the app is there, and says what happened when it is not.
//
// Everything after the ? and # is passed along untouched. The PKCE code lives
// there, and the app needs it to turn the confirmation into a session.
//
// This function is public on purpose. It is a landing page, it reads nothing
// and writes nothing, and the token in the URL has already been spent by the
// time anyone arrives here. Deploy it with --no-verify-jwt, because a browser
// following an email link carries no Authorization header.

const APP_SCHEME = "edu.harvard.cs1066.imposter://auth-callback";

// Drawn, not typed. An emoji here came through as "âœ…" on at least one
// browser, which is a UTF-8 string being read as Latin-1 somewhere out of
// our hands. A path has no encoding to get wrong.
const TICK =
  `<svg width="34" height="34" viewBox="0 0 24 24" fill="none" aria-hidden="true">
     <path d="M20 6 9 17l-5-5" stroke="currentColor" stroke-width="2.5"
           stroke-linecap="round" stroke-linejoin="round"/></svg>`;
const BANG =
  `<svg width="34" height="34" viewBox="0 0 24 24" fill="none" aria-hidden="true">
     <path d="M12 8v5m0 3.5v.01M10.3 3.9 2.6 17.2A1.9 1.9 0 0 0 4.3 20h15.4a1.9
              1.9 0 0 0 1.7-2.8L13.7 3.9a1.9 1.9 0 0 0-3.4 0Z"
           stroke="currentColor" stroke-width="2"
           stroke-linecap="round" stroke-linejoin="round"/></svg>`;

function page(opts: { ok: boolean; title: string; detail: string; deepLink: string }) {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Imposter</title>
<style>
  :root {
    --deep: #070B18; --hull: #121A33; --steel: #25375F;
    --beacon: #1FC8E3; --signal: #6FF6E2; --warn: #F5D547;
    --alert: #C51111; --star: #E9F1FF;
    --accent: ${opts.ok ? "var(--signal)" : "var(--warn)"};
  }
  * { box-sizing: border-box; }
  body {
    margin: 0; min-height: 100svh; background: var(--deep); color: var(--star);
    font-family: ui-rounded, -apple-system, "SF Pro Rounded", system-ui, sans-serif;
    display: grid; place-items: center; padding: 24px;
  }
  .panel {
    width: 100%; max-width: 360px; background: var(--hull); border-radius: 22px;
    border: 1.5px solid color-mix(in srgb, var(--accent) 45%, transparent);
    box-shadow: 0 0 44px color-mix(in srgb, var(--accent) 22%, transparent);
    padding: 30px 24px; text-align: center;
  }
  .mark {
    width: 72px; height: 72px; margin: 0 auto 18px; border-radius: 50%;
    display: grid; place-items: center; color: var(--accent);
    background: color-mix(in srgb, var(--accent) 14%, transparent);
    border: 1px solid color-mix(in srgb, var(--accent) 35%, transparent);
  }
  h1 { font-size: 22px; margin: 0 0 10px; letter-spacing: .2px; }
  p  { font-size: 15px; line-height: 1.5; margin: 0 0 22px;
       color: color-mix(in srgb, var(--star) 70%, transparent); }
  a.btn {
    display: block; padding: 14px 18px; border-radius: 14px; font-weight: 700;
    font-size: 16px; text-decoration: none; background: var(--signal);
    color: var(--deep);
  }
  .hint { margin: 16px 0 0; font-size: 13px;
          color: color-mix(in srgb, var(--star) 45%, transparent); }
</style>
</head>
<body>
  <main class="panel">
    <div class="mark">${opts.ok ? TICK : BANG}</div>
    <h1>${opts.title}</h1>
    <p>${opts.detail}</p>
    <a class="btn" href="${opts.deepLink}">Open Imposter</a>
    <p class="hint">If nothing opens, just go back to the app. It picks this
    up the next time you launch it.</p>
  </main>
  <script>
    // Try the app straight away. On a phone with Imposter installed this
    // leaves immediately and nobody reads the page. Everywhere else it does
    // nothing at all, which is why the page has to stand on its own.
    setTimeout(function () {
      window.location.href = ${JSON.stringify(opts.deepLink)};
    }, 350);
  </script>
</body>
</html>`;
}

Deno.serve((request) => {
  const url = new URL(request.url);

  // Carry the whole tail through. The PKCE code, and on failure the error
  // Supabase describes, both live in there.
  const tail = url.search + url.hash;
  const deepLink = APP_SCHEME + tail;

  const failed = url.searchParams.get("error") ??
    url.searchParams.get("error_description");

  // The app puts this on the redirect, because Supabase sends the same
  // shaped reply for both and the wrong sentence here is worse than a vague
  // one. Someone signing back in was being told their email was confirmed.
  const loggingIn = url.searchParams.get("flow") === "login";

  const body = failed
    ? page({
      ok: false,
      title: "That link did not work",
      detail: "It may have expired, or been used already. Open the app and " +
        "ask for a new one.",
      deepLink,
    })
    : page({
      ok: true,
      title: loggingIn ? "You are signed in" : "Email confirmed",
      detail: loggingIn
        ? "Open the app to pick up where you left off. Your decks are waiting."
        : "Your decks are saved to this address now. You can close this tab.",
      deepLink,
    });

  return new Response(body, {
    status: 200,
    headers: {
      "content-type": "text/html; charset=utf-8",
      // Nothing here is worth keeping, and a cached confirmation page shown
      // after a later failure would be a lie.
      "cache-control": "no-store",
    },
  });
});
