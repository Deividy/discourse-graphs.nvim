---
name: dg-pr-adherence-check
description: Review a PR or local diff for adherence to the code standards of discourse-graphs.nvim, report concerns to the author, and return a Standards check checkbox for a PR. Use before handoff or requesting review.
---

# PR adherence check

Review the final change against the repository's current rules. Remain read-only unless the user authorizes fixes or PR updates. Do not post comments, request reviews, or change issues as part of this check.

## Resolve the evidence

1. Use the supplied PR or resolve the current branch's PR. Read its title, base and head commits, complete diff, body, checks, and review state. For local work, compare with the merge base of the intended PR base and include staged, unstaged, and relevant untracked files. Identify unavailable metadata and explicitly exclude unrelated local work.
2. Read `AGENTS.md`, `tests/test_style.lua`, `stylua.toml`, and `.github/workflows/ci.yml`. If the change edits any of them, or this skill, also inspect the base versions so removing a requirement cannot silently erase a finding.
3. Use command results and manual testing evidence tied to the reviewed revision. A checked box or successful unrelated CI job is not proof of all validation. Record the reviewed head and any local changes so stale evidence is identifiable.

## Run the checks

```sh
make deps test
stylua --check lua plugin scripts tests
```

CI pins the StyLua version and runs the tests on every Neovim version of its matrix. If StyLua is not installed, report the formatting check as not run.

## Repository rules

The rules are in `AGENTS.md`. The base is the Discourse Graphs [style guide](https://github.com/DiscourseGraphs/discourse-graph/blob/main/STYLE_GUIDE.md). Its tooling, ticket, and video requirements do not apply here. Use `$dg-obsidian-parity-check` when the change touches ported behavior and `$update-user-docs` when a user would notice it.

## Evaluate adherence

- Inspect the complete diff and enough surrounding code to assess the applicable rules. Focus findings on introduced or modified code, not unrelated existing debt.
- Distinguish mandatory rules from preferences. Words such as “prefer” and the upstream size targets (about 200 changed lines, up to 400 without tests) need judgment. Above 400 changed lines, excluding tests, check for a short explanation of why the change cannot be split and where to start reading, rather than rejecting the size alone.
- Check that a PR body leads with the result, names what needs careful review, and does not contain a file-by-file summary or full command output.
- Explain concerns briefly to the author so they can address them. Do not invent exceptions, approval, or testing outcomes. If rules conflict without a clear applicable resolution, report the gap instead of guessing.

## Return the result

When there is a PR, return a copy-ready section:

```markdown
## Standards check

- [x] Ran `$dg-pr-adherence-check` against the final diff and PR metadata.
```

The checkbox means the review ran, not that all requirements passed. If the diff cannot be resolved or the review could not run, leave it unchecked and tell the author what blocked it. Separately make any outstanding findings or unverified requirements known to the author; do not require these details in the PR body. Rerun affected checks after changes to code, rules, or PR metadata.

---

Adapted from [`dg-pr-adherence-check`](https://github.com/DiscourseGraphs/discourse-graph/tree/main/.agents/skills/dg-pr-adherence-check) in the Discourse Graphs monorepo (Apache-2.0). Changed for this repository.
