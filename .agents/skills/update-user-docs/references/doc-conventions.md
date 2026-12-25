# Documentation Conventions

## Both files

- Use sentence case for headings. Keep official product names, plugin names, and exact UI labels as they are.
- Use the command names, setting names, and messages exactly as the code has them. They are the Obsidian plugin's.
- State what happens, when it applies, and what the user does next. Say plainly when data can be lost or is sent over the network.
- Never include a real backend address, key, password, or workspace content. Examples use `http://127.0.0.1:54321` and placeholders in angle brackets.

## README.md

- Write one paragraph per line, without hard wrapping.
- Write it for someone who has never heard of the plugin, the way you would explain it to a colleague. Show the thing, then how to do it.
- Keep it short and informal. List every command, one line each, grouped by what people do. The keys of each screen, options, and limits are in the help file only.
- Screenshots are in `assets/images/`. Take a new one when the screen it shows changes. Use a sample project, never a real one.

## doc/discourse-graphs.txt

- It is a Vim help file. Wrap at 78 columns and use spaces, as its modeline says.
- A section starts with a line of `=`, a numbered title in capitals, and a right-aligned tag such as `*discourse-graphs-settings*`. Add a new section to the contents at the top.
- Write tags as `*tag*` and links as `|tag|`.

## Side observations

If you notice stale or incorrect content unrelated to the current change, flag it as a side observation.
Do not silently fix unrelated docs content unless the dev asks you to broaden the scope.
