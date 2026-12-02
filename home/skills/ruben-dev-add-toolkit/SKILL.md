---
name: ruben-dev-add-toolkit
description: Add, change or remove ruben-dev-toolkit, an optional set of working rules, UX principles and ticket skills. Use only when the user explicitly invokes it.
disable-model-invocation: true
---

# Add ruben-dev-toolkit

Optional. Change nothing until the user says yes. Ask one question at a time.

`<home>` below is the user's home folder as a full path with forward slashes, such as
`C:/Users/you` or `/home/you`. The clone must live at `<home>/ruben-dev-toolkit`, because the
self-update hook looks there.

## 1. Ask

> **Do you want ruben-dev-toolkit?**
> It adds working rules and UX principles for Claude, plus skills to plan, triage, build, review
> and test tickets in Jira, GitHub Issues, Azure Boards or Snug Planner. It updates itself, and you
> can add or remove it later.
> https://github.com/RubenHeeren/ruben-dev-toolkit

On no, stop. When the toolkit is already installed, ask instead whether to change the rules or
remove the toolkit.

## 2. Clone

- Folder missing: `git clone https://github.com/RubenHeeren/ruben-dev-toolkit "<home>/ruben-dev-toolkit"`.
- Folder exists: check that its `origin` is that repo. If so, run `git pull --ff-only` in it. If
  the origin differs or the pull fails, show why and stop. Never reset or delete the folder.

## 3. Choose the rules

Ask which rules to load: working rules, UX principles, or both (recommended). Then write
`<home>/.claude/rules/ruben-dev-toolkit.md` with one line per choice:

```
@<home>/ruben-dev-toolkit/rules/working-rules.md
@<home>/ruben-dev-toolkit/rules/ux-principles.md
```

Create the `rules` folder when it is missing. Touch no other file in it. When another rule file
there covers the same ground, name it and let the user decide.

## 4. Install the skills

```
claude plugin marketplace add "<home>/ruben-dev-toolkit"
claude plugin install ruben-dev-toolkit@ruben-dev-toolkit
```

A local folder loads in place, so a pull updates the skills too. When `claude` is not found, give
the user these lines to type in a Claude Code terminal: `/plugin marketplace add
<home>/ruben-dev-toolkit`, then `/plugin install ruben-dev-toolkit@ruben-dev-toolkit`. The rules
work without this step.

## 5. Done

Say what was added, and tell the user to restart Claude Code. Then they run
`/ruben-dev-setup` once in each repo where they want the ticket skills.

## Remove

1. Delete `<home>/.claude/rules/ruben-dev-toolkit.md`.
2. Run `claude plugin uninstall ruben-dev-toolkit@ruben-dev-toolkit`, then
   `claude plugin marketplace remove ruben-dev-toolkit`.
3. Run `git status --short` and `git log --branches --not --remotes --oneline` in the clone. Show
   any local work that would be lost. Delete the folder only after the user says yes to that.
