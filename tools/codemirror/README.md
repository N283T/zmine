# CodeMirror bundle

Builds `web/vendor/codemirror/codemirror.js`, the SQL editor of the SQL
page of `zmine serve`, from the npm packages pinned in `package.json` and
`package-lock.json`. `entry.js` lists what the page uses; the bundle exposes
it as the global `CM`. The front end itself has no build step; this is run
only to update the vendored file.

```bash
npm ci --ignore-scripts
npm run build
```

Then copy the licences of the bundled packages into
`web/vendor/codemirror/LICENSES.txt` (all MIT) and change the version in
`web/assets.zig` and `web/vendor/codemirror/README.md`.
