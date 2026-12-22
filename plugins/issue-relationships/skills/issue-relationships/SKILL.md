---
name: issue-relationships
description: Read, add or remove GitHub issue relationships (Blocked by / Blocking) with gh api graphql. Use when linking issues as dependencies, checking what blocks an issue, or recording the order of a set of issues.
---

# GitHub issue relationships

GitHub's "Relationships" feature (Blocked by / Blocking) can be managed via `gh api graphql`.

## Get issue node IDs

Single issue:
```bash
gh api graphql -f query='
query {
  repository(owner: "<OWNER>", name: "<REPO>") {
    issue(number: 123) { id number title }
  }
}'
```

Multiple issues (use aliases — `issues` doesn't support a `numbers` filter):
```bash
gh api graphql -f query='
query {
  repository(owner: "<OWNER>", name: "<REPO>") {
    a: issue(number: 445) { id number title }
    b: issue(number: 446) { id number title }
    c: issue(number: 447) { id number title }
  }
}'
```

## Create "blocked by" relationships

**Schema:** `addBlockedBy(input: { issueId: BLOCKED_ISSUE, blockingIssueId: BLOCKING_ISSUE })`

- `issueId` = the issue that IS blocked (the dependent)
- `blockingIssueId` = the issue that BLOCKS it (the dependency)

Single relationship (e.g., #446 is blocked by #445):
```bash
gh api graphql -f query='
mutation {
  addBlockedBy(input: {
    issueId: "<NODE_ID_OF_446>"
    blockingIssueId: "<NODE_ID_OF_445>"
  }) {
    issue { number title }
  }
}'
```

Batch — multiple relationships in one mutation (use aliases):
```bash
gh api graphql -f query='
mutation {
  a: addBlockedBy(input: { issueId: "<ID_446>", blockingIssueId: "<ID_445>" }) { issue { number } }
  b: addBlockedBy(input: { issueId: "<ID_447>", blockingIssueId: "<ID_445>" }) { issue { number } }
}'
```

## Remove relationships

```bash
gh api graphql -f query='
mutation {
  removeBlockedBy(input: {
    issueId: "<NODE_ID_OF_BLOCKED_ISSUE>"
    blockingIssueId: "<NODE_ID_OF_BLOCKING_ISSUE>"
  }) {
    issue { number }
  }
}'
```

## Query existing relationships

```bash
gh api graphql -f query='
query {
  repository(owner: "<OWNER>", name: "<REPO>") {
    issue(number: 447) {
      number
      title
      blockedBy(first: 10) { nodes { number title } }
      blocking(first: 10) { nodes { number title } }
    }
  }
}'
```

Batch — verify relationships across multiple issues:
```bash
gh api graphql -f query='
query {
  repository(owner: "<OWNER>", name: "<REPO>") {
    a: issue(number: 446) { number blockedBy(first: 5) { nodes { number title } } }
    b: issue(number: 447) { number blockedBy(first: 5) { nodes { number title } } }
    c: issue(number: 448) { number blockedBy(first: 5) { nodes { number title } } }
  }
}'
```

## Gotchas

- `issues(numbers: [...])` does **not** exist in the GraphQL schema — use aliases (`a: issue(number: N)`) to batch
- `addBlockedBy` is **not idempotent** — calling it twice for the same pair will error
- Node IDs are opaque strings (e.g., `I_kwDOQOqPc871pGVo`) — always fetch them fresh
