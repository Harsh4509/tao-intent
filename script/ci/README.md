# Settler ABI change notification (CI)

On every push to `main`, compares forge-built ABIs for settler contracts at the pre-merge and post-merge commits. If any ABI changed, posts a summary to Slack.

## GitHub secret

Add it to the `notifications` environment (deployments from `main` only), not as a repository secret:

| Name | Value |
|------|--------|
| `ABI_CHANGES_SLACK_WEBHOOK_URL` | Slack incoming webhook URL for the target channel |

Workflow: [`.github/workflows/abi-change-notify.yml`](../../.github/workflows/abi-change-notify.yml)

## Contracts monitored

Listed in [`settler-abi-contracts.json`](settler-abi-contracts.json):

- RootSettler, FullSettler, LayerZeroFullSettler, TaoFullSettler, SettlementChainFullSettler
- FullSettlerV2, OftFullSettlerV2, TaoFullSettlerV2, RootSettlerV2
- BatchExecutor, TaoAlphaSwap

Child contract ABIs include inherited entries from parent settlers.

## Local dry-run

Build at two commits and compare without Slack:

```bash
# From repo root
git checkout <before-sha>
forge build
cp -r out /tmp/out-before

git checkout <after-sha>
forge build

cd script/ci
npm ci
BEFORE_OUT_DIR=/tmp/out-before AFTER_OUT_DIR=../../out npm run compare-abis
```

Set `SLACK_WEBHOOK_URL` (or `ABI_CHANGES_SLACK_WEBHOOK_URL` in CI) to send a real notification.

## Manual CI run

Use **Actions → ABI Change Notify → Run workflow** (`workflow_dispatch`) after merging to `main`, or temporarily push to `main` with a settler change.

## Behavior

- Skips when `github.event.before` is empty (new branch / edge cases).
- Skips when no files changed under `src/contracts/**` or `foundry.toml`.
- Notification-only: does not fail the workflow when ABIs change.
- Compares normalized function/event/error signatures, not bytecode.
