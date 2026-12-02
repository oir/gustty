# Development

Gustty's application code lives in the macOS app. Terminal emulation, rendering,
fonts and PTY handling remain in upstream libghostty.

## Build and test the app

Start with the [user setup guide](getting-started.md) for a daily-use build.
The repository's [development guide](https://github.com/oir/gustty/blob/main/macos/gustty/HACKING.md)
covers Debug builds, source layout and implementation boundaries.

The [test guide](https://github.com/oir/gustty/blob/main/test/gustty/README.md)
documents unit tests, native extension checks and desktop automation. Desktop
tests interact with the Mac's UI; follow the test guide before running them.
Native builds and desktop tests run manually. The
[automation guide](https://github.com/oir/gustty/blob/main/.github/AUTOMATION.md)
describes the lightweight checks that run on GitHub.

## Work on this documentation

The site uses [Docsify 5](https://docsify.js.org/) and plain Markdown in `docs/`.
The pages are also readable directly on GitHub. Edit the guide itself rather
than maintaining a second copy in the root README. Add new pages to
`_sidebar.md` so navigation and search can find them.

To preview from the repository root, use any static HTTP server. For example,
if you have Python 3 installed:

```sh
python3 -m http.server 3000 --bind 127.0.0.1 --directory docs
```

Open `http://127.0.0.1:3000`. Opening `index.html` directly as a `file://` URL
doesn't let Docsify fetch the Markdown pages. The preview needs internet access
for the pinned Docsify, copy-button and syntax-highlighting assets on jsDelivr.
The site has no compilation step.

`assets/site.css` defines the light and dark palettes. `assets/site.js` holds
Docsify's configuration. Keep dependencies pinned in `index.html`; when updating
them, update their integrity hashes too. Check navigation, a direct option link,
search, copy buttons, mobile layout and both color schemes in the browser.

The site icons are copies of `macos/gustty/branding/Gustty.svg` and
`Gustty-light.svg`. Refresh the copies under `docs/assets/` when the app artwork
changes.

## Publish with GitHub Pages

When the site is ready to publish, push its source to `main`. In the repository's
**Settings → Pages**, choose **Deploy from a branch**, then **main** and **/docs**.
The project URL will be `https://oir.github.io/gustty/`.

Keep `docs/.nojekyll` so Pages serves files such as `_sidebar.md`. Docsify uses
hash routes, which work under the project's `/gustty/` path and on a local server
without URL rewrite rules. Publishing does not build the macOS app.
