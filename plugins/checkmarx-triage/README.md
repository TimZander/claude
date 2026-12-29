# checkmarx-triage

Compares the Checkmarx findings on an Azure DevOps pull request with your team's security ledger. It says which findings already have a row and what that row decided, and drafts a row for each of the others. A person still decides whether a finding is fixed, and when, or accepted.

## Usage

```
/plugin install checkmarx-triage@tzander-skills
/checkmarx-triage:checkmarx-triage 1234
/checkmarx-triage:checkmarx-triage https://dev.azure.com/contoso/Contoso%20Development/_git/ContosoCore/pullrequest/1234
```

A number alone is looked up in the repository of the current directory.

The report starts with the state of the scan. A partial, unfinished or missing scan is named as such, so "no findings" isn't read as clean.

## Requirements

- **The Azure DevOps MCP server**, set up in Claude Code under the name `azure-devops`. GitHub pull requests are not supported.
- **The Checkmarx MCP server**, under the name `checkmarx`. With your tenant's name, and your region's host if it isn't the US one:

  ```
  claude mcp add --transport http --scope user --client-id cx-mcp-client checkmarx https://us.ast.checkmarx.net/api/security-mcp/mcp/<tenant>
  claude mcp login checkmarx
  ```

- **A security ledger**: a Markdown page of tables in a git repository that you have cloned. The skill reads its format and rules from the page.
- **Your ledger's location** in `~/.claude/CLAUDE.md`. Without it, the skill asks:

  ```markdown
  ## Checkmarx triage
    - Ledger: clone ~/repos/contoso-planning, branch main, path Ledgers/Security-Ledger.md
  ```

## What is enforced, and what isn't

Six of the Checkmarx server's tools change things; they are listed in the settings example below. The two that change a finding ask for a `user_confirmation`, but that is only text from the caller, so it protects nothing.

| | How | Limits |
|---|---|---|
| The six tools are denied while the skill is active | `disallowed-tools` in the skill | Until the end of the turn; only for a server named `checkmarx` |
| The six tools are blocked for the rest of the conversation | A `PreToolUse` hook in the skill, for any server name | Starts when the skill is invoked; ends with the conversation, `/clear` or `/resume`. Doesn't run if your settings disable hooks |
| Never writing to the ledger, the repository or the pull request | **Instructions only** | Your normal permission settings still apply |
| Leaving the decision to a person, and treating findings and comments as untrusted | **Instructions only** | Read the drafts before you use them |

The hook shows no reason when it blocks a call. It also blocks tools with exactly these names on any other server, such as an issue tracker's `createProject`. To use one, start a new conversation or run `/clear`.

Neither block covers a conversation where the skill hasn't run, or a write tool that Checkmarx adds later. To block the tools everywhere, add them to your own `~/.claude/settings.json`:

```json
{
  "permissions": {
    "deny": [
      "mcp__checkmarx__triggerScan",
      "mcp__checkmarx__createProject",
      "mcp__checkmarx__createApplication",
      "mcp__checkmarx__associateProject",
      "mcp__checkmarx__changeFindingState",
      "mcp__checkmarx__changeFindingSeverity"
    ]
  }
}
```

The skill pre-approves only read tools: seven from Checkmarx and two from Azure DevOps. Reading the ledger uses `git fetch` and `git show`, which may ask you first. The pre-approval ends with the turn, so if the skill has to ask you something, its later calls may ask for permission.

## Limits

- Checkmarx doesn't return the scanned commit, so the skill can only compare times to judge whether a scan covers the latest push. For a closed pull request it can't tell.
- "New" comes from the Checkmarx comment on the pull request. It doesn't prove that the pull request introduced the finding. Without a comment for the scan in use, nothing is marked new. Anyone who can comment can post a lookalike, so the skill uses the comment only for labels and never to leave a finding out.
- Each package finding takes one extra call, so a scan with many of them is slower.
- Checkmarx doesn't say which dependency brings a package in, and never says that it ships.
