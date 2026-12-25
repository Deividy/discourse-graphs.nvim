---
name: dg-create-engineering-ticket
description: Draft concise engineering tickets for discourse-graphs.nvim as GitHub issues with the canonical Discourse Graphs template, a readiness statement, and existing labels. Use when the user asks to create or draft an engineering ticket or issue for this repository; do not use for user feedback sent with `:DG send-feedback`.
---

# DG Create Engineering Ticket

Create an engineering ticket that another engineer can understand and implement without rediscovering its intent or scope. Tickets are GitHub issues of this repository.

Use `$dg-engineering-writing-style` when available. It is in the repository's `./.agents/skills` folder.

## Canonical template

Use this exact template as the drafting checklist:

```markdown
## Problem

- What accepted user, developer, or project need does this address?
- Why does it need to be solved now?

## Solution

- What is the smallest change that solves the problem?

## Done When

- Describe how success is verified (behavioral or technical).
- Remember: Make only the smallest change needed to solve the problem.
- Remember: **Stay within the defined scope, or communicate any scope increase**

## Out of Scope

- (Optional) What adjacent cases, abstractions, or future work are explicitly not included?
- Link follow-up tickets where applicable

## Notes

- Additional Context, Blockers, dependencies, or follow-up actions.
```

Every bullet above is placeholder guidance. Replace or remove every placeholder before presenting a draft or creating a ticket. Keep all five headings, leaving `Out of Scope` or `Notes` empty when nothing useful applies. Use 1–3 short bullets per section unless the ticket is genuinely complex.

## Obsidian behavior

This plugin keeps the names, flows, and database format of the Obsidian plugin, so a ticket about behavior says what upstream does.

- Name the upstream file and function in `Notes`. Use `$dg-obsidian-parity-check` to find them.
- If upstream has the same problem, say so. Fix it here without waiting for upstream when it loses data or leaks a secret or personal setting.
- Make `Done When` checkable: a test case, a command and its result, or the bytes of a file in the workspace.

## Agent provenance and human review

- In `Notes`, record `Created by Claude`, `Created by Codex`, or `Created by LLM` for any other agent or when its identity cannot be determined. Do not infer agent identity from the GitHub account, ticket topic, or skill name.
- In `Notes`, record `Created with: dg-create-engineering-ticket` and any other creation skills actually used. Skill attribution is provenance, not evidence that the ticket meets the standards.
- In `Notes`, record the readiness:
  - `Readiness: ready` when the problem and fix are agreed and implementation needs no further product or solution decisions.
  - `Readiness: needs a decision` followed by the open question when decisions remain.
- The human who asked for the ticket checks intent, scope and exclusions, verifiable acceptance criteria, and the template. A request to create a ticket is not approval of its generated contents, and a created ticket does not authorize implementation.

## Labels

- Inspect the existing labels with `gh label list` and apply every clearly relevant one.
- Never create a label or guess an uncertain label. Missing or uncertain labels do not block creation.

## Create or draft

Draft in the conversation without changing GitHub when the user asks for a draft, review, or rewrite, or when it is unclear which they want. Create the issue only when the user explicitly asks to create it.

Before creation, search for a duplicate:

```sh
gh issue list --state all --search "<words from the title>"
```

Then create the issue once, with the body in a temporary file outside the repository:

```sh
gh issue create --title "<title>" --body-file <file> --label <existing label>
```

If the result is ambiguous, search for the issue before retrying so a transient failure does not create a duplicate.

- Do not put workspace content, passwords, tokens, keys, or backend addresses in an issue.
- Do not open issues in the Discourse Graphs repositories as part of this skill.

Read the created issue back with `gh issue view <number>` and verify its body and labels. Return the issue number, title, readiness, and link, and say that human review is pending. Do not restate the full description unless the user asks.

---

Adapted from [`dg-create-engineering-ticket`](https://github.com/DiscourseGraphs/discourse-graph/tree/main/.agents/skills/dg-create-engineering-ticket) in the Discourse Graphs monorepo (Apache-2.0). Changed for this repository.
