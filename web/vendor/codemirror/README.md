# CodeMirror

[CodeMirror 6](https://codemirror.net) with its SQL language
(`codemirror@6.0.2`, `@codemirror/lang-sql@6.10.0`), bundled into one
minified file by esbuild 0.25.10 from `tools/codemirror/` (versions pinned in
its `package-lock.json`). Every bundled package is MIT; their licences are in
`LICENSES.txt`.

`zmine serve` embeds the file and serves it under
`/vendor/codemirror-6.0.2/`, so that the SQL page works without internet
access (docs/GUI.md).
