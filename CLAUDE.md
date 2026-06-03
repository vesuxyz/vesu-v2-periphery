# Claude Code Instructions

## Introduction

The vesu-v2-periphery codebase contains a set of cairo contracts that implement simplified vesu-v2 user flows and other utilities offering better UX. The underlying vesu-v2 codebase is located here https://github.com/vesuxyz/vesu-v2. Additional documentation can be found here https://docs.vesu.xyz.

## Planning

Keep the scope for the current task small enough to target ~100-200 lines of code (excluding comments, tests, line spacing, etc) unless explicitly stated otherwise. If a task would exceed this, suggest reducing the scope. User makes the final decision if it's not sensible to reduce the atomic changeset.

## Implementing

**Human-in-the-loop:** always let a human sign-off on the following actions
- All GitHub commands
- Cairo source code modifications
- In doubt, always prompt intention and let human sign-off

**Autonomous:** no human sign-off needed for the following modifications
- Planning 
- Read-only commands for context retrieval and debugging (status, log, diff, show, blame, etc.)
- Writing tests, in-line docs
- Writing scripts (e.g. for deployment, testing)

## Pushing

Before commiting code always test (./scripts/test.sh) and format (scarb fmt) code first. The test script regenerates `Scarb.toml` from `Scarb.toml.template`, rotating the fork block per test subset (`Test_2386336_*` and `Test_3845057_*`); plain `scarb run test` runs every test against a single block and produces false negatives. Requires `MAINNET_RPC_URL` in `.env`.

Never append "co-authored by Claude" to commit messages.
