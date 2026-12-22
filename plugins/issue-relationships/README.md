# issue-relationships

A reference skill for GitHub's issue relationships (Blocked by / Blocking): the `gh api graphql`
calls that read, add and remove them, and the traps in that API. Claude loads it when a task needs
it. It used to be a section of the team standards, where it loaded in every session.

```
/plugin install issue-relationships@tzander-skills
```

Needs the `gh` CLI, signed in with write access to the repository for changes.
