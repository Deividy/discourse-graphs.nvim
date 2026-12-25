# discourse-graphs.nvim

[Discourse Graphs](https://discoursegraphs.com) for Neovim: turn notes and code into questions, claims and evidence, relate them, and find them again.

Unofficial community plugin.

## Requirements

- Neovim 0.11 or newer.
- `curl` on the `PATH` for the network features (sync, publish, import from another space, feedback).
- Optional: `git`, to link a code reference to its commit.
- Optional: a tree-sitter parser for your language, to name the function a code reference is in. Neovim ships the ones for C, Lua and Vim script.
- Optional: snacks.nvim, telescope.nvim, fzf-lua or mini.pick. Without one of them `vim.ui.select` is used.

## Install

lazy.nvim:

```lua
{
  "Deividy/discourse-graphs.nvim",
  lazy = false,
}
```

`vim.pack` (Neovim 0.12 or newer):

```lua
vim.pack.add({ "https://github.com/Deividy/discourse-graphs.nvim" })
```

Any other plugin manager works: the plugin is a plain runtime path directory with `plugin/`, `lua/` and `doc/`.

The plugin loads its modules on first use, so it does not need lazy loading.

## Start

Open any file in any folder and run `:DG create-discourse-node`. The first `:DG` creates `.discourse-graphs/` in the project root: the nearest folder that already has one or that is the root of a git repository, else the folder of the file. Your home folder is refused.

| Path | Content |
|---|---|
| `.discourse-graphs/data.json` | Settings of the project: node types, relation types, relations between types, folders |
| `.discourse-graphs/local.json` | Your own settings: hotkeys, overlays, sync mode, username, the id of your space in the backend. The plugin adds it to `.discourse-graphs/.gitignore` |
| `.discourse-graphs/relations.json` | Relations between nodes |
| `<node name>.md` | A node: a Markdown file whose frontmatter has its type. Setting "Discourse nodes folder path" picks the folder |

The folder can be committed: `local.json` stays out of git, so turning sync mode on never turns it on for others. The password of your space in the backend is not in it: it is in a file only you can read, in `discourse-graphs/` under your state folder (`~/.local/state` on Linux and macOS). Whoever clones the repository gets a space of their own.

## Code

A node can be about code. Select lines in any file and run `:DG create-discourse-node`, then choose the type (question, claim, evidence, source or one of yours) and write what you have to say. The code file is not changed. The node keeps where the code is, the function it is in, a link to the commit when the file has no uncommitted changes, and the code itself:

````markdown
---
nodeTypeId: node_XJfBLpbQ1o1DXix0EbwnP
codeReferences:
  - src/cache.lua#L3-L5
---

`src/cache.lua#L3-L5` `M.get` [a1b2c3d](https://github.com/lab/birds/blob/…)

```lua
function M.get(key)
  return M.entries[key]
end
```
````

- Without a selection, the function at the cursor is taken, or the line when there is no function. On a blank line the node is about the whole file.
- `:DG create-node-from-tag` on a comment such as `cache is slow #clm-candidate` starts the node with that text.
- The link to the commit is there when the commit is on a remote branch.
- Choose an existing node in the form to add the code to it. A node can have any number of references, in any number of files.
- When the cursor is on code that already has a node, the form can relate the new node to it, for example evidence to the claim it supports.
- `:DG convert-current-page-to-discourse-node` in a file that is not Markdown makes a node about the whole file.
- The code shows the names of its nodes at the end of the line. Setting "Show discourse context overlay" turns that off.
- `:DG toggle-discourse-context` lists the nodes of the current code file, and the code of the current node. `<CR>` goes from one to the other.
- `add-relation`, `modify-discourse-node` and `publish-discourse-node` act on the node of the code at the cursor.

A reference is found again by its text, so it follows the code when lines are added or removed above it. When the code itself was edited, or the file is gone, it is marked "(changed)".

A node's content includes the code. With sync mode on, it is uploaded with the node, and publishing the node shares the code with the group.

## Node form

`:DG create-discourse-node` opens a form. Write the content, choose the type and press `<CR>`.

| Key | Action |
|---|---|
| `<CR>` | Create the node, or use the existing node that is chosen |
| `<Tab>`, `<S-Tab>` | Next and previous type |
| `<Down>`, `<Up>` | Choose one of the existing nodes that match |
| `<C-l>` | Next relation to the current node, when there is one |
| `<Esc>` | Back to writing, or cancel |

## See all nodes

- `:DG create-base-for-node-type` opens a table of the nodes of a type, or of all: name, type, number of relations, date and code. `<CR>` opens the node, `s` sorts by the next column, `S` reverses, `f` changes the type, `g` opens the graph.
- `:DG open-graph-view` opens every node and relation as a graph in the browser. Click a node to read it, search, and hide types. The page is a local file that loads nothing from the network. Run the command again after a change.
- `:DG open-node-search` finds a node by its title.
- `:DG create-discourse-graph-canvas` creates a canvas, where you place nodes yourself.

## Configuration

There is nothing to configure. Options are read from `vim.g.discourse_graphs` and then from `setup()`. Calling `setup()` is optional. Unknown options are refused. The defaults:

```lua
require("discourse-graphs").setup({
  workspacePath = nil,
  picker = "auto",
  attach = true,
  templatesFolder = "templates",
  newLinkFormat = "shortest",
  useMarkdownLinks = false,
  discourseContextView = { side = "right", width = 40 },
  supabaseUrl = nil,
  supabasePublishableKey = nil,
  nextApiRoot = nil,
})
```

| Option | Meaning |
|---|---|
| `workspacePath` | Path of the project root, when it should not be found from the file |
| `picker` | `"auto"`, `"snacks"`, `"telescope"`, `"fzf-lua"`, `"mini.pick"` or `"select"` |
| `attach` | Attach to the files of a folder that has `.discourse-graphs/` (tag hotkey, node search trigger, overlay, file watching) |
| `templatesFolder` | Folder of the templates that node types can use |
| `newLinkFormat` | Path in new links: `"shortest"`, `"relative"` or `"absolute"` |
| `useMarkdownLinks` | Write `[name](path)`, with a relative path, instead of `[[name]]` |
| `discourseContextView` | Side (`"left"` or `"right"`) and width of the discourse context view |
| `supabaseUrl`, `supabasePublishableKey`, `nextApiRoot` | The sync backend, see below |

Everything else (node types, relation types, folders, hotkeys, sync mode) is a setting of the folder, edited with `:DG open-discourse-graph-settings`.

## Commands

`:DiscourseGraphs <id>` runs a command and `:DG` is an alias. Ids complete with `<Tab>`. Without an id a menu of the commands opens. In visual mode the selection is passed to the commands that use one.

| Subcommand | What it does |
|---|---|
| `create-discourse-node` | Create discourse node |
| `convert-current-page-to-discourse-node` | Convert current page to discourse node |
| `bulk-identify-discourse-nodes` | Bulk identify discourse nodes |
| `open-node-search` | Open node search |
| `import-nodes-from-another-space` | Import nodes from another space |
| `refresh-imported-nodes` | Fetch latest content from imported nodes |
| `export-dg-schema` | Export discourse graph schema |
| `import-dg-schema` | Import discourse graph schema |
| `toggle-discourse-context` | Toggle discourse context |
| `send-feedback` | Send feedback |
| `open-discourse-graph-settings` | Open Discourse Graphs settings |
| `switch-to-tldraw-edit` | Switch to discourse markdown edit |
| `switch-to-tldraw-preview` | Switch to Discourse Graph canvas view |
| `create-discourse-graph-canvas` | Create new Discourse Graph canvas |
| `sync-discourse-nodes-to-supabase` | Sync discourse nodes to Supabase |
| `create-base-for-node-type` | Create Base view for node type: a table of the nodes of a type, or of all |
| `publish-discourse-node` | Publish current node to lab space |
| `convert-into` | Convert into |
| `turn-into-discourse-node` | Turn into discourse node |
| `convert-to-node` | Convert to node, for the image under the cursor |
| `modify-discourse-node` | Modify discourse node |
| `create-node-from-tag` | Create discourse node from tagged line |
| `insert-node-tag` | Insert node tag |
| `insert-node-link` | Search for a node and insert a link to it |
| `add-relation` | Add a new relation |
| `open-discourse-context-popover` | Open discourse context for the link under the cursor |
| `show-help-menu` | Discourse Graph help menu |
| `add-discourse-node-to-canvas` | Add discourse node to canvas |
| `add-discourse-relation-to-canvas` | Add discourse relation to canvas |
| `open-canvas-visual-view` | Open canvas visual view |
| `open-graph-view` | Open graph view: every node and relation, in the browser |

In Markdown buffers the node tag hotkey (setting "Node tag hotkey", `\` by default) and the node search trigger (setting "Node search trigger", `@` by default) work in insert mode, at the start of a line or after a space. Inside code or a word the key is typed, and leaving the tag menu without a choice types it too.

The ids in the frontmatter are hidden, or shown as the name of the node type, when `conceallevel` is 2. The plugin does not change that option.

In the node search `<CR>` opens the node, `<C-t>` opens it in a tab page and `<C-s>` in a split.

The help menu's status bar icon is a statusline component. It is empty unless the setting "Show help menu icon in status bar" is on:

```lua
vim.o.statusline = "%f %m%="
  .. "%{v:lua.require'discourse-graphs.utils.helpMenu'.statusline()}"
```

## Mappings

No key is mapped globally. Every command has a `<Plug>` mapping in normal and visual mode, named `<Plug>(dg-<id>)`, and `<Plug>(DiscourseGraphs)` opens the command menu:

```lua
vim.keymap.set({ "n", "x" }, "<Leader>nn", "<Plug>(dg-create-discourse-node)")
vim.keymap.set("n", "<Leader>ns", "<Plug>(dg-open-node-search)")
vim.keymap.set("n", "<Leader>nc", "<Plug>(dg-toggle-discourse-context)")
vim.keymap.set("n", "<Leader>nr", "<Plug>(dg-add-relation)")
vim.keymap.set("n", "<Leader>nb", "<Plug>(dg-create-base-for-node-type)")
vim.keymap.set("n", "<Leader>ng", "<Plug>(dg-open-graph-view)")
vim.keymap.set("n", "<Leader>nm", "<Plug>(DiscourseGraphs)")
```

The views the plugin opens define their own buffer-local mappings; `:map <buffer>` lists them.

## Settings

`:DG open-discourse-graph-settings` opens the settings in a tab page with four tabs: General, Node types, Relation types and Discourse relations.

| Key | Action |
|---|---|
| `<CR>` | Edit or toggle the setting under the cursor, expand a node type, run an action |
| `a` | Add a node type, relation type or relation |
| `d` | Delete the item under the cursor, after confirmation |
| `A` | Accept an imported (provisional) relation type or relation |
| `<Tab>`, `<S-Tab>`, `1` to `4` | Change tab |
| `q` | Close |

Every edit is saved at once. A node type or relation type that a relation uses cannot be deleted, and imported items are read only.

## Canvas

A canvas file opens as the canvas. `:DG switch-to-tldraw-edit` shows its Markdown and `:ViewAsCanvas` goes back.

| Key | Action |
|---|---|
| `<CR>` | Open the node or link under the cursor |
| `i` | Create a discourse node |
| `a` | Add an existing discourse node |
| `r` | Add a relation |
| `o` | Relations of the node under the cursor |
| `c` | Convert to a node or a relation |
| `m` | Rename the node |
| `p`, `l` | Add a link, edit a link |
| `d` | Remove the shape from the canvas |
| `s` | Switch between outline and board |
| `+`, `-`, `=` | Zoom in, zoom out, fit the board to the window |
| `v` | Open the visual view |
| `e` | Switch to Markdown |
| `R` | Refresh |

## Schema export and import

`:DG export-dg-schema` writes the selected node types, relation types, relation triples and templates to a JSON file, named `dg-schema-<folder-name>.json` by default. `:DG import-dg-schema` reads such a file, shows what is new and what already exists, and for existing items that differ lets you choose field by field between your value and the file's. A template that differs is added as a copy; the existing file is not overwritten.

## Sync backend

Sync, publish and import from another space talk to a Discourse Graphs backend: a Supabase instance and its web API. The three options are unset by default. Until all three are set and "(BETA) Sync mode" is turned on in the settings, nothing is sent anywhere and the network commands stop with a notice.

Example for a backend running on your own machine:

```lua
require("discourse-graphs").setup({
  supabaseUrl = "http://127.0.0.1:54321",
  supabasePublishableKey = "<publishable key of that backend>",
  nextApiRoot = "http://127.0.0.1:3000/api",
})
```

With sync mode on, the titles and content of discourse nodes, their relations and the node and relation types are uploaded, and node titles are sent to the backend's embedding service. Sync mode is your own choice: it is not saved in `data.json`.

Nothing is deleted from the backend by itself. `:DG sync-discourse-nodes-to-supabase` asks first when nodes in the backend are no longer in the folder.

Publishing a note also uploads the images and other files it embeds. `:DG send-feedback` needs only `nextApiRoot` and sends an email address, a title, a description, a type, the plugin version and the image you choose, if any, to `<nextApiRoot>/feedback`.

`:checkhealth discourse-graphs` tells whether the backend is configured.

## Files

- Settings are read again when `data.json` changes, for example after a `git pull`.
- `relations.json` is read, changed and written whole each time.
- A `data.json` or `relations.json` that is not valid, for example with a merge conflict, is never written over. Commands stop with an error until it is fixed, and `:checkhealth discourse-graphs` names it.
- A template file that disappears does not change the node types that use it.
- Changing a note's frontmatter rewrites the frontmatter block.
- Hidden folders and `node_modules` are not searched for nodes.

A note that is open in a modified buffer is changed in the buffer, not underneath it.

Changes made by other programs are noticed while Neovim is open: notes, `relations.json` and `data.json` are watched.

## Known limits

- A command that does not apply to the current buffer says why in a notice.
- Schema export and import ask for a file path in the command line.
- The canvas is shown as text. The width of text is estimated, so the size of a new node can differ.
- A link added to a canvas is a bookmark without a fetched title or image, and images cannot be dropped on a canvas.
- A canvas file that keeps changing on disk while it is saved is retried three times, then a notice is shown.
- Renaming a code file does not update the nodes that reference it: they say "(changed)" until the path in `codeReferences` is corrected.
- On Linux the creation time of an imported file cannot be set.

## Help

`:help discourse-graphs` and `:checkhealth discourse-graphs`.

## Tests

```sh
make deps test
```

`make deps` clones mini.test into `deps/`. The tests run in a headless Neovim against temporary copies of `tests/fixtures/workspace`; the HTTP tests start their own servers on `127.0.0.1`. A case that asks for input without a scripted answer fails, and a case that runs past `DG_TEST_TIMEOUT_MS` (120000 by default) ends the run with its name. One file can be run with:

```sh
DG_TEST_FILE=tests/test_schema.lua make test
```

The sync, publish and import cases that need a backend are skipped unless `DG_TEST_SUPABASE_URL` and `DG_TEST_SUPABASE_PUBLISHABLE_KEY` point at a local Supabase.

Formatting is checked with `stylua --check lua plugin scripts tests`.

## Agent skills

`.agents/skills/` holds the skills of the Discourse Graphs monorepo that apply here, adapted to this repository: `create-neovim-release`, `dg-create-engineering-ticket`, `dg-delegated-full-review`, `dg-engineering-writing-style`, `dg-neovim-load-plugin`, `dg-pr-adherence-check`, `scope-check` and `update-user-docs`. `dg-obsidian-parity-check` exists only here.

## License

[Apache 2.0](LICENSE). Ported to Lua from [DiscourseGraphs/discourse-graph](https://github.com/DiscourseGraphs/discourse-graph), Copyright 2024 Homeworld Collective.
