---
name: t3-push
description: Commit and push every change so I can pull and test it on my laptop. Use when I say "t3 push", or when I test the app on another machine than the one you work on.
---

# T3 push

You work on the workstation; I run and test the app on my laptop. I only
see a change once it is **pushed**, so every change you hand back is
committed and on the remote, without me asking.

## Once, at the start: pick the branch

- In a worktree or on a feature branch: use that branch.
- On the default branch (`main` or `master`): create `t3/<short-topic>`
  from it and switch to it. The default branch changes only when I merge.

## After every change

A change is each request of mine that touches files, however small.

1. Run the repo's fast checks (typecheck, lint) from its `package.json`
   scripts, if it has them. Fix what fails before committing.
2. Commit only the files of this change, with a message in the style of
   `git log --oneline -5`.
3. Push: `git push -u origin HEAD` the first time, `git push` after. If
   the push is rejected because the remote moved, `git pull --rebase`,
   then push again.
4. Done when `git status -sb` shows a clean tree and nothing `ahead`.
5. End your reply with the pull command and what to test:

   ```
   Pushed <short-sha> to <branch>
   git fetch && git switch <branch> && git pull --ff-only
   ```

   Then say what I need to do after pulling:
   - `package.json` or the lockfile changed: install dependencies first.
   - Main process or preload changed: restart the app.
   - Only renderer code changed: a reload is enough.

Fix mistakes with new commits. Pushed history stays as it is, so my
`--ff-only` pull keeps working.
