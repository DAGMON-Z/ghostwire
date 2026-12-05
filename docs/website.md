# Download website

`site/` is a static website that gives every visitor the right install:

- **Windows and Linux:** the newest installers from GitHub Releases (the page asks GitHub's
  public API for the latest release, so it never needs updating). Ubuntu/Debian and Fedora get
  their package; any other Linux gets the one-line installer.
- **Android, iPhone, iPad, Mac:** one-tap setup through the free sing-box app. The page makes a
  random device id, asks the access service for that device's own profile, then opens
  `sing-box://import-remote-profile?url=...`. The app re-downloads the profile every hour.
- **On a computer:** a QR code opens the page on a phone, which then gets its own access.

No trackers, analytics or third-party scripts; fonts are self-hosted (SIL OFL). The page only
talks to GitHub's releases API and your access service, and its `_headers` file sets a strict
Content-Security-Policy.

## Put it online (free)

After `bash access/deploy.sh` (it installs the Cloudflare tool and gives the site the access
service's address):
```bash
bash site/deploy.sh                    # https://ghostwire.pages.dev (or the name Cloudflare gives)
PROJECT=my-name bash site/deploy.sh    # choose another name
```
Re-run it after changing the site. If you use a custom domain for the access service, add it to
`connect-src` in `site/_headers`.

## Try it locally

```bash
cd site && python3 -m http.server 8099     # then open http://127.0.0.1:8099
```
