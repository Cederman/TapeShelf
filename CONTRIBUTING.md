# Contributing to Tape Shelf

A good pull request lets someone reproduce the problem and check the fix in a few minutes. For example, “Keep the selected chapter visible when resizing Archive” gives a reviewer a specific action and a result to look for.

## Start small

1. Check [open issues](https://github.com/Cederman/TapeShelf/issues) and [pull requests](https://github.com/Cederman/TapeShelf/pulls) for related work. Discuss new hardware, dependencies, storage formats or changes to recording defaults before building them. A small fix can go straight to a PR.
2. Branch from the latest `main`. Keep the fix, its tests and any instructions it changes together. Split out unrelated cleanup, formatting and refactors.
3. Reuse an existing control, parser or test fixture where possible. If a dependency is necessary, explain what it replaces, the cost to the app and how it’s licensed. Leave out switches and abstractions that have no current use.

## Build on a Mac

Use Apple silicon, macOS 26 or later, the Xcode command line tools, Python 3.11 or later and libusb. With Homebrew installed, run these commands from the checkout.

```sh
brew install libusb python
make test
make personal-app
cat .build/prepared-path
```

The build downloads verified tools and stages a separate copy. It leaves your installed app alone. You can run the tests below without a capture adapter, a release key or access to anyone’s archive.

## Choose a check that can fail

For a bug, reproduce it on the base commit first. Add a regression test when practical. Run the same check after your change and report both results. Pick the rows that match your diff.

| Changed area | Start with | What to check |
| --- | --- | --- |
| Signal or timing | `make test` | Include the input pattern and expected timing. |
| Layout or motion | `make test-interface test-motion` | Compare the affected screen at regular and large text sizes. Check keyboard focus and Reduce Motion where relevant. |
| Capture or reconnection | `make test-recorder test-reconnect test-capture-navigation` | Compare frame and audio counts. Check the log and what happens after a dropout. |
| Review or export | `make test-preview test-review-export test-long-review` | Check cut boundaries and confirm the original stays intact. |
| Performance | `make test-responsiveness` | Use the same Mac, window size and fixture. Report median and p95 before and after. |
| Installation or updates | `make test-updates test-install test-publisher test-quit` | Exercise rejection, recovery and a clean quit. The last test needs a logged-in Mac session. |
| Documentation | Check links, commands and control names against the app. | Say which instructions you followed. |

### Show the same scene twice

For a visual change, attach **Before** and **After** to the PR. Match the window size, content, scroll position and selection. Describe the visible difference in a sentence. For motion, include a short clip and say how the same action works with Reduce Motion. Use synthetic media.

For example, run this once on the base revision and once on your branch in separate checkouts.

```sh
TAPESHELF_SNAPSHOTS=ui-review-regular,ui-review-large make test-interface
```

Compare `.build/current-ui/ui-review-regular.png` across the two checkouts. Then compare `ui-review-large.png`, which uses larger text and increased contrast. For other screens, find the relevant `as:` name in [the interface tests](Tests/InterfaceTests.swift) and add the `ui-` prefix. Attach the images to the PR and leave them out of Git.

### Say what you tested

Separate simulated results from hardware observations. A successful synthetic run can verify gap handling. It can’t establish that a new USB adapter works. For hardware tests, give the player, adapter ID, input, video standard, duration and steps. For a test you couldn’t run, explain why and give the reviewer the next check.

## Open the PR

Target `main`. Use a title that states the outcome, then fill in the [PR template](.github/pull_request_template.md). When using a CLI, supply the completed template as the PR body. For example, run `gh pr create --draft --base main --title "Keep the selected chapter visible on resize" --body-file .build/pr.md` after writing the description locally. Remove unused prompts. Link an issue when there is one.

Here’s an example of a useful validation note for a change with no visible UI difference.

> On macOS 26, Update & Reopen stalled while saving a 125-tape test archive. The old quit path timed out after 12 seconds. With the fix, `make test-quit` finished all four cases, and the saved archive matched all 125 entries. A second Mac still needs a check.

If you use an agent, read the whole diff, remove unrelated edits and be ready to explain each change. State what the agent did and what you checked yourself. Before requesting review, run `git diff --check origin/main...HEAD` and inspect `git diff origin/main...HEAD`. Keep the PR in draft if a check essential to the claim is still missing.
