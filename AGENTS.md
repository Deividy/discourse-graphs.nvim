# discourse-graphs.nvim

Rules for coding agents. What the plugin does is in [README.md](./README.md), and every option, key and file is in `doc/discourse-graphs.txt`.

This is an independent, unofficial plugin of the [Discourse Graphs](https://github.com/DiscourseGraphs/discourse-graph) family, called upstream here. It has the same standards, names and behavior. Never present it as the work of the Discourse Graphs team, and never name the app upstream runs in: not in the docs, messages, code, tests or commits. Only ids that the backend and the file formats need keep that name.

## Commands

```sh
make deps test
DG_TEST_FILE=tests/test_schema.lua make deps test
stylua --check lua plugin scripts tests
```

- `DG_TEST_FILE` takes paths from the root, separated by spaces.
- A test that would wait for input fails: script the answer with `tests/helpers.lua`.
- The cases that need `DG_TEST_SUPABASE_URL` and `DG_TEST_SUPABASE_PUBLISHABLE_KEY` are skipped with a note. Point them only at a local Supabase.
- The StyLua version is in `.github/workflows/ci.yml`. If it is not installed, say the check did not run.

## Layout

- `lua/discourse-graphs/` has one folder per subject, with its views and its logic together. Files ported from upstream keep its file names; the folders, and the files a big one is split into, are ours.
- Shared by every subject: `lib/` (text, formats, HTTP, errors), `host/` (files, buffers, notices) and `ui/` (pickers and generic views).
- Subjects: `nodes/`, `relations/`, `context/`, `search/`, `canvas/`, `code/`, `views/`, `schema/`, `templates/`, `settings/`, `sync/`, `import/` and `commands/`.
- A new file goes in the folder of its subject. A new folder needs more than one file, and there is no general `utils/` at the root.
- `workspace.lua`, `metadataCache.lua`, `fileManager.lua`, `editor.lua` and `frontmatter.lua` in `host/` stand for the API of the app upstream runs in.
- A command is in `COMMANDS` in `commands/registerCommands.lua` and in `COMMAND_IDS` in `plugin/discourse-graphs.lua`, in the same order.

## Code

- No comments, only `---@` annotations. 80 columns. `tests/test_style.lua` checks both.
- The least code that works: reuse what is in `lib/`, `host/` and `ui/` first, and no abstraction before a second caller.
- Early returns and small functions. Flatten callbacks with `lib/async.lua`.
- `local M = {}`, exports as `function M.name()`, private helpers as `local name = function()`. camelCase, constants in `UPPER_SNAKE`.
- One params table where upstream takes an object, otherwise at most three parameters, `plugin` first.
- An expected failure returns `nil, errors.new(code, message)`. Wrap commands, autocommands, timers and callbacks in `errors.guard(context, fn)`. Never drop an error: log what failed.
- Neovim 0.11 is the minimum. No dependency. No global key: only `<Plug>` and buffer-local mappings.
- New behavior and fixed bugs have a case in `tests/test_<area>.lua`, named `T["area: sentence stating the fact"]`.

## Same as upstream

- Names, command ids, messages, behavior and file formats are those of upstream. Read the upstream source before changing ported behavior, with the `dg-parity-check` skill.
- Safety wins over parity. Report an upstream bug, don't port it.
- `PLUGIN_VERSION` in `constants.lua` is ours. `FORMAT_VERSION` is the upstream version whose files we write.

## Safety

- Never write over a file that does not parse, lose unknown keys or reorder keys. Only `relations.json` drops unknown top-level keys, as upstream does.
- After waiting for the network, read a file again before changing it.
- Secrets and personal settings never go in a file that can be committed, in a log or in a message. No address or key of the Discourse Graphs backend in the repository.
- Nothing is uploaded or deleted unless the user asked for it.
- Opening a folder can write to it. Try a change on a copy, with the `dg-neovim-load-plugin` skill, never on `tests/fixtures/` or a real project.

## Finishing

- A change a user would notice updates `README.md` and `doc/discourse-graphs.txt`.
- Commit subject: `area: what is now true`, lowercase, no period, with a body that says why.
- Commit, push, tag, release or open an issue only when asked.

The skills are in `.agents/skills/`, and `.claude/skills` links there. They call each other `$name`: in Claude Code that is `/name`.
