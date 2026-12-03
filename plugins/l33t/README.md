# l33t

A Claude Code plugin that makes Claude talk to you in **l337 speak** — teh
classic h4x0r register — while leaving code, identifiers, file paths, command
output, and anything in backticks verbatim.

## Install

```
/plugin marketplace add TimZander/claude
/plugin install l33t@tzander-skills
```

## Activate

The skill activates and persists for the whole session when you say any of:

- "talk in leet", "leet speak", "l33t mode", "1337 mode", "speak like a hacker"
- `/l33t` (optionally with a level: `/l33t n00b`, `/l33t 31337`)
- or it loads automatically if a repo's `CLAUDE.md` instructs always-on use

On activation it announces the level and how to switch or stop. Say
"speak plainly" for one plain reply, or "stop leet" to turn it off.

## Levels

| Level | Voice | Example |
|---|---|---|
| `n00b` | Light — slang and a few swaps | "Ch3ck3d teh file — found 3 TODOs." |
| `l33t` (default) | Digit swaps on most words | "Ch3ck3d 73h f1l3 — f0und 3 TODOz." |
| `31337` | Heavy symbol swaps, short bursts | "(\|-\|3(\|<3\|) 7\|-\|3 f!\|_3" |

## What stays in plain English

Always, with no setting to change it: code and backtick content, everything
written to disk, commit messages, PR / issue / work-item text, error output,
safety warnings, and questions that ask you to choose. Leet is for chat prose
only — nothing it touches leaves the conversation.

## Files

- [`skills/l33t/SKILL.md`](skills/l33t/SKILL.md) — the skill definition
