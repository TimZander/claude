# craft-pr

Writes a pull request title and description for the current branch, compared to a base branch (default `main`). It can also push the branch and open the PR on GitHub or Azure DevOps.

## Usage

```
/craft-pr                      # title and description, copied to the clipboard
/craft-pr --base develop       # compare against another branch
/craft-pr --create             # also push and open the PR
/craft-pr --create --draft     # open it as a draft
```

With `--create`, `scripts/create-pr.sh` does the push and the PR. It refuses to push `main`/`master`, checks that the base exists on `origin`, and asks before going ahead with uncommitted changes, which are not pushed. Where `gh`'s GraphQL API is refused but its REST API works, as in a Claude Code cloud session, it finds and opens the PR with `gh api` instead of `gh pr`; images can't be uploaded that way, so it lists them all for you to attach.

## Screenshots and reference images

When a change is visible to users, the description gets a **Screenshots** section with before and after images of each changed screen. When reference images (mockups, design exports) were used to build it, a **Reference Images** section lists each one, what it guided, and whether the product owner approved it: Approved, Not approved or Not confirmed. craft-pr uses the images already in the conversation or on the branch, asks for the rest, and asks about each approval. Only your answer counts as one.

How each image appears:

- **A file**, committed or not: with `--create` on GitHub, uploaded by `gh` 2.103.0 or later. Otherwise the description says `Attach: <label>` in its place, and craft-pr lists the files for you to drop in. A Before image is taken from where the branch started, so it is the old one even when the branch edited it in place or deleted it.
- **A URL:** linked. Only images already on github.com are embedded, since those are known to load. A login, and anything after `?`, `;` or `#`, is removed because it can carry an access token.

craft-pr checks each image for secrets and personal data, and asks you about the ones it cannot open. It never commits images to the branch.

## Images in the branch's commits

A push publishes every image in the branch's commits, including versions that a later commit replaced or deleted. So craft-pr lists them all (`scripts/branch-images.sh`) and looks at each one, with or without `--create`. If one shows something sensitive, it stops. `create-pr.sh` enforces this: when there are such images, or they cannot be listed, it refuses to push (exit 5) without `--images-checked`.

## Attribution

Every description ends with a line saying the PR was created with the craft-pr skill, linking here. That is the only attribution craft-pr adds.

## Spec-driven (SDD) branches

A repository is spec-driven when its **base branch** has `openspec/` and `.claude/sdd-workflow.md`, and its `CLAUDE.md` has no sdd opt-out line. A branch cannot change this by adding or removing those files itself. In such a repository, `scripts/sdd-pr.sh` checks the branch's **committed** content, which is what a push sends. It reads files straight from `HEAD` and checks nothing out:

- **A change branch** (it carries an OpenSpec change) gets a **Spec change** section in its description. The section lists the requirements the change adds, modifies, removes and renames, and any ADRs it adds. Test Cases start with the change's scenarios. After the description come four reminders, which never block:
  - Run `/sdd:conformance-review`, which is the code review here.
  - `/sdd:spec-review` should have run before any code was written.
  - A high-risk change needs `/deep-review` (its sdd mode; a security review where deep-review isn't installed) and an attack test.
  - Archive the change after merge, with `/sdd:archive-pr`.
- **An archive-only branch** is sent to `/sdd:archive-pr`, which checks that the archive is mechanical and merges it. craft-pr writes nothing for it.
- **Broken rules block `--create`**, with no override (`create-pr.sh` exits 3). The rules:
  - an archive that is not a plain move;
  - an archive inside a change PR;
  - an archive alongside other work;
  - an edit to, or deletion of, an already-archived change;
  - `openspec/specs/` edited by hand.

  Without `--create`, the description is still written, under a warning.
- **A change without its proposal.md or spec delta yet** gets a normal description, with a one-line note saying why. So does a branch whose OpenSpec file names have spaces, quotes or other special characters. A branch that deletes a change without archiving it says so in Changes.
- **A branch that touches OpenSpec files but no active change** (say, only files directly in `openspec/changes/`) gets a Spec change section that says so, with no requirement lists.
- **Unticked tasks** that give no reason (` - not done: <reason>` after the task text, with a space before the dash) make `--create` ask before going ahead (`create-pr.sh` exits 4; `--accept-open-tasks` proceeds).

If the check itself cannot run (`sdd-pr.sh` is missing, the base cannot be fetched, or the script fails before it finds a broken rule), it warns and the PR is created as before.

`scripts/sdd-mode.sh` is a copy of deep-review's, so both plugins agree on what an SDD branch is. `scripts/test_sdd-pr.sh` fails when the copy drifts, or when its opt-out line no longer matches `plugins/sdd/scripts/optout-line.txt`. It also fails when either reference file is missing, so this plugin's tests need deep-review's `sdd-mode.sh` on the same branch; outside this repository, set `SDD_PR_ALLOW_NO_PEERS=1` to skip those two checks.

## Tests

```
bash plugins/craft-pr/scripts/test_create-pr.sh
bash plugins/craft-pr/scripts/test_image-ref.sh
bash plugins/craft-pr/scripts/test_branch-images.sh
bash plugins/craft-pr/scripts/test_sdd-pr.sh
```

The suites run offline against local repositories, with `gh` and `az` stubbed. CI (`.github/workflows/test-craft-pr-scripts.yml`) runs them on Linux and macOS (bash 3.2). On Windows (Git Bash) it runs only the two image suites, because paths work differently there; the others are too slow.
