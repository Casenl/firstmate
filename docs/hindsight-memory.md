# Hindsight memory provisioning

Firstmate uses one declaration and one verifier for Hindsight memory across the
interactive home, registered repositories, persistent secondmates, and Claude
or Codex workers. Firstmate never installs or updates Hindsight, changes a live
memory service, invents a bank, or copies a credential. It verifies an
operator-configured native `@vectorize-io/hindsight-coding-agents` runtime and
refuses an unsafe launch.

The declaration schema is in [configuration](configuration.md#hindsight-memory-provisioning-confighindsight-memory).
The [`bin/fm-hindsight-memory.sh` header](../bin/fm-hindsight-memory.sh) owns the
exact commands and exit statuses.

## Declare memory

Every new repository and secondmate needs a declaration before intake or seed.
An existing home without the shared file receives a migration diagnostic and
no implicit write posture; its workers and recovery launch as before, with no
Firstmate-provided recall, proof, or diagnostic scoping. Once the shared file exists, a
project worker cannot launch or relaunch until its repository has a declaration,
including an explicit disabled declaration.

```text
home posture=recall-only bank=personal-context harnesses=claude,codex cadence=prompt retain=none seed=off
project:firstmate posture=recall-only bank=engineering harnesses=claude,codex cadence=session retain=none seed=off
secondmate:assistant posture=recall-and-retain bank=personal-context harnesses=claude cadence=prompt retain=stop seed=off placement=local
secondmate:operations posture=disabled bank=none harnesses=none cadence=none retain=none seed=off placement=remote
```

Choose the posture from ownership, not convenience:

- `disabled` means no hooks, MCP server, or effective configuration may give
  the subject memory. It uses `bank=none harnesses=none cadence=none
  retain=none seed=off`.
- `recall-only` may read its exact bank. It requires `retain=none seed=off` and
  the runtime must also disable session retention, write tools, automatic
  seeding, codebase survey, git ingestion, and bank-configuration import.
- `recall-and-retain` may retain at the declared `Stop` boundary only. It uses
  `retain=stop`; `seed=on` is a separate, explicit grant and is appropriate only
  when the subject owns that bank.

An interactive Firstmate or SecondMate uses `cadence=prompt`: `autoInject` must
be `recall` and `autoInjectEveryTurns` must be `1`, providing query-driven
recall on each genuine user prompt. A worker uses `cadence=session` and
`autoInjectEveryTurns: 0`, which recalls on its first prompt. The native runtime
also clears that session's injection cache when its supported compaction signal
arrives, records `session_compacted`, and reinjects on the next
`UserPromptSubmit`.

Run `bin/fm-hindsight-memory.sh validate` after editing and
`bin/fm-hindsight-memory.sh project-seed-check <project>` before repository
intake. `config/hindsight-memory` contains no token, URL, or host-specific
runtime path.

## Configure a host

Configure the native runtime and its credential on every machine where an
active subject runs. A remote secondmate's runtime and credential remain on its
remote host. A local secondmate shares the local user's runtime. Firstmate
copies the declaration byte-for-byte into secondmate homes, but never copies
the runtime configuration or credential.

For every active subject:

- install the native runtime under `~/.hindsight/coding-agents` with its exact
  `SessionStart`, `UserPromptSubmit`, and `Stop` hook scripts registered for the
  declared Claude or Codex harness;
- when several homes share one Unix account and need different banks, keep a
  separate profile per home and name it in that home's
  [`config/hindsight-profile`](configuration.md#per-home-hindsight-profile-confighindsight-profile);
  gates and launches then read that profile instead of the shared default;
- map the subject's exact home or repository path to the exact declared bank in
  the runtime's `mapPathToBank`; worktree resolution must map a worker's leased
  copy back to that repository;
- set `autoInject`, `autoInjectEveryTurns`, `retainSessions`, `writeTools`,
  `autoSeed`, `codebaseSurvey`, `gitIngest`, and `manageBankConfig` to the
  declaration's required values at the effective path or bank layer;
- keep `writeTools: false`. Retention, when granted, occurs through `Stop`, not
  through an independently callable write tool;
- expose no Hindsight MCP server or plugin whose retain capability cannot be
  proved absent. No Hindsight MCP server or plugin is accepted for a verified
  subject; recall reaches the bank only through the native hooks or the
  parent recall below.

The verifier follows the runtime's configuration precedence and checks Claude's
selected configuration directory and Codex's selected `CODEX_HOME`. It reads a
project Codex config only when that project is trusted. Output may contain bank
ids, paths, booleans, and server or plugin names, but never credentials,
recalled text, or request headers.

Use the online checks to prove API reachability without displaying a token:

```sh
bin/fm-hindsight-memory.sh home-check
bin/fm-hindsight-memory.sh project-check <project> <absolute-path> <claude|codex>
bin/fm-hindsight-memory.sh secondmate-check <id>
```

Add `--offline` only for configuration diagnosis. Launch gates use the offline
configuration proof so a transient service outage does not silently change the
declared posture; a Codex worker's required parent recall is itself an online,
read-only check and fails closed if recall cannot be completed.

## Worker boundary

Claude workers and interactive Claude or Codex sessions use the verified native
hooks. `fm-spawn` gives each Claude worker a task-scoped diagnostic file so
`worker-verify` can attribute bank and lifecycle evidence to that worker.

Pane-backed Codex workers are different: Firstmate launches them with
`--disable hooks` because Codex's hook-trust question cannot be answered safely
in that pane. The spawn gate therefore performs deterministic parent-provided
pre-task recall. It posts only to
`/v1/default/banks/<declared-bank>/memories/recall`, writes a credential-free
proof, and places returned observations in the private launch brief as
untrusted historical context before the authoritative worker contract. It
never calls retain, seed, deepen, page, or
import endpoints and never exposes a retain-capable MCP path. Because there is
no trusted `Stop` hook, a Codex worker with `retain=stop` is refused; use
`recall-only`, `disabled`, or a Claude worker.

The recall query is the task's own brief, not the shared worker-role contract.
Codex has no trusted compaction event in that pane, so the launch brief also
carries the exact recovery command: after its context is compacted, the worker
reruns the same `worker-gate` against its worktree and task brief, which
re-verifies the declaration and repeats the same read-only recall from the
declared bank, then prints the refreshed context and proof.

A Claude worker's declared posture also forbids a Hindsight MCP server or plugin
that the selected Claude account would load at user scope. The gate writes a
deny for each such server, and `false` for each such plugin, into that worker's
own gitignored `.claude/settings.local.json`, keeping every existing setting and
deny rule, then verifies the result on the selected account before launch. It
never edits user settings or a tracked project settings file; with a tracked
file the gate keeps its refusal. A pane-backed Codex worker instead launches
with `-c mcp_servers.<name>.enabled=false` for exactly each enabled Hindsight
server its selected Codex account would load, leaving every other server and
all user config untouched. The gate verifies the same list on fresh launch,
relaunch, and the compaction recovery command, and refuses an override that
names anything other than a configured Hindsight server. A T3 Code or custom
raw Codex launch takes no such flag, so a Hindsight server there is still
refused with the fix to apply in its config.

Every fresh launch and relaunch checks the actual leased worktree, verifying
hooks and MCP exposure only for the harness that worker launches, even when the
project declares both. A worktree
missing from an existing shared declaration, or a mapping to another bank, is
refused before the agent starts. A disabled worker on a harness other than
Claude or Codex loads no Hindsight runtime and needs no `node` to pass.

## Secondmate seed, inheritance, and recovery

Add the `secondmate:<id>` line before local or remote seed. `placement` must
match the route. The declaration is inherited into the secondmate home and is
checked at seed, launch, recovery, and whenever inherited configuration changes.
The home resolves its own subject from `.fm-secondmate-home`, so the same file
works locally and remotely.

After one prompt and one completed turn, use
`bin/fm-hindsight-memory.sh secondmate-verify <id>` to inspect the scoped native
diagnostic counts. `recall-and-retain` needs injection and a successful retain;
`recall-only` needs injection plus `retain_disabled` evidence from `Stop`, with
no retain or seed event; `disabled` needs no memory event. Any failed lifecycle
event or event naming another bank fails.

The opted-in Herdr primary recovery launcher also runs the home gate before
endpoint creation and scopes native diagnostic events to that recovered home;
an undeclared home recovers with the migration diagnostic. A remote secondmate
is fast-forwarded to the primary's commit before its host probe runs, at launch
and when an inherited declaration change is re-gated. A local secondmate is
re-gated from the primary with the same account pin its launch uses.
Other Firstmate launchers must follow the provisioning skill's `home-check`
and `home-gate` sequence before starting the interactive harness, and export
the path `bin/fm-hindsight-memory.sh profile` prints as `HINDSIGHT_CONFIG`.

## Migrate existing homes

Session start, primary recovery, and every worker launch report
`HINDSIGHT_MEMORY: MIGRATION` when the current home has no declaration, and
continue as before. Migration never grants writes. Add explicit `home`, project, and
secondmate lines, configure each host, run the online checks, then relaunch and
verify the affected agents.

The merged legacy `config/secondmate-memory` declaration remains supported by
`bin/fm-secondmate-memory.sh` only while `config/hindsight-memory` is absent.
Move each legacy line to `secondmate:<id>`, add `cadence=prompt`,
`retain=stop|none`, and `seed=on|off`, then remove the legacy file. Both files
present at once are refused rather than merged.

Current portable and installed-runtime evidence lives in
[Hindsight memory verification](verification/hindsight-memory.md).
