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

`lua/discourse-graphs/` has one folder per subject, with its views and its logic together.

| Folder | What is in it | May require |
| --- | --- | --- |
| `lib/` | text, formats, HTTP, errors, notices | `lib/` |
| `host/` | files, buffers, frontmatter: the API of the app upstream runs in | `lib/`, the root |
| `ui/` | pickers and generic views | `lib/`, `host/`, the root |
| `nodes/`, `relations/`, `context/`, `search/`, `canvas/`, `code/`, `views/`, `schema/`, `templates/`, `settings/`, `sync/`, `import/` | one subject each | all but `commands/` |
| `commands/` | the `:DG` commands | all |

- `canvas/` is split again: `document/` (the file), `shapes/`, `actions/`, `overlays/` (dialogs) and `view/`.
- A file is about one thing and is named after it. Files ported from upstream keep its names; the folders, and the files a big one is split into, are ours.
- No folder with a single file, and none called `utils`, `helpers` or `common`: name the subject.
- Requires are at the top. Only entry points require inside a function, to load late: `init.lua`, `health.lua`, `plugin/`, `commands/registerCommands.lua` and callbacks that open another view. Never do it to hide a cycle: move the shared part to its own file.

## Code

- The least code that works: reuse what is in `lib/`, `host/` and `ui/` first, and no abstraction before a second caller.
- Early returns and small functions. A function that needs a closure full of helpers is a file: pass a table of state to plain functions.
- `local M = {}`, exports as `function M.name()`, private helpers as `local name = function()`. camelCase, constants in `UPPER_SNAKE`.
- `plugin` or `client` first, a callback last. A params table where upstream takes an object, or past four parameters.
- An expected failure returns `nil, errors.new(code, message)`. Inside `async.run`, stop with `errors.raise(code, message)` or `errors.raiseIf(err)`, and use `async.await` for a call whose failure stops the work.
- Wrap commands, autocommands, timers and callbacks in `errors.guard(context, fn)`. Never drop an error: log what failed.
- Neovim 0.11 is the minimum. No dependency. No global key: only `<Plug>` and buffer-local mappings.

The tests fail on what can be checked:

- `tests/test_style.lua`: 80 columns, and no comments, only `---@` annotations.
- `tests/test_standards.lua`: the table above, require cycles, functions over 70 lines or 4 parameters, files over 800 lines, vague or single-file folders, unused locals and undefined globals. Split the code instead of raising a limit. `lib/yamlParser.lua` is the only long file.

## Recipes

- Add a command: an entry in `COMMANDS` in `commands/registerCommands.lua`, its id in `COMMAND_IDS` in `plugin/discourse-graphs.lua` in the same order, the code in the folder of its subject.
- Add a file: in the folder of its subject, required by its full path, `discourse-graphs.<folder>.<file>`.
- Add a test: new behavior and fixed bugs have a case in `tests/test_<area>.lua`, named `T["area: sentence stating the fact"]`. Replace a function of a module with `helpers.stub`, a whole module with `helpers.standIn`.

## Same as upstream

- Names, command ids, messages, behavior and file formats are those of upstream. Read the upstream source before changing ported behavior.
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
