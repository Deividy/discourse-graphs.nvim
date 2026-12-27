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
- Dev tooling changes, CI, or formatting, unless the commands under "Development" in `README.md` changed
- Performance optimization with no user-facing behavior change

If no docs update is needed, inform the dev and stop.

## File path to docs scope mapping

Paths are under `lua/discourse-graphs/` unless they start with another folder.

| Changed file | `README.md` section | `doc/discourse-graphs.txt` section |
| --- | --- | --- |
| `plugin/discourse-graphs.lua`, `utils/registerCommands.lua` | Commands, Keys | 3, 4 |
| `config.lua`, `init.lua` | Install | 2, 10 |
| `components/*Settings.lua` | Settings and help | 5 |
| `utils/specExport.lua`, `utils/specImport.lua` | Settings and help | 6 |
| `components/FeedbackModal.lua`, `utils/helpMenu.lua` | Settings and help | 7 |
| `utils/fileChangeListener.lua`, `utils/fileChangeSync.lua` | None | 8, 13 |
| `utils/supabaseContext.lua`, `utils/syncDgNodesToSupabase.lua`, `utils/publishNode.lua`, `utils/importNodes.lua` | Sync | 9 |
| `health.lua` | Help | 11 |
| `utils/codeReferences.lua`, `utils/codeContext.lua` | How to use | 12 |
| `components/canvas/`, `components/graphView.lua`, `utils/baseForNodeType.lua` | Canvas, Commands | 3 |
| Any file, when a limit, a file format or a difference from Obsidian changes | None | 13 |
