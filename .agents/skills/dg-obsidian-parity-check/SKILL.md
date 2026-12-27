---
name: dg-obsidian-parity-check
description: Compare a change in discourse-graphs.nvim with its counterpart in the Discourse Graphs Obsidian plugin and report where they differ. Use when porting, changing, or reviewing ported behavior, or when checking what upstream changed since a port.
---

# DG Obsidian Parity Check

This plugin keeps the names, commands, flows, and database format of the Obsidian plugin. Its behavior must also make sense in a shared code repository, and there safety wins over parity: no secret or personal setting in a file that can be committed, no upload or deletion nobody asked for, no damaged file written over. Find the upstream counterpart, compare the two, and report the differences. Remain read-only unless the user asks for fixes.

## Get the upstream source

Use the user's clone of the [Discourse Graphs monorepo](https://github.com/DiscourseGraphs/discourse-graph) when they name one, and read it only. Otherwise clone it outside this repository:

```sh
UPSTREAM="$(mktemp -d)"
git clone --single-branch --no-checkout https://github.com/DiscourseGraphs/discourse-graph.git "$UPSTREAM"
git -C "$UPSTREAM" rev-parse --short origin/main
```

Record that commit. Compare with `origin/main` unless the user names another revision.

## Find the counterpart

Ported files keep their name and folder: `lua/discourse-graphs/utils/createNode.lua` is `apps/obsidian/src/utils/createNode.ts`. Search by name, because a few come from `packages/` instead:

```sh
git -C "$UPSTREAM" ls-tree -r --name-only origin/main apps/obsidian/src packages | grep -E '/createNode\.tsx?$'
git -C "$UPSTREAM" show origin/main:apps/obsidian/src/utils/createNode.ts
git -C "$UPSTREAM" log --oneline origin/main -- apps/obsidian/src/utils/createNode.ts
```

For a command, setting, or message, search for its id or text:

```sh
git -C "$UPSTREAM" grep -n 'create-discourse-node' origin/main -- apps/obsidian/src
```

- `lua/discourse-graphs/plugin.lua` ports the settings part of `apps/obsidian/src/index.ts`.
- `workspace.lua`, `metadataCache.lua`, `fileManager.lua`, `editor.lua`, and `frontmatter.lua` in `utils/` stand for Obsidian's own API. Compare them with the calls upstream makes, not with an upstream file.
- A Base view is drawn by Obsidian from a `.base` file. Here `utils/baseForNodeType.lua` draws the table itself and writes no file. Files such as `components/graphView.lua`, `utils/codeReferences.lua`, and `utils/jsonld.lua` have no counterpart.
- `utils/fileChangeSync.lua` is `fileChangeListener.ts`. `utils/fileChangeListener.lua` stands for the vault events of Obsidian.
- If there is no counterpart, say so. Do not pick the nearest file.

## Compare

- **Names:** files, functions, types, fields, constants, and command ids.
- **User-facing text:** command names, notices, labels, and their durations.
- **Behavior:** conditions, order of steps, defaults, sorting, and error paths. Follow the calls into helpers before calling something equal.
- **Files in the workspace:** keys, key order, indentation, line endings, and what is written when nothing changed. A test that compares bytes is the best evidence.
- **Missing cases:** upstream branches and tests with no equivalent here.

For each difference, say whether it is needed here (Neovim, or the safety rules above) or a mistake. Do not port an upstream bug. Report it.

## Report

```markdown
## Parity check

- Upstream: `<file>` at `<commit>`
- Matches: <what was compared and found equal>
- Differs: <here, upstream, and the effect on a user or shared data>
- Needed here: <differences that Neovim or the safety rules ask for, or `None`>
- Not checked: <what could not be compared and why>
```

Give file and line for each difference. Reading both sources does not prove how Obsidian itself behaves. Say when a claim rests on reading alone.

Do not open issues or pull requests upstream as part of this check.
