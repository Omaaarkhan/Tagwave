# Security policy

## Reporting a vulnerability

Please don't report security problems in public issues. Use GitHub's private vulnerability reporting instead:

1. Go to the repository's **Security** tab.
2. Choose **Report a vulnerability**.
3. Describe the problem, how to reproduce it, and what an attacker could do with it.

You'll get a reply as soon as possible. Once a fix is ready, it will be released and the report credited unless you'd prefer to stay anonymous.

## Supported versions

Only the latest version on `main` gets security fixes.

## Things worth knowing

- Tagwave runs ffmpeg and ffprobe as separate processes with argument arrays (no shell), on files you choose.
- API keys you enter (Last.fm, Discogs) are stored in your login Keychain and sent only to that service over HTTPS.
- The app makes network requests only when you use online lookups or Find Artwork.
