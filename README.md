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

There is no `setup()` to call. No keys are mapped for you either, so pick your own. These work well:

```lua
vim.keymap.set({ "n", "x" }, "<Leader>nn", "<Plug>(dg-create-discourse-node)")
vim.keymap.set({ "n", "x" }, "<Leader>nr", "<Plug>(dg-add-relation)")
vim.keymap.set("n", "<Leader>nc", "<Plug>(dg-toggle-discourse-context)")
vim.keymap.set("n", "<Leader>ns", "<Plug>(dg-open-node-search)")
vim.keymap.set("n", "<Leader>nb", "<Plug>(dg-create-base-for-node-type)")
vim.keymap.set("n", "<Leader>ng", "<Plug>(dg-open-graph-view)")
vim.keymap.set({ "n", "x" }, "<Leader>nm", "<Plug>(DiscourseGraphs)")
```

## Your first node

Open a file, select a few lines and press `<Leader>nn`.

![The form: a sentence, the four types, the relation and the selected code](assets/images/form.png)

Write what you have to say, press `<Tab>` until the type is right, then `<CR>`. That's it. Your code file is not touched: the node is a new Markdown file that remembers where the code is, and finds it again when lines move.

Without a selection, the node is about the function under the cursor. If the code already has a node, the form offers to relate the two, and `<C-l>` picks how. If you start writing something that already exists, it shows up below, and `<Down>` picks it.

## Finding things again

**Right there in the code.** The nodes of a line are shown at its end. `<Leader>nc` opens a panel with every node of the file, and `<CR>` jumps between the code and the note.

**By name.** `<Leader>ns` searches as you type.

**In a table.** `<Leader>nb` lists the nodes of one type, or all of them. `s` sorts, `f` filters, `<CR>` opens.

![A table with the name, type, relations, date and code of each node](assets/images/table.png)

**As a graph.** `<Leader>ng` opens the whole picture in your browser. Click a node to read it. A terminal can't draw this well, so the plugin writes one local HTML page, which loads nothing from the network.

![A graph where evidence supports claims and claims inform questions](assets/images/graph.png)

## Writing notes

In Markdown files, type `@` to search for a node and link to it, or `\` to tag a line as a possible claim or piece of evidence. `:DG create-node-from-tag` turns that line into a node later.

There is also a canvas, if you like to lay things out by hand: `:DG create-discourse-graph-canvas`.

## Working with others

Commit the `.discourse-graphs/` folder and the notes, and your team shares the same graph. Personal settings stay in a file that git ignores.

You can change the types, their colors, the relations between them and the folder for new notes with `:DG open-discourse-graph-settings`.

Sync, publishing and importing between spaces need a Discourse Graphs backend. They are off until you configure one, and nothing leaves your machine before that. See `:help discourse-graphs-sync`.

## All the rest

`:DG` opens a menu with every command, and `:DG <Tab>` completes them. If you already use telescope.nvim, fzf-lua, snacks.nvim or mini.pick, menus open in it.

- `:help discourse-graphs` has every command, key and option.
- `:checkhealth discourse-graphs` tells you what is wrong when something is.

## Development

```sh
make deps test
```

One file: `DG_TEST_FILE=tests/test_schema.lua make test`. The tests that need a backend are skipped unless `DG_TEST_SUPABASE_URL` and `DG_TEST_SUPABASE_PUBLISHABLE_KEY` point at a local Supabase. Formatting is checked with `stylua --check lua plugin scripts tests`. Skills for coding agents are in `.agents/skills/`.

## License

[Apache 2.0](LICENSE). Ported to Lua from [DiscourseGraphs/discourse-graph](https://github.com/DiscourseGraphs/discourse-graph), Copyright 2024 Homeworld Collective.
