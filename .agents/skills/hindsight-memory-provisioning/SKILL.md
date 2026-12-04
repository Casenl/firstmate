---
name: hindsight-memory-provisioning
description: >-
  Load before repository intake, Firstmate or SecondMate home provisioning or
  recovery, and Claude or Codex worker spawn or recovery when establishing or
  checking Hindsight memory.
user-invocable: false
metadata:
  internal: true
---

# hindsight-memory-provisioning

Use the shared declaration and deterministic gates in
[`bin/fm-hindsight-memory.sh`](../../../bin/fm-hindsight-memory.sh). The
[operator guide](../../../docs/hindsight-memory.md) owns posture selection,
host setup, migration, and verification. Do not install or update Hindsight,
mutate a live memory service, copy a credential, or guess a bank as part of a
Firstmate workflow.

## Route the operation

- Repository add/create/register intake: choose an explicit `project:<id>`
  declaration, including `disabled`, and run `project-seed-check` before the
  project mutation. `project-management` remains the intake owner.
- Firstmate home provisioning or recovery: require an explicit `home` posture,
  run `home-check` during setup, and run `home-gate` immediately before launch
  or recovery; an undeclared existing home is a migration diagnostic, never
  implicit write access.
- SecondMate seed, inheritance, launch, or recovery: choose
  `secondmate:<id>`, match `placement`, and use the shared secondmate gates.
  `secondmate-provisioning` remains the lifecycle owner.
- Claude or Codex worker spawn or relaunch: use `worker-gate` on the actual
  leased worktree. `harness-adapters` and `fm-spawn` remain the launch owners.

Never bypass a failed gate. Pane-backed Codex workers keep hooks disabled and
use the gate's read-only parent recall; after compaction they rerun the
`worker-gate` recovery command their launch brief names. They cannot satisfy
`retain=stop`.
Claude workers and interactive Claude or Codex homes use the verified native
hooks. After inherited memory configuration changes, rerun the affected home
gate before treating convergence as complete.
