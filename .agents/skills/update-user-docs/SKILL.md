---
name: update-user-docs
description: Update README.md and the help file when a feature or behavior change ships. Run when the dev invokes it manually so the docs are part of the change that is ready for review. Optionally pass a PR number for an already-merged PR.
metadata:
  argument-hint: "[PR number]"
---

# Update Docs

Update user-facing documentation when a feature or behavior change ships.
If `$ARGUMENTS` is provided, treat it as a GitHub PR number. Use `gh pr view $ARGUMENTS` and `gh pr diff $ARGUMENTS` to get the description, changed files, and diff. Use this instead of the current branch context.

If no argument is provided, use the current branch's diff against main, uncommitted changes, commit messages, and any linked issue to determine what changed.

## Guardrails

- User docs live in two files: `README.md` and `doc/discourse-graphs.txt`. Edit only these.
- Do not add another Markdown file. `tests/test_style.lua` refuses it.
- Do not change code unless the dev explicitly asks for that separately. A wrong description in `registerCommands.lua` is reported, not fixed here.
- Concepts shared with Obsidian are documented by the Discourse Graphs team at https://discoursegraphs.com/docs/obsidian. Link there instead of copying.
- Keep the statement that this is an unofficial community plugin.

## When to Run

On demand. Two modes:

- **Current branch** - Run when the change is ready for review.
- **Merged PR** - Pass a PR number to write docs for an already-merged PR that's missing documentation.

## Step 1: Gather Context

### If running for the current branch

1. **Changed files** - Run `git diff main...HEAD --name-only` and `git status --short`. For work committed on `main`, use the commits the dev names. Leave out changes of another contributor in the same tree.
2. **Commit messages** - Run `git log main..HEAD --oneline` for a summary of what was done.
3. **Issue** - If a GitHub issue is linked, read it with `gh issue view <number>`.

### If running for a merged PR

1. **PR details** - Run `gh pr view <PR_NUMBER>` to get the title, description, and linked issues.
2. **Changed files** - Run `gh pr diff <PR_NUMBER> --name-only` to identify what changed.

## Step 2: Determine If Docs Are Needed

Apply the scope detection heuristic. See [scope-detection.md](references/scope-detection.md) for the yes/no lists and the mapping from source files to sections.

If no docs update is needed, inform the dev and stop.

## Step 3: New Section vs Update Existing

1. Search both files for the feature, setting, command, or option.
2. Prefer updating an existing section when the change extends or corrects a documented feature.
3. Add a section only when the feature has no natural existing home.
4. If multiple plausible homes exist, ask the dev which section should own the content.

## Step 4: Write or Update the Docs

Follow the formatting rules in [doc-conventions.md](references/doc-conventions.md). Update both files when both describe the feature.

## Step 5: Verification

1. Check every command id, option, default, key, and message against the code.
2. Check that the help tags build, on a copy so that no `tags` file is left in the repository:

   ```sh
   HELP_DIR="$(mktemp -d)"
   cp doc/discourse-graphs.txt "$HELP_DIR"
   nvim --clean --headless -c "helptags $HELP_DIR" -c "qall!"
   ```

3. Run `DG_TEST_FILE=tests/test_style.lua make deps test`.
4. Present the changes to the dev for review, with any stale content you noticed.
5. Leave all changes as unstaged modifications. The dev reviews and commits themselves.

---

Adapted from [`update-user-docs`](https://github.com/DiscourseGraphs/discourse-graph/tree/main/.agents/skills/update-user-docs) in the Discourse Graphs monorepo (Apache-2.0). Changed for this repository.
