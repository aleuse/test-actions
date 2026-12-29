# Automated CI fixer

An automated agent that proposes a fix when a scheduled workflow goes red. It only ever opens a **draft pull request**; a human reviews and merges it. In this sandbox the agent step is synthetic.

## Flow

1. A watched scheduled/manual workflow finishes red (`synthetic-nightly.yml` here).
2. `ci-fixer-trigger.yml` (`workflow_run`, default branch) finds or opens ONE alert issue (`ci-fixer-alert-issue.sh`) and calls `ci-fixer-dispatch.sh`.
3. The dispatcher decides whether to start `ci-fixer.yml` with `gh workflow run` (issues created with `GITHUB_TOKEN` do not trigger workflows, so an `issues` trigger would never fire).
4. `ci-fixer.yml`, job `fix` (read-only): checks out the failed commit, keeps a bounded failed log (last 60 kB), runs the agent, uploads a patch.
5. Job `publish` (only job with write access): applies the patch on a clean checkout, runs `ci-fixer-path-guard.sh` on the real diff, pushes `claude/ci-fix-<issue>` and runs `ci-fixer-open-pr.sh`, which opens the draft PR (labels `ci-fixer`, `group`, `ci:run`; body has `Closes #<issue>` and a human-review warning). Scripts always come from the default branch, never from the failed commit.

## Controls

- Path guard: the diff may not touch `.github/`, `migrations/`, `db/migrate`, `.env*`, `*.pem`, `*.key`, any path containing `secrets` or `credentials`, `CLAUDE.md`, `AGENTS.md`, `.claude/`, nor use `..` or absolute paths (case-insensitive).
- At most 2 attempts per issue (`ci-fixer-attempt-1/2` labels, set before dispatching).
- No dispatch when: the failed run's branch starts with `claude/` or `agent/` (loop guard), an open fixer PR already closes the issue, or a fixer run is in progress.
- Concurrency 1 (`ci-fixer`, no cancel); `permissions: {}` at workflow level; agent job read-only; every action pinned by SHA.
- Draft PR only. No merge, no deploy, no `workflows` permission.
- A kill switch is advisable in the product (a repo variable read by the trigger).

## Tested in the sandbox

- Unit tests with a fake `gh` for all four scripts (`.github/scripts/ci-fixer-*.test.sh`, run by `ci-fixer-tests.yml`).
- `actionlint` on the workflows.
- End to end: red synthetic run, alert issue, dispatch, draft PR with 3 labels; a second red run opens no second PR (dedupe); a forbidden path stops the publish job before any push.
- Ruleset: with a ruleset requiring one approval and merge commits, `gh pr merge` on the draft fixer PR is rejected for `GITHUB_TOKEN`.

## Only testable in the product

- The real agent step (`anthropics/claude-code-action`, marked `# PRODUCT: replace with the Claude step`) and its credential.
- The GitHub App token (`vars.FIXER_APP_ID`, `secrets.FIXER_APP_PRIVATE_KEY`): with `GITHUB_TOKEN` a PR does not trigger CI; with the App it does.
- Real schedules, private-repo permissions, required checks and rulesets of the real repository.

## Repository controls to enable in the product

- Ruleset on the default branch: pull request required with at least one human approval, merge commits only, the fixer App NOT in the bypass list, and no permission for the App to approve.
- A required check that fails when a PR's diff touches the path-guard paths (the guard script can be reused on `git diff --name-only` of the PR), so a human cannot merge such a change by accident.
- The App gets only `contents`, `pull-requests`, `issues` write and no `workflows` permission.
- Repo variable for the App id and secret for its key; the agent credential is available to the `fix` job only.
