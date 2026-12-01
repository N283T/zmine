// What the SQL page of zmine uses from CodeMirror 6, exposed as the global
// `CM` by the IIFE bundle (see README.md).
export { EditorView, basicSetup } from "codemirror";
export { EditorState, Compartment } from "@codemirror/state";
export { keymap, placeholder } from "@codemirror/view";
export { indentWithTab } from "@codemirror/commands";
export { sql, PostgreSQL } from "@codemirror/lang-sql";
export { HighlightStyle, syntaxHighlighting } from "@codemirror/language";
export { tags } from "@lezer/highlight";
