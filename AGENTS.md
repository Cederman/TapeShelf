# Working on Tape Shelf

## Start

- Run `git status --short --branch` and `git log -3 --oneline`. Preserve existing work. Check the linked issue.
- Find the relevant code in the [engineering guide](docs/DEVELOPMENT.md#where-to-start). State the expected result and choose a [test that can fail](CONTRIBUTING.md#choose-a-check-that-can-fail). On a new Mac, start with `make test`.

## Protect recordings

- Use generated media, a temporary catalog and [Interface Lab](docs/DEVELOPMENT.md#rehearse-in-interface-lab). Use [private fixtures](docs/DEVELOPMENT.md#local-fixtures) only with permission. Keep recordings, screenshots, logs, local paths and credentials out of Git. Put private notes in the ignored `docs/local/` folder.
- Never quit or restart during an active or paused take, verification, recovery or export. Use disposable fixtures for interruptions. Avoid a second USB client. Never assume cassette identity, position or remaining content.

## Finish

- `make personal-app` stages a local build. Follow the [release guide](docs/RELEASING.md) for candidates. Use `make release-pr` to commit the reviewed changes, push the release branch and open a pull request. Merge it and update local `main` before publishing with `make release`. Installation, version changes, publication and access changes each require authorization. Keep private branches, old tags and the website out of release pushes.
- Review the diff and update affected guides. Follow the [PR template](.github/pull_request_template.md) in your handoff. Report commands, results, gaps and next checks. Separate simulated and device results. For UI changes, compare [fresh, matched renders](CONTRIBUTING.md#show-the-same-scene-twice).
