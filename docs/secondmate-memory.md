# Secondmate memory

A persistent secondmate can use the native Hindsight coding-agent memory runtime (`@vectorize-io/hindsight-coding-agents`) through its Claude Code or Codex hooks.
Firstmate does not run a memory service of its own.
It records which memory posture each secondmate is allowed, refuses to launch a secondmate whose host would behave differently, and proves the posture afterwards from the runtime's own events.
The declaration schema lives in [configuration](configuration.md#secondmate-memory-posture-configsecondmate-memory), and the [`bin/fm-secondmate-memory.sh` header](../bin/fm-secondmate-memory.sh) owns the exact commands.

## Choose a posture

Choose the posture from the secondmate's charter, because bank assignment is charter-level policy:

- `recall-and-retain` is for a secondmate whose charter makes it the owner of a named memory bank, such as a personal-assistant secondmate retaining into its declared personal-context bank.
- `recall-only` is for an execution-only secondmate that may read approved context but must never write its own conversations or become an independent memory owner.
- `disabled` is for a secondmate that must not touch memory at all.

Each memory-using secondmate names exactly one bank.
A secondmate never retains into a bank its charter does not own.

## Set up the host

The host is the machine where the secondmate's agent runs: this machine for a local route, and the route's SSH host for a remote one.
Set up the native runtime there yourself with the vendor's documented installer, and give it its token there.
Firstmate never installs the runtime, edits the runtime or harness configuration, copies or prints a token, or invents a bank id.

For a memory-using secondmate, the host needs:

- the runtime under `~/.hindsight/coding-agents` and `node` on the agent's `PATH`;
- the runtime's `SessionStart` and `UserPromptSubmit` hooks, plus its `Stop` hook for `recall-and-retain`, in each declared harness's user settings: `settings.json` in the Claude configuration directory the secondmate launches with (its account pin, else `CLAUDE_CONFIG_DIR`, else `~/.claude`), and `hooks.json` in `CODEX_HOME` (default `~/.codex`) for Codex;
- an entry in the runtime's `mapPathToBank` mapping the secondmate home to its declared bank, which both opts the home in and pins the exact bank;
- for `recall-only`, `retainSessions: false`, `writeTools: false`, `autoSeed: false`, and `manageBankConfig: false` for that home, so the runtime neither writes sessions back nor seeds git history and pages into the bank or imports its configuration, for example in a `paths` section keyed by the home or a `banks` section for its bank;
- for `recall-only` and `disabled`, no Hindsight MCP server or plugin left available to the harness in that home, because such a server exposes its own retain tool outside the runtime hooks;
- a token for the server, unless the runtime uses its local daemon.

A server or plugin counts as Hindsight when its name or definition mentions `hindsight`.
For Claude, the check reads the account's `.claude.json` (top-level servers and the entries for the home and its ancestors), the account's and the home's settings files, and the home's `.mcp.json`; deny a server for one home with a `mcp__<server>` rule under `permissions.deny` in the home's `.claude/settings.local.json`, and switch a plugin off there under `enabledPlugins`.
For Codex, the check reads `config.toml` in `CODEX_HOME`, and the home's `.codex/config.toml` only when that user config trusts the home (`trust_level = "trusted"`), because Codex ignores an untrusted project's file; switch a server off with `enabled = false` in its `[mcp_servers.<server>]` table, in the user config or in a trusted home's file.
A configuration file that is unreadable or not valid fails the check, and the output names only servers, plugins, and file paths, never a URL, header, argument, or token.

Setting `optInOnly: true` keeps every directory that is not mapped inert, which is the safest base for a host shared with other agents.
The posture must hold in the runtime's configuration file itself, because environment fallbacks never override a value that file sets and an agent started outside Firstmate reads the same file.

### Local and remote boundaries

A local secondmate shares this machine's user account, runtime, and token file with the primary, so its bank mapping and posture overrides live in the same runtime configuration as the primary's.
It also loads the primary's user-scope MCP servers, so a `recall-only` or `disabled` local secondmate needs the home-level denials above when the primary uses Hindsight MCP servers.
A remote secondmate's host keeps its own runtime, its own token, and its own runtime configuration; nothing is transferred from the primary.
Installing the runtime and placing a token on a remote host is an explicit, approved prerequisite for that host, done by its operator there.
A Claude secondmate on a remote host is checked against the Claude account pin in its own home's configuration, which is the one its host-local launch reads.

## Declare a secondmate

Add one line per secondmate to `config/secondmate-memory` in the home that launches it, for example:

```text
assistant posture=recall-and-retain bank=personal-context harnesses=claude,codex placement=local
operations posture=recall-only bank=personal-context harnesses=claude placement=remote
```

Run `bin/fm-secondmate-memory.sh validate` after editing.
A new secondmate cannot be seeded, locally or remotely, until it has a line, even before the file exists; `posture=disabled bank=none harnesses=none` is an explicit choice.

## Check a secondmate

`bin/fm-secondmate-memory.sh check <id>` runs on the secondmate's own host and checks the runtime, the declared harnesses' hooks, the runtime's effective settings for the home (opt-in, exact bank, `retainSessions`, `writeTools`, and for `recall-only` `autoSeed` and `manageBankConfig`, token presence), and the server's reachability.
A `recall-only` or `disabled` secondmate also fails while a Hindsight MCP server or plugin stays available to it: every declared harness for `recall-only`, and the harness the secondmate runs for `disabled`.
A `disabled` secondmate passes only when the runtime would stay inert for its home.
The check needs `node` on the host for every posture.
The output names each check with paths, bank ids, and booleans only.

Every launch, relaunch, and recovery of a declared secondmate runs the same check without the reachability probe and refuses on any mismatch.
A server outage does not block a launch, because the runtime then runs memoryless turns that neither read nor write memory.

## Relaunch after adding hooks

Hook registrations and the launch marker are read when an agent starts, so a secondmate that was running before its hooks or its declaration were added has neither.
Relaunch it through the normal recovery or relaunch path after the check passes.
That launch writes `state/hindsight-memory/declaration` in the secondmate home and points the runtime's diagnostic log for that secondmate at `state/hindsight-memory/diag.jsonl` there.

## Verify recall and retain

After the relaunched secondmate has answered one prompt and finished its turn, run `bin/fm-secondmate-memory.sh verify <id>`.
It reads only that secondmate's runtime diagnostic log and prints counts, never a prompt, a recalled memory, a session id, or a token.
It passes when:

- `recall-and-retain` shows a session on the declared bank, a recall injection, and at least one successful retain;
- `recall-only` shows a session on the declared bank, a recall injection, and no retain or seeding (`seed_started`, `survey_refresh`, `deepen_*`);
- `disabled` shows no memory events at all.

Any event naming another bank fails the verification.
Pass `--since <epoch-seconds>` to count only events after a relaunch.

## Migrate an existing secondmate

Nothing changes for an existing secondmate without a declaration: it launches exactly as before, and each launch prints one `SECONDMATE_MEMORY: WARNING:` line asking you to declare it, whether or not `config/secondmate-memory` exists.
`bin/fm-secondmate-memory.sh status` lists every routed secondmate as declared or undeclared.
To migrate one, set up its host, add its line, run `check` until it passes, relaunch it, and run `verify`.
Removing a line returns a local secondmate to its previous behavior at its next launch.
A remote host keeps its last launch marker until you remove `state/hindsight-memory/declaration` from that home, which only affects where the runtime writes its diagnostic log.

## Limits

Verification covers the runtime's Claude Code and Codex hook integrations, the two harnesses a memory-using declaration may name.
A `disabled` declaration on a secondmate running another harness proves only that the Claude and Codex hooks would stay inert for its home.
The MCP check recognizes a Hindsight server or plugin only by the word `hindsight` in its name or definition, so a server that reaches Hindsight under another name and address is not detected.
