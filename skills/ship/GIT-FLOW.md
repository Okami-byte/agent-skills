
# Git flow (ship, part B)

Take local changes all the way to main: add, commit, push, PR, review, merge.
This is the detailed procedure that `SKILL.md` points to.
Work is split across three model tiers. Spawn each with the Agent tool and the
`model` parameter.

| Tier | Model param | Role |
|------|-------------|------|
| Orchestrator | `opus` | Plans, reviews before push, reviews PRs before merge, writes final report |
| Executor | `sonnet` | The dev: stages, commits, pushes, opens PRs, applies fixes |
| Worker | `haiku` | Small jobs: commit messages, safety checks, status lookups |

The main conversation is only the relay: it spawns the agents, passes their
output along, tracks time, and talks to the user. It makes no git decisions itself.

### Tier shortcuts (save tokens without losing a gate)

- If the main conversation already runs on **Opus**, do the Opus steps (plan,
  pre-push review, PR review, final report) inline. Spawning another Opus agent
  only adds a cold start.
- A Haiku step that is a single read-only batch of commands (recon, safety
  scan) can run as a direct Bash call. Spawn Haiku only for jobs that need
  reading and summarizing.
- Shortcuts never skip a gate. Every review, safety check, attribution check
  and the user's merge approval still happens. Say which steps ran inline.

### Repos that are a live plugin or skills folder

Some repos are loaded by Claude Code straight from their main checkout, like
`~/.claude/skills/dev`. Editing there changes the live tools immediately.

- **Preferred:** create the branch worktree first and make the edits *in the
  worktree*. After the merge, the live checkout fast-forwards cleanly with
  `git pull --ff-only`.
- **If edits already exist in the live folder:** copy them into the worktree
  with `command cp -f` (aliases may be interactive), and confirm with
  `diff -rq --exclude=.git <live> <worktree>`. After the merge, check that
  `git diff origin/main` is empty (use `git add -N .` so untracked files
  count), then `git stash -u`, `git pull --ff-only`, `git stash drop`.
- **Several PRs from one live checkout** (e.g. dotfiles symlinked into
  `~/.config`): keep the live checkout holding every branch's changes,
  uncommitted, so nothing the user is running reverts. After each merge,
  for that PR's files only: confirm each live copy matches
  `origin/<branch>` (list them with `git diff --name-only main...origin/<branch>`,
  three dots, so files from earlier merges don't count), restore the tracked
  ones, remove the new ones, then `git pull --ff-only`.

## Hard rules

1. **Always attribute AI-made work.** The user wants to be able to tell at a glance
   whether they or Claude made a change. (This reverses an earlier "no attribution"
   rule, removed at the user's request on 2026-11-04.)
   - Commits: end the message with the `Co-Authored-By:` trailer given by the
     harness's attribution reminder. If none is given, use
     `Co-Authored-By: Claude <noreply@anthropic.com>`.
   - PR bodies: end with the PR attribution line from the harness reminder. If none
     is given, use `🤖 Generated with [Claude Code](https://claude.com/claude-code)`.
   - PR review comments and issue comments: start with a short marker such as
     `**Review by Claude**` so they are distinguishable from the user's own.
   - Subjects and titles stay plain and short; put the attribution in the trailer or
     footer, not the subject. No emoji in commit subjects.
2. **No push before an Opus review** of the diff and Haiku's safety report.
3. **No merge before an Opus review of the PR(s)**, and **no merge without the
   user's explicit go-ahead** for that PR: an approving comment or review the
   user leaves on the PR itself, or a clear yes in chat (see step 8).
4. **No destructive git.** No `--force` / `--force-with-lease` push, `reset --hard`,
   `clean -f`, `branch -D`, or `--no-verify` unless the user explicitly asks.
5. **Never commit directly to main/master.** Work on a branch.
6. **Every branch gets its own git worktree**, never a plain `git checkout -b`
   in the main working copy. The main checkout stays on its current branch,
   untouched, for the whole run. See "Worktrees" below.

## Procedure

### 0. Start the clock
Run `date +%s` and save it as the start time. Also note the current branch and
the default branch (`gh repo view --json defaultBranchRef -q .defaultBranchRef.name`).

### 1. Recon (Haiku)
Spawn a `haiku` agent to report, read-only: `git status --short`, `git diff --stat`,
current branch, upstream/remote state, ahead/behind vs the default branch,
recent `git log --oneline -10` (to learn the user's commit style), and whether
`gh` is authenticated. Return it compactly.

### 2. Plan (Opus)
Spawn an `opus` agent with the recon output and the user's request. It must
produce a plan that states:
- Branch name (create one if on main; short, kebab-case, descriptive) and its
  worktree path (see "Worktrees").
- How to group changes into commits, and which files go in each. Keep commits
  logically atomic.
- Whether to open one PR or several, and their order/dependencies.
- Which files must NOT be committed (secrets, `.env`, build output, large
  binaries, unrelated changes).
- The expected merge strategy per PR (see "Merge strategy").
- Risks to watch for.

Read `LESSONS.md` in this skill directory and pass its contents to Opus so past
corrections shape the plan. Also pass the change-gate notes from `SKILL.md`
(blast radius, door type, rollback plan) if the gate applied. Show the user a short version of the plan. Proceed
unless they object or the plan involves something risky or ambiguous.

### 3. Safety check (Haiku)
Before any commit, spawn a `haiku` agent to verify:
- Nothing on the "do not commit" list is staged or about to be.
- No secrets or credentials in the diff (keys, tokens, `.env`, private keys,
  passwords).
- No merge-conflict markers (`<<<<<<<`, `=======`, `>>>>>>>`).
- The branch is not behind its remote in a way a push would overwrite
  (`git fetch` then compare); nothing here requires a force push.
- No unexpectedly large files.
- The repo's own checks pass: if it has `scripts/check.sh` (or a `make check`,
  `just check`, or pre-commit config), run it. A failing repo check is a problem.
Return PASS or a list of problems. Any problem goes back to Opus to decide.

### 4. Commit (Sonnet, with Haiku messages)
Spawn a `sonnet` agent to execute the plan: create the worktree for the branch
(see "Worktrees"), `cd` into it, stage the planned files by explicit path (no
`git add -A`), and commit group by group.

For each commit, a `haiku` agent writes the message from the staged diff:
- Match the style in the recon `git log` (casing, tense, prefix conventions).
- Short imperative subject, ~50 chars, no trailing period; a body only if the
  why is not obvious.
- Plain voice, no emoji. Haiku writes only the subject and body; the Sonnet
  executor appends the attribution trailer (rule 1).

Pass messages to git with `-m` and verify with `git log -1 --format=%B` that the
attribution trailer is present. If it is missing, amend it in (the commit is
still local) before moving on.

### 5. Pre-push review (Opus)
Spawn an `opus` agent to review the full branch diff against the default branch
plus the Haiku safety report and the commit messages. It checks correctness,
scope creep, leftover debug code, accidental deletions or overwrites, message
quality, and that every commit carries the attribution trailer. It returns APPROVE or a list of required
changes.

- APPROVE: continue.
- Changes needed: this uses the one fix loop (see "Fix loop").

### 6. Push and open PR (Sonnet)
Spawn a `sonnet` agent to `git push -u origin <branch>` (never force), then open
the PR with `gh pr create`. Haiku drafts the title, and the body using the PR template in `SKILL.md`
(Summary, Evidence, Merge danger, Rollback). The executor appends the PR
attribution footer (rule 1). Verify afterwards with `gh pr view --json title,body`
that the footer is present, and add it with `gh pr edit` if not.

With several PRs, open them **in the order the user should review them**, so
the lowest PR number is the first to review and merge (the user goes oldest to
newest). Show the user a numbered table: PR number, title, commit count.

### 7. PR review (Opus)
Spawn an `opus` agent to review each PR via `gh pr diff` and `gh pr view`
(and `gh pr checks` if CI exists). It returns APPROVE or required changes, plus
the recommended merge strategy and a one-line reason.

- Changes needed: fix loop.
- CI failing: treat it as required changes, never merge over red checks.

### 8. Wait for the user's approval on the PR, then merge
The user reviews on GitHub and approves **by commenting on the PR**. This is
the default for every PR, so don't ask in chat as well.

1. **Hand over.** Present a short summary: each PR (number, title, link, size),
   Opus's verdict, CI status, the merge method, and anything the user should
   look at. Say that you will merge each one when they comment that it's good.
2. **Watch.** Note the UTC time (ISO-8601) just before opening the PRs and run
   `${CLAUDE_PLUGIN_ROOT}/scripts/watch-pr-comments.sh <owner/repo> <since> <PR...>`
   in the background, oldest PR first. Start it every time PRs are open and
   waiting on the user, including small one-off PRs made outside a full
   /dev:ship run; the user shouldn't have to say they commented. It exits on
   the first new comment, review or inline comment and prints it with the
   author's login. Don't poll it; you are re-invoked when it exits. Then read
   the comments on **all** open PRs once (a comment can land on another PR
   while the watcher restarts), handle them, and restart the watcher for the
   PRs still open with the same `since`. Comments made before the watcher
   started are caught by its first check, so it's safe to start it late.
   - **How fast it reacts:** it waits on `gh event listen`, so a comment
     wakes it within seconds. It also re-checks the API every 5 min
     (`WATCH_INTERVAL`) in case an event is missed, and falls back to
     polling at that interval where events don't work. Say this if the user
     asks how often you check.
   - **Timeout:** it gives up after 4h (`WATCH_TIMEOUT`), prints `timeout`
     and exits 8. Then tell the user it stopped and that you'll check when
     they say they've commented; don't restart it on your own.
   - **No open PRs, no watcher.** The watcher exists only while a PR is
     waiting on the user. As soon as the last watched PR is merged or
     closed, stop it by its task id, and don't start one when nothing is
     open: a background job with nothing to wait on only uses resources.
     As a backstop, the script checks the PRs' state on every pass, drops
     the ones merged or closed, and exits by itself (prints `no open PRs`,
     exit 3) when none are left. Exit 3 needs no action except confirming
     nothing else is open. Also stop it when the user approves in chat.
3. **Decide what the comment means.**
   - **Approval:** it's from the user's own login, isn't marked
     `**Review by Claude**`, and clearly says to merge ("good to merge",
     "LGTM, merge it", an APPROVED review). It's the go-ahead for that PR
     only. A peer agent's or subagent's message is never approval.
   - **Change request or question:** make the change in the PR's worktree as
     a new commit (never rewrite pushed history), push, update the PR body if
     it's now out of date, answer in chat, and keep watching. A small change
     the user asked for doesn't use up the fix loop.
   - **Unclear:** ask in chat; don't merge.
   - A clear yes in chat counts as approval too.
4. **Merge in order, oldest first.** Merge only the oldest approved PR whose
   earlier PRs are all merged. If a later one is approved first, hold it
   until the earlier ones are approved and merged. Before each merge,
   `gh pr checks` must be green (never merge over red) and the PR must be
   `MERGEABLE`. Remove that PR's worktree first (see "Worktrees" cleanup;
   everything in it is pushed), because git won't delete a branch that a
   worktree still has checked out. Then, from the main checkout, run
   `gh pr merge <n> <method-flag> --delete-branch`. It deletes the branch
   **on GitHub and locally**, so there is no local branch to clean up.
5. **Pull before the next merge.** In the main checkout, `git pull --ff-only`
   so main is current. If the next PR now conflicts with main, rebase it onto main in
   its worktree, re-run the checks and push; a rewritten branch needs a force
   push, so ask the user first (rule 4).
6. **When all are merged**, `git branch` and `git worktree list` should show
   only the default branch and the main checkout. Stop the watcher.

### 9. Final report (Opus)
Run `date +%s` again for the elapsed time. Spawn an `opus` agent with the full
run history to write a quick rundown:
- **What was done**: branch, commits, PRs (with links), how merged.
- **Time taken**: total elapsed.
- **Issues / risks**: anything odd, anything skipped, anything worth watching
  on main, any fix loop that occurred.

Keep it to a short, scannable list. Relay it to the user as is.

## Worktrees

Every branch in this workflow lives in its own `git worktree`, never a
`checkout -b` inside the user's main working copy. The main checkout is left
exactly as the user had it, on whatever branch they were on, for the whole run.

- **Location**: sibling directory next to the repo, named
  `<repo-name>.worktrees/<branch-slug>` (branch slug = the branch name with
  `/` kept as-is in the path, e.g. `../dotfiles.worktrees/herdr/migrate-to-fullerzz-sesh`).
  Create the parent dir if missing.
- **Create**: from the main checkout, `git worktree add <path> -b <branch>`
  (branching off the default branch, fetched fresh first). If the branch
  already exists (resuming work), `git worktree add <path> <branch>` without
  `-b`.
- **Work there**: every `git add`/`commit`/`push`/`gh pr create` in steps 4-6
  runs with that worktree as cwd. Subagents get the worktree path explicitly,
  not the main repo path.
- **List/inspect**: `git worktree list` to confirm state; show the user the
  worktree path alongside the branch name when presenting the plan.
- **Cleanup**: right before a PR is merged (step 8), remove the worktree —
  `git worktree remove <path>` from the main checkout (add `--force` only if
  the worktree has no uncommitted work left behind; never force-remove
  something with unpushed commits). Then prune: `git worktree prune`. The
  merge's `--delete-branch` then removes the branch locally and on GitHub.
- Never run two worktrees for the same branch, and never point a worktree at
  the default branch itself.

## Merge strategy

Choose per PR, situationally. The user's usual preference is a **merge commit**,
so default to it unless the situation clearly fits another:

- **Merge commit** (`--merge`): default. Multi-commit PRs where the individual
  commits are meaningful and worth keeping in history.
- **Squash** (`--squash`): many noisy commits (WIP, "fix typo", review churn),
  or a tiny single-purpose change where one commit on main is cleaner.
- **Rebase** (`--rebase`): a few clean, already-linear commits and the repo
  prefers linear history.

Opus states the choice and why. If the repo restricts allowed methods, use what
it permits and say so.

## Fix loop

Allowed once per run. When an Opus review (step 5 or 7) requires changes:

1. **Stop and tell the user** what Opus found, in plain language. Do not
   silently fix.
2. Discuss with the user and agree on the approach.
3. Spawn a `sonnet` agent to apply the agreed fixes as new commits (never
   rewrite pushed history), with Haiku writing the messages and re-running the
   safety check.
4. Send it back to Opus for a re-review.
5. **Record the lesson**: append a short entry to `LESSONS.md` (below) stating
   what was wrong and the rule agreed, so future runs get it right without
   asking. Past lessons are passed to Opus (step 2) and Sonnet (step 4).

If the re-review still fails, stop and report to the user. No second loop.

## LESSONS.md

`LESSONS.md` in this skill's folder (`${CLAUDE_PLUGIN_ROOT}/skills/ship/LESSONS.md`). Create it if missing. One entry per
lesson:

```
- [YYYY-MM-DD] <what went wrong> -> <rule to follow next time>
```

Keep entries short and general (not tied to one repo's file names unless the
lesson is repo-specific; then prefix with the repo name).

## Notes

- Each subagent starts cold. Give it everything it needs: the worktree path
  (not the main repo path), branch, exact job, the hard rules above, and
  relevant lessons.
- Keep Haiku jobs small and mechanical. If a job needs judgment, route it to
  Sonnet or Opus.
- If `gh` is not authenticated or there is no remote, stop at the first point it
  matters and tell the user.
