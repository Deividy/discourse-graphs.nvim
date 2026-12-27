---
name: dg-neovim-load-plugin
description: Load the local discourse-graphs.nvim into a clean Neovim against a temporary copy of the fixture workspace, verify that it attached, run an optional feature script, and capture proof. Use for live proof of a change beyond the unit tests.
---

# DG Neovim Load Plugin

Use this skill for one complete lifecycle: copy the fixture workspace, start a Neovim without the user's configuration, load the plugin from the working tree, verify it, run an optional script, capture proof, and clean up.

Opening a workspace writes to it: `data.json` can be rewritten on attach, and relation and sync commands add missing `nodeInstanceId`s. Always work on a copy.

## Quick Start

Run from the repository root:

```sh
PROOF_DIR="$(mktemp -d)"
cp -R tests/fixtures/workspace "$PROOF_DIR/workspace"
export XDG_STATE_HOME="$PROOF_DIR/state"
nvim --clean -n --headless --cmd "set runtimepath^=$PWD" \
  "$PROOF_DIR/workspace/Notes/Plain note.md" \
  -c "checkhealth discourse-graphs" \
  -c "write! $PROOF_DIR/health.txt" -c "qall!"
```

`health.txt` is the readiness proof. It must say `Notes folder:` with the path of the copy, and must report no error. `--clean` skips the user's configuration and plugins, `XDG_STATE_HOME` keeps its state folder out of the way, and `-n` writes no swap file. When each command runs in a new shell, set both variables again.

## Run a feature

Put the feature steps in a Lua file in `$PROOF_DIR`, not in the repository. This one runs a command and saves the screen as text, virtual text and side windows included:

```lua
vim.cmd("DG toggle-discourse-context")
vim.cmd("redraw")

local rows = {}
for row = 1, vim.o.lines do
  local cells = {}
  for column = 1, vim.o.columns do
    table.insert(cells, vim.fn.screenstring(row, column))
  end
  table.insert(rows, (table.concat(cells):gsub("%s+$", "")))
end
vim.list_extend(rows, vim.split(vim.fn.execute("messages"), "\n"))
vim.fn.writefile(rows, vim.env.PROOF_DIR .. "/screen.txt")
```

Save it as `$PROOF_DIR/feature.lua` and run it on a note that has relations:

```sh
PROOF_DIR="$PROOF_DIR" nvim --clean -n --headless \
  --cmd "set runtimepath^=$PWD" --cmd "set columns=120 lines=30" \
  "$PROOF_DIR/workspace/DiscourseGraph/CLM - Swallows can carry coconuts.md" \
  -c "luafile $PROOF_DIR/feature.lua" -c "qall!"
```

- Add assertions with `assert(...)`. A failed one is printed, but Neovim still exits with 0, so check the output and `screen.txt`, not the exit code.
- A command that asks for input waits forever in a headless Neovim. Replace `vim.ui.select` or `vim.ui.input` in the script first, as `tests/helpers.lua` does.

See what the feature changed in the workspace:

```sh
diff -r tests/fixtures/workspace "$PROOF_DIR/workspace"
```

## Interactive session

For a person to try the change, leave out `--headless` and the `-c` arguments:

```sh
nvim --clean -n --cmd "set runtimepath^=$PWD" "$PROOF_DIR/workspace/Notes/Plain note.md"
```

An agent without a terminal gives this command to the user instead of running it.

## Clean up

Report the proof, then remove the folder this skill created:

```sh
rm -r "$PROOF_DIR"
```

## Safety Notes

- Do not open `tests/fixtures/workspace` itself or a real workspace. If the user asks for proof on their own workspace, copy it first and do not commit or publish anything from it.
- Do not set `supabaseUrl`, `supabasePublishableKey`, or `nextApiRoot` in this workflow. Without them nothing is sent anywhere.
- Do not commit proof files.
- Keep feature steps and assertions in the script. A behavior worth keeping becomes a case in `tests/`.

---

Adapted from [`dg-roam-load-extension`](https://github.com/DiscourseGraphs/discourse-graph/tree/main/.agents/skills/dg-roam-load-extension) and [`dg-roam-playwright-session`](https://github.com/DiscourseGraphs/discourse-graph/tree/main/.agents/skills/dg-roam-playwright-session) in the Discourse Graphs monorepo (Apache-2.0). Changed for this repository.
