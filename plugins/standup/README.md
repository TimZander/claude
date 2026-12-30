# standup

Writes a short summary of your last workday to read aloud in standup. It gathers your commits across every local clone, your pull requests, your work items and your Claude sessions, so work without a commit is covered too.

## Usage

```
/plugin install standup@tzander-skills
/standup:standup                       the last workday; on a Monday, Friday and the weekend
/standup:standup 2026-03-04            one day, such as the last one before a holiday
/standup:standup detailed              a longer version with work item and pull request numbers
```

Below the summary, a **Not for standup** note holds what you shouldn't read aloud, such as a possible leaked secret, and the sources that couldn't be read.

## Requirements

- **Python 3.9 or later and git.** The script needs no packages.
- **Your clones side by side in one folder.** It reads every repository directly under the parent of the current clone.
- Optional, and left out with a note when missing:
  - the GitHub CLI (`gh`), signed in, for GitHub pull requests
  - the Azure DevOps MCP server, under the name `azure-devops`, for pull requests and work items
  - the Claude desktop app, for sessions

If your clones are elsewhere, or you also commit under another name or email than your git settings give, add this to `~/.claude/CLAUDE.md`:

```markdown
## Standup
  - Repos: ~/src
  - Also commits as: jdoe@contoso.com
  - Also commits as: J. Doe
```

## Limits

- It is read-only and never fetches, so commits made on another machine appear only once you have fetched them.
- The last workday is Monday to Friday. It doesn't know holidays: name the day.
- It doesn't see meetings, chat or email. It sees a review you gave only if you did it in a Claude session.
- GitHub pull requests in repositories you haven't cloned next to the others are treated as personal. They are left out of the summary and named in the note below it. A repository counts as cloned when its name matches, whoever owns it, so forks are covered.
- For a day some time ago it can miss work items that someone else has changed since, because Azure DevOps shows only the last change.
- The Azure DevOps server reaches one organization. Clones from another are covered by their commits only.
