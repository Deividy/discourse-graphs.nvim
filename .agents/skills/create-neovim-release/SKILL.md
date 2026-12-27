---
name: create-neovim-release
disable-model-invocation: true
description: Create a release for discourse-graphs.nvim from a requested semantic version. Use when asked to create or prepare a release of the Neovim plugin.
---

Create a release for `discourse-graphs.nvim` with version $ARGUMENTS.

A release is an annotated git tag `v{VERSION}` and a GitHub release. There is no build step: plugin managers install the repository itself. Steps 1 to 6 change only the version constant and its tests. Do not commit, tag, push, or publish before the user approves it in step 6.

Follow these steps:

## 1. Validate input

- The argument should be a semver version number (e.g. `0.5.4`). If not provided or invalid, ask the user.

## 2. Find the previous release

- Run: `gh release list --limit 5` and `git tag --list 'v*' --sort=-version:refname`
- Identify the most recent existing release (the one just before the new version being created) and note its tag name.
- If there is none, this is the first release and the range is the whole history.
- If `v{VERSION}` already exists, do not move the tag. Only its release notes can be updated.

## 3. Check the version constant

`M.PLUGIN_VERSION` in `lua/discourse-graphs/constants.lua` is the version of this plugin. It is shown in the settings and sent with feedback. Set it to `{VERSION}` and update `tests/test_settingsView.lua` and `tests/test_feedback.lua`, which assert it.

`M.FORMAT_VERSION` is the version of the Obsidian plugin whose canvas and schema files this plugin writes. Move it only when those formats change upstream. Leave `tests/fixtures/` alone.

## 4. Run the checks

- The branch is `main` and only the files of the release are changed: `git status --short --branch`
- Run: `make deps test`
- Run: `stylua --check lua plugin scripts tests`, with the StyLua version pinned in `.github/workflows/ci.yml`
- After the release commit is pushed, CI must pass for it: `gh run list --commit "$(git rev-parse HEAD)"`

Stop on a failure and report it. If a tool is missing, say which check did not run.

## 5. Generate the changelog

- With a previous release, read the commits: `git log --no-merges --format='%h %s%n%b' v{PREVIOUS}..HEAD`. Without one, leave the range out.
- If the work came through pull requests: `gh pr list --state merged --limit 100 --json number,title,mergedAt`

Write it like the previous release (`gh release view v{PREVIOUS}`): simple words, short sentences, and what changes for the user instead of how the code changed.

```
One or two sentences: what is new in this release.

## New

- **Short title**: what you can do now

## Fixes

- **Short title**: what works now

## Good to know

- What to do to update, if anything, and the Neovim versions it was tested on

**All the changes**: https://github.com/Deividy/discourse-graphs.nvim/compare/v{PREVIOUS}...v{VERSION}
```

Omit any section that has no entries. Leave out refactors, tests and agent skills. State a change in the files written to the workspace first, because it affects people who share the workspace with Obsidian. Do not present the release as one of the Discourse Graphs team.

The changelog lives in the GitHub release only. Do not add a `CHANGELOG.md`: `tests/test_style.lua` refuses it.

## 6. Show the changelog to the user and ask for confirmation

Present the generated changelog, the version changes from step 3, the check results, and the commit to be tagged. Ask if they want to:

- Edit anything before publishing
- Proceed with creating/updating the release

## 7. Create or update the release

Run this step only after approval. If step 3 changed files, commit those files alone, repeat step 4, and get approval to push `main`.

**If the release does NOT exist**, save the approved changelog to a temporary file outside the repository, then run:

```
git tag -a v{VERSION} -m "v{VERSION}"
git push origin v{VERSION}
gh release create v{VERSION} --verify-tag --title "v{VERSION}" --notes-file {NOTES_FILE}
```

**If the release ALREADY exists**, only update its notes:

```
gh release edit v{VERSION} --notes-file {NOTES_FILE}
```

- Print the release URL when done.

---

Adapted from [`create-obsidian-release`](https://github.com/DiscourseGraphs/discourse-graph/tree/main/.agents/skills/create-obsidian-release) in the Discourse Graphs monorepo (Apache-2.0). Changed for this repository.
