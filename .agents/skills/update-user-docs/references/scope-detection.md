# Scope Detection

## Heuristic: would a user notice this change?

Use this question to determine whether a code change requires a documentation update.

## Update docs for

- New user-facing feature
- Changed behavior of an existing feature
- Removed feature
- New, changed, or removed commands, options, mappings, or settings
- Changed installation, requirements, or supported Neovim versions
- A change in what is written to the workspace or sent to the sync backend
- A new or removed difference from the Obsidian plugin

## Do not update docs for

- Internal refactor with no user-visible change
- Bug fix that restores already-documented behavior
- Test-only changes
- Dev tooling changes, CI, or formatting, unless the commands under "Tests" in `README.md` changed
- Performance optimization with no user-facing behavior change

If no docs update is needed, inform the dev and stop.

## File path to docs scope mapping

Paths are under `lua/discourse-graphs/` unless they start with another folder.

| Changed file | `README.md` section | `doc/discourse-graphs.txt` section |
| --- | --- | --- |
| `plugin/discourse-graphs.lua`, `utils/registerCommands.lua` | Commands, Mappings | 3, 4 |
| `config.lua`, `init.lua` | Configuration | 2, 10 |
| `components/*Settings.lua` | Settings | 5 |
| `utils/specExport.lua`, `utils/specImport.lua` | Schema export and import | 6 |
| `components/FeedbackModal.lua`, `utils/helpMenu.lua` | Neovim-only entry points, Sync backend | 7 |
| `utils/fileChangeListener.lua`, `utils/fileChangeSync.lua` | Files | 8, 12 |
| `utils/supabaseContext.lua`, `utils/syncDgNodesToSupabase.lua`, `utils/publishNode.lua`, `utils/importNodes.lua` | Sync backend | 9 |
| `health.lua` | Help | 11 |
| Any file, when behavior now differs from Obsidian | Known differences from Obsidian | 12 |
