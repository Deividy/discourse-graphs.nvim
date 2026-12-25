# discourse-graphs.nvim

[![CI](https://github.com/Deividy/discourse-graphs.nvim/actions/workflows/ci.yml/badge.svg)](https://github.com/Deividy/discourse-graphs.nvim/actions/workflows/ci.yml)

A simple neovim plugin to mark code and notes as **questions**, **claims**, **evidence** and **sources**, and connect them.

Tired of finding out why something works like that, and two months later having to find out all over again? Well, well, well, mark it right there in the code and your problems are gone!

![Code with the names of its nodes at the end of the lines, and the context panel on the right](assets/images/code.png)

This is an unofficial port of [Discourse Graphs](https://discoursegraphs.com), with the same commands and the same names.

***Zero deps*** - It needs neovim 0.11+ and that's it. No other plugin, no server, no account. Everything is markdown and json in your project.

---

## Install

With lazy.nvim:

```lua
{ "Deividy/discourse-graphs.nvim", lazy = false }
```

With neovim 0.12+, no plugin manager:

```lua
vim.pack.add({ "https://github.com/Deividy/discourse-graphs.nvim" })
```

---

## How to use

Select some code and run:

```vim
:DG create-discourse-node
```

Write what you found, `<Tab>` to pick the type, `<CR>` to create. Done :)

![The form: a sentence, the four types, the relation and the selected code](assets/images/form.png)

It creates a markdown file that knows where the code is, even if the lines move. We never touch your code.

---

## Commands

The command is `:DiscourseGraphs`, and `:DG` is the alias. They are the same thing, use the one you like.

| command | alias | what it does |
| :- | :- | :- |
| `:DiscourseGraphs` | `:DG` | Opens a menu with all the commands |
| `:DiscourseGraphs open-node-search` | `:DG open-node-search` | Runs a command |

No need to memorize anything: type `:DG ` and press `<Tab>`.

### The ones you will use every day

| command | what it does |
| :- | :- |
| `:DG create-discourse-node` | Create a node from the selection, or from the function under the cursor |
| `:DG add-relation` | Connect the node to another one |
| `:DG toggle-discourse-context` | Open or close the panel with the nodes of the file and their relations |
| `:DG open-node-search` | Search for a node |
| `:DG create-base-for-node-type` | See the nodes in a table |
| `:DG open-graph-view` | See everything as a graph, in the browser |

![A table with the name, type, relations, date and code of each node](assets/images/table.png)

![A graph where evidence supports claims and claims inform questions](assets/images/graph.png)

### Create and edit nodes

| command | what it does |
| :- | :- |
| `:DG modify-discourse-node` | Change the content of a node |
| `:DG turn-into-discourse-node` | Pick a type and turn the selection into a node |
| `:DG convert-current-page-to-discourse-node` | Turn the whole file into a node |
| `:DG convert-into` | Same, but picks the type first |
| `:DG convert-to-node` | Turn the image under the cursor into a node |
| `:DG bulk-identify-discourse-nodes` | Find notes that look like nodes and convert them all at once |

### Writing markdown

| command | what it does |
| :- | :- |
| `:DG insert-node-link` | Search for a node and link to it, or just type `@` |
| `:DG insert-node-tag` | Tag the line as a possible node, or just type `\` |
| `:DG create-node-from-tag` | Turn the tagged line into a node |
| `:DG open-discourse-context-popover` | See the relations of the link under the cursor |

### Canvas

| command | what it does |
| :- | :- |
| `:DG create-discourse-graph-canvas` | Create a canvas |
| `:DG add-discourse-node-to-canvas` | Add a node to it |
| `:DG add-discourse-relation-to-canvas` | Add a relation to it |
| `:DG open-canvas-visual-view` | See the canvas in the browser |
| `:DG switch-to-tldraw-edit` | See the markdown of the canvas |
| `:DG switch-to-tldraw-preview` | Go back to the canvas |

### Settings and help

| command | what it does |
| :- | :- |
| `:DG open-discourse-graph-settings` | Change types, colors, relations and folders |
| `:DG export-dg-schema` | Save your types and relations to a file |
| `:DG import-dg-schema` | Load them from a file |
| `:DG export-json-ld` | Export all nodes and relations, to open them in other tools |
| `:DG show-help-menu` | Docs, community, feedback and settings |
| `:DG send-feedback` | Send feedback, needs a backend |

### Sync

These need a Discourse Graphs backend. It's all off by default, nothing leaves your machine until you configure it: `:help discourse-graphs-sync`.

| command | what it does |
| :- | :- |
| `:DG sync-discourse-nodes-to-supabase` | Send your nodes and relations |
| `:DG publish-discourse-node` | Share the current node with your group |
| `:DG import-nodes-from-another-space` | Get nodes from other people |
| `:DG refresh-imported-nodes` | Update the ones you imported |

---

## Keys

We don't map any key to the commands, your keys are yours. To map one, use `<Plug>(dg-the-command)`. This is what I use:

```lua
vim.keymap.set({ "n", "x" }, "<leader>nn", "<Plug>(dg-create-discourse-node)")
vim.keymap.set({ "n", "x" }, "<leader>nr", "<Plug>(dg-add-relation)")
vim.keymap.set("n", "<leader>nc", "<Plug>(dg-toggle-discourse-context)")
vim.keymap.set("n", "<leader>ns", "<Plug>(dg-open-node-search)")
vim.keymap.set("n", "<leader>nb", "<Plug>(dg-create-base-for-node-type)")
vim.keymap.set("n", "<leader>ng", "<Plug>(dg-open-graph-view)")
vim.keymap.set("n", "<leader>nm", "<Plug>(DiscourseGraphs)")
```

---

## Help

| command | what it does |
| :- | :- |
| `:help discourse-graphs` | Everything: options, keys of each screen, files, limits |
| `:checkhealth discourse-graphs` | Something is weird? Start here |

Found a bug? [Open an issue](https://github.com/Deividy/discourse-graphs.nvim/issues) :)

---

## Working with your team

Commit the `.discourse-graphs/` folder and the notes, and everybody has the same graph. Your personal settings are not committed.

---

## Development

```shell
make deps test
```

To run only one file: `DG_TEST_FILE=tests/test_schema.lua make test`. We check the format with `stylua --check lua plugin scripts tests`.

---

## License

[Apache 2.0](LICENSE). Ported to Lua from [DiscourseGraphs/discourse-graph](https://github.com/DiscourseGraphs/discourse-graph), Copyright 2024 Homeworld Collective.
