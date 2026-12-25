---
name: dg-pr-adherence-check
description: Review a PR or local diff for adherence to the code standards of discourse-graphs.nvim, report concerns to the author, and return a Standards check checkbox. Use before handoff or requesting review, alongside scope-check.
---

# PR adherence check

Review the final change against the repository's current rules. Remain read-only unless the user authorizes fixes or PR updates. Do not post comments, request reviews, or change issues as part of this check.

## Resolve the evidence

1. Use the supplied PR or resolve the current branch's PR. Read its title, base and head commits, complete diff, body, checks, and review state. For local work, compare with the merge base of the intended PR base and include staged, unstaged, and relevant untracked files. Identify unavailable metadata and explicitly exclude unrelated local work.
2. Read the rules below, `tests/test_style.lua`, `stylua.toml`, and `.github/workflows/ci.yml`. If the change edits any of them, or this skill, also inspect the base versions so removing a requirement cannot silently erase a finding.
3. Use the repository's `$scope-check` skill for the `Done When` boundary and its separate Scope check output. A missing issue blocks the scope conclusion, not independent standards checks.
4. Use command results and manual testing evidence tied to the reviewed revision. A checked box or successful unrelated CI job is not proof of all validation. Record the reviewed head and any local changes so stale evidence is identifiable.

## Run the checks

```sh
DG_TEST_FILE=tests/test_style.lua make deps test
make deps test
stylua --check lua plugin scripts tests
```

CI pins the StyLua version and runs the tests on every Neovim version of its matrix. If StyLua is not installed, report the formatting check as not run.

## Repository rules

The base is the Discourse Graphs [style guide](https://github.com/DiscourseGraphs/discourse-graph/blob/main/STYLE_GUIDE.md) and [PR guidelines](https://github.com/DiscourseGraphs/discourse-graph/blob/main/PR_GUIDELINES.md). Their tooling, ticket, and video requirements do not apply here. These rules replace or add to them.

Enforced by `tests/test_style.lua`:

- Code has no comments. The only `--` lines are LuaCATS annotations such as `---@param`. This is stricter than upstream: names and small functions explain the code, and `README.md`, the help file, or a commit body records the rest.
- Lines stay within 80 columns, except a lone string or an annotation. No tabs and no trailing spaces.
- `README.md` is the only Markdown file outside `.agents/skills/`.
- `COMMAND_IDS` in `plugin/discourse-graphs.lua` lists the same ids, in the same order, as `COMMANDS` in `lua/discourse-graphs/utils/registerCommands.lua`.

Checked by reading:

- **Upstream names:** A ported file, function, type, field, constant, and user-facing string keeps its name and wording from the Obsidian plugin, and the file keeps its folder. The database format and the flows match too. Behavior must also make sense in a shared code repository: no secret or personal setting in a file that can be committed, no upload or deletion nobody asked for, no damaged file written over. Use `$dg-obsidian-parity-check` when the change touches ported behavior.
- **Module shape:** `local M = {}`, exports as `function M.name(...)`, private helpers as `local name = function(...)`. camelCase for functions and variables, `UPPER_SNAKE` for constants. `require` lines come first.
- **Parameters:** One table where upstream takes a params object. Otherwise prefer at most three positional parameters, `plugin` first.
- **Control flow:** Prefer early returns, lookup tables, and small functions. No abstraction before a second caller.
- **Errors:** Expected failures are returned as `nil, err`, made with `errors.new(code, message)`. Commands, autocommands, timers, and callbacks are wrapped with `errors.guard(context, fn)`. A `pcall` must not hide a failure.
- **Compatibility:** Neovim 0.11 is the minimum. No required dependency. No global mapping: only `<Plug>` mappings and buffer-local ones.
- **Workspace data:** A change must not lose unknown keys, reorder keys.
- **Secrets:** Nothing logs or shows `spacePassword`, tokens, or keys. No backend address or key of the Discourse Graphs team is in code, tests, or docs.
- **Tests:** New functionality has tests in `tests/test_<area>.lua`, named `T["area: sentence stating the fact"]`. They use the temporary workspaces of `tests/helpers.lua`, cover error paths, and contain no real data.
- **Docs:** A change that a user would notice updates `README.md` and `doc/discourse-graphs.txt`. Use `$update-user-docs`.
- **Commits:** The subject is `area: what is now true`, as in `git log --oneline`. Unrelated refactors, features, and formatting go in separate commits or PRs.

## Evaluate adherence

- Inspect the complete diff and enough surrounding code to assess the applicable rules. Focus findings on introduced or modified code, not unrelated existing debt.
- Distinguish mandatory rules from preferences. Words such as “prefer” and the upstream size targets (about 200 changed lines, up to 400 without tests) need judgment. Above 400 changed lines, excluding tests, check for a short explanation of why the change cannot be split and where to start reading, rather than rejecting the size alone.
- Check that a PR body leads with the result, names what needs careful review, and does not contain a file-by-file summary or full command output.
- Explain concerns briefly to the author so they can address them. Do not invent exceptions, approval, or testing outcomes. If rules conflict without a clear applicable resolution, report the gap instead of guessing.
- Keep scope expansions in Scope check. Standards check only records whether the check ran.

## Return the result

Return a copy-ready section:

```markdown
## Standards check

- [x] Ran `$dg-pr-adherence-check` against the final diff and PR metadata.
```

The checkbox means the review ran, not that all requirements passed. If the diff cannot be resolved or the review could not run, leave it unchecked and tell the author what blocked it. Separately make any outstanding findings or unverified requirements known to the author; do not require these details in the PR body. Rerun affected checks after changes to code, rules, or PR metadata.

---

Adapted from [`dg-pr-adherence-check`](https://github.com/DiscourseGraphs/discourse-graph/tree/main/.agents/skills/dg-pr-adherence-check) in the Discourse Graphs monorepo (Apache-2.0). Changed for this repository.
