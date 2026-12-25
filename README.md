# discourse-graphs.nvim

Your code explains what it does. It rarely explains why you believe it works.

This plugin lets you mark any piece of code, or any note, as a **question**, a **claim**, a piece of **evidence** or a **source**, and connect them. Next time someone asks "why does memory grow until we restart?", the answer is a few keys away, with the lines of code that prove it.

![Code with the names of its nodes at the end of the lines, and the context panel on the right](assets/images/code.png)

It is an unofficial Neovim port of [Discourse Graphs](https://discoursegraphs.com). It needs Neovim 0.11 and nothing else: no other plugin, no server, no account. Everything is plain Markdown and JSON in your project.

## Install

With lazy.nvim:

```lua
{ "Deividy/discourse-graphs.nvim", lazy = false }
```

With Neovim 0.12's own package manager:

```lua
vim.pack.add({ "https://github.com/Deividy/discourse-graphs.nvim" })
```

## Use

Select a few lines of code and run `:DG create-discourse-node`. Write what you have to say, pick the type with `<Tab>` and press `<CR>`.

![The form: a sentence, the four types, the relation and the selected code](assets/images/form.png)

The node is a new Markdown file that remembers where the code is, even when lines move. Your code is not touched.

The command is `:DiscourseGraphs`, and `:DG` is its short alias. Both do the same. `<Tab>` completes the names.

| Command | What it does |
|---|---|
| `:DG create-discourse-node` | Create a node about the selection or the function at the cursor |
| `:DG add-relation` | Connect it to another node |
| `:DG toggle-discourse-context` | Show the nodes of this file and their relations |
| `:DG open-node-search` | Find a node by its title |
| `:DG create-base-for-node-type` | List all nodes in a table |
| `:DG open-graph-view` | See all nodes as a graph, in the browser |
| `:DG` | Menu with every command |

![A table with the name, type, relations, date and code of each node](assets/images/table.png)

![A graph where evidence supports claims and claims inform questions](assets/images/graph.png)

## Keys

The plugin does not map any key to these commands. To use keys, add the ones you want to your config and change them as you like:

```lua
vim.keymap.set({ "n", "x" }, "<Leader>nn", "<Plug>(dg-create-discourse-node)")
vim.keymap.set({ "n", "x" }, "<Leader>nr", "<Plug>(dg-add-relation)")
vim.keymap.set("n", "<Leader>nc", "<Plug>(dg-toggle-discourse-context)")
vim.keymap.set("n", "<Leader>ns", "<Plug>(dg-open-node-search)")
vim.keymap.set("n", "<Leader>nb", "<Plug>(dg-create-base-for-node-type)")
vim.keymap.set("n", "<Leader>ng", "<Plug>(dg-open-graph-view)")
vim.keymap.set("n", "<Leader>nm", "<Plug>(DiscourseGraphs)")
```

Every command has three forms, and they all do the same:

| Form | Example |
|---|---|
| Full | `:DiscourseGraphs open-node-search` |
| Alias | `:DG open-node-search` |
| For keys | `<Plug>(dg-open-node-search)` |

## Writing notes

In Markdown files, type `@` to search for a node and link to it, or `\` to tag a line as a possible claim or piece of evidence. `:DG create-node-from-tag` turns that line into a node later.

There is also a canvas, if you like to lay things out by hand: `:DG create-discourse-graph-canvas`.

## Working with others

Commit the `.discourse-graphs/` folder and the notes, and your team shares the same graph. Personal settings stay in a file that git ignores.

You can change the types, their colors, the relations between them and the folder for new notes with `:DG open-discourse-graph-settings`.

Sync, publishing and importing between spaces need a Discourse Graphs backend. They are off until you configure one, and nothing leaves your machine before that. See `:help discourse-graphs-sync`.

## All the rest

If you already use telescope.nvim, fzf-lua, snacks.nvim or mini.pick, menus open in it.

- `:help discourse-graphs` has every command, key and option.
- `:checkhealth discourse-graphs` tells you what is wrong when something is.

## Development

```sh
make deps test
```

One file: `DG_TEST_FILE=tests/test_schema.lua make test`. The tests that need a backend are skipped unless `DG_TEST_SUPABASE_URL` and `DG_TEST_SUPABASE_PUBLISHABLE_KEY` point at a local Supabase. Formatting is checked with `stylua --check lua plugin scripts tests`. Skills for coding agents are in `.agents/skills/`.

## License

[Apache 2.0](LICENSE). Ported to Lua from [DiscourseGraphs/discourse-graph](https://github.com/DiscourseGraphs/discourse-graph), Copyright 2024 Homeworld Collective.
