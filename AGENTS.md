# Working on Tape Shelf

Read [CONTRIBUTING.md](CONTRIBUTING.md) for the test matrix and [the PR template](.github/pull_request_template.md) before preparing a change.

- State the user-visible outcome and how to verify it. Reproduce a bug before editing. Check for an existing implementation or test fixture first.
- Keep one purpose per PR. Remove incidental formatting, unused helpers and speculative options. Explain any dependency or storage format change.
- The Mac preview and input live in `Diagnostics/`, the interface in `Library/`, capture and review in `Recorder/`, and updates in `Updates/`. Check the `Makefile` for the relevant test targets.
- Preserve original media, recording continuity and the user’s archive. Use synthetic fixtures or a temporary catalog. Keep recordings, screenshots, logs, local paths and credentials out of commits.
- Run the smallest checks that exercise the change. Review the full diff. For visual changes, compare matched before-and-after renders. Report measured results, failures, skipped checks and any hardware still needed.
- For a PR, fill in the template even when using a CLI. Link evidence and state what a human reviewer needs to verify. Never claim a test, visual review or device check you didn’t perform.
- Leave version changes, publishing, live installations and repository access to explicitly requested release or administration tasks.
