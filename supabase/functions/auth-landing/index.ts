// The hop an emailed auth link makes on its way into the app.
//
// Supabase can only redirect to a URL on its allow list, and what we actually
// want to reach is edu.harvard.cs1066.imposter://auth-callback. Pointing
// redirect_to straight at that scheme does work on a phone with the app
// installed, but mail clients treat an unknown scheme poorly: some refuse to
// turn it into a link at all, and link scanners that prefetch everything will
// not follow it. So the link in the email is https, it lands here, and here
// sends it on.
//
// This used to serve a styled page that said what had happened and offered a
// button, which was nicer on a desktop where the scheme goes nowhere. It had
// to go. Supabase rewrites a text/html response to text/plain on the default
// *.supabase.co function URL and attaches `default-src 'none'; sandbox`, so
// the page arrived as source code with its script and its button both dead.
// That is deliberate on their side, documented under Edge Functions limits,
// and lifted only by a custom domain, which is a paid add-on. A redirect
// carries no body, so there is nothing left for them to rewrite.
//
// What this costs: someone who opens the link on a desktop now gets their
// browser's "no app found" error rather than an explanation. The fix for
// that is not a nicer page here, it is putting the code in the email so the
// browser never has to be involved. That needs custom SMTP.
//
// Everything after the ? and # is passed along untouched. The PKCE code lives
// there and the app needs it to turn the link into a session; on failure the
// error Supabase describes lives there too, and the app says so itself.
//
// This function is public on purpose. It reads nothing, writes nothing, and
// decides nothing. Deploy it with --no-verify-jwt, because a browser
// following an email link carries no Authorization header.

const APP_SCHEME = "edu.harvard.cs1066.imposter://auth-callback";

Deno.serve((request) => {
  const url = new URL(request.url);

  return new Response(null, {
    // 303, not 302. The link is always arrived at by GET, so in practice they
    // behave alike, but 303 is the one that means "go look over there" rather
    // than "this moved", and it will not let a method follow it across.
    status: 303,
    headers: {
      location: APP_SCHEME + url.search + url.hash,
      // A cached redirect is harmless today because the tail changes every
      // time, but nothing here is worth keeping either.
      "cache-control": "no-store",
    },
  });
});
