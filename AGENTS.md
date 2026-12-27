# Working on Tape Shelf

## Pick up a task

1. Run `git status --short --branch` and `git log -3 --oneline`. Keep other people's edits intact. Check the linked issue and any work already in progress.
2. Read the relevant section of [the engineering guide](DEVELOPMENT.md). Find the owning code and a test that can reproduce the problem. State what the user should see when the fix works.
3. Use [the test matrix](CONTRIBUTING.md#choose-a-check-that-can-fail). On a new Mac, start with `make test`. It uses generated input. For hands-on UI checks, use [Interface Lab](DEVELOPMENT.md#rehearse-in-interface-lab).

## Protect the recording

- Use synthetic media and a temporary catalog. Keep recordings, screenshots, logs, local paths and credentials out of commits. Never assume a cassette's identity, position or remaining content.
- Never quit or restart Tape Shelf during an active or paused take, verification, recovery or export. Avoid starting a second USB client. Use a disposable fixture to test interruption, quit or recovery.
- Leave version changes, publishing, live installations and repository access to explicitly requested release or administration tasks. [Prepare a candidate](RELEASING.md#prepare-a-candidate) with `make prepare-release`. Only `make release` publishes. Never change visibility as part of a build.
- Keep private archives, old tags, credentials and the separate website out of release pushes. Include matching source, licenses and notices for shipped dependencies.

## Hand off the work

- Keep one purpose per change. Review the full diff. Remove incidental formatting and unused helpers. Explain any new dependency or storage format.
- Record what changed, the commands you ran, observed results and the next check. Separate synthetic results, physical observations and untested assumptions. For UI changes compare fresh, matched before-and-after renders.
- Update the relevant guide if behaviour or a test command changed. Put task-specific results in [the PR template](.github/pull_request_template.md) or your handoff. Link evidence and identify anything a human still needs to verify.
