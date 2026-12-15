# Peer mesh

## Contract

| Area | Implemented behavior | Boundary |
|---|---|---|
| Compute | A typed request can run locally or on an eligible peer. Automatic and explicit routing use the same inventory and requirements. | Processes, environments, and workspaces remain machine resources. A Julia closure or address space is never transported. |
| Durable memory | Immutable SHA-256 blocks, causal versions, visible concurrent values, replica repair. | A local commit is locally durable. Remote durability is reported separately by replica receipts. |
| Membership | Seed endpoints, persisted learned endpoints, authenticated peer exchange, fresh capability observations. | Reachability is an observation, not proof that another machine stopped. |
| Failure recovery | Reconnect, fetch missing blocks, validate dependencies, recover eligible replayable work. | Effectful work with an uncertain outcome needs an explicit decision. |
| Heterogeneity | Portable versioned JSON records, bytes, explicit numeric codecs, native executable paths, POSIX and Windows SSH plans. | Native Windows/macOS execution is a separate verification requirement; command generation alone does not establish it. |
| Existing application | Model selection, local tools, terminal and web interfaces remain available. | Mesh routing is configured independently of the UI. Credentials are resolved on the worker that uses them. |

No peer has founding authority. Stable identity and memory live in its state directory. The first peer can leave after other peers have received the required state. Losing every durable copy loses that state; the fabric cannot reconstruct bytes that no surviving machine holds.

## Composition

| Source | Responsibility |
|---|---|
| [`mesh.jl`](../src/plugins/Mesh/mesh.jl) | Component registration, agent/tool interface, application integration. |
| [`journal.jl`](../ext/JuliaForeverMeshExt/journal.jl) | Portable session ancestry, explicit history reconciliation, replicated cost ancestry. |
| [`lease.jl`](../ext/JuliaForeverMeshExt/Fabric/lease.jl) | OS-held process lifetime lock, released automatically after a crash. |
| [`progress.jl`](../ext/JuliaForeverMeshExt/Fabric/progress.jl) | Bounded transient deltas, restart-aware cursors and authenticated streaming relay. |
| [`runtime.jl`](../ext/JuliaForeverMeshExt/Fabric/runtime.jl) | Peer lifecycle, HTTP exchange, durable work records, reservations, execution and maintenance. |
| [`memory.jl`](../ext/JuliaForeverMeshExt/Fabric/memory.jl) | Content addressing, durable writes, causal heads, tombstones and dependency validation. |
| [`routing.jl`](../ext/JuliaForeverMeshExt/Fabric/routing.jl) | Capabilities, requirements, inventory snapshots and explained routing scores. |
| [`discovery.jl`](../ext/JuliaForeverMeshExt/Fabric/discovery.jl) | Literal SSH discovery, native probes and bootstrap plans. |
| [`service.jl`](../ext/JuliaForeverMeshExt/Fabric/service.jl) | Per-user systemd, LaunchAgent and Scheduled Task supervisors, plus explicit detached POSIX startup. |
| [`codec.jl`](../ext/JuliaForeverMeshExt/codec.jl) | Allowlisted portable session/event/value codecs and attachment transfer. |
| [`defaults.toml`](../src/defaults.toml) | Routing, redundancy, timing, size and discovery policies. |

Each node owns mutable peer and reservation state through a `Channel`. Disk and network I/O form the boundaries around typed memory, routing and work values. An OS-held lock allows one process per state directory, including an embedded terminal/web peer or a standalone daemon. POSIX uses a close-on-exec flock descriptor; Windows uses an unshared file handle. The file remains on disk, and process death releases ownership without a stale-time heuristic. Distinct peers require distinct state directories and identities; copying a live state directory as another peer is invalid.

## Memory and rejoin

1. Write the value bytes under their SHA-256 address.
2. Write a version containing the key, value address, observed parent versions, author and tombstone flag.
3. Flush the files and publish the version only after validating its value and parent dependencies.
4. Exchange inventories with authenticated peers; fetch missing blocks and verify each hash.
5. Register versions in dependency order. Incomplete versions remain pending until their dependencies arrive.

The visible values for a key are the causal heads: versions not named as a parent by another known version. Two disconnected writes retain two heads after rejoin. Neither wall-clock time nor peer ID discards a value. Resolution writes a new value naming the heads it resolves as parents. A normal memory write with omitted parents uses its single known head. When multiple heads are present, the agent must name the parents it intends to resolve; the tool does not silently collapse that conflict. A concurrent tombstone is retained alongside a concurrent update; physical deletion is not inferred from it.

The implementation stores complete replicas across connected peers. `replicas` is the desired durability count, not a sharding factor or deletion rule. A receipt reports `locally_durable`, `confirmed_peers`, `replicas`, `desired_replicas` and `repair_deficit`. Confirmations are observations from recent exchanges; they are not consensus commits or promises that remote disks cannot fail afterward.

All immutable versions and their referenced data remain on disk. There is no automatic garbage collection, compaction, quota eviction, erasure coding or time-based pruning. A returning old peer can therefore reconnect without a tombstone retention horizon. This trades storage and full-inventory exchange cost for an inspectable recovery model suitable for a small personal mesh. A larger mesh needs indexed inventories, bounded exchange batches and a separately specified garbage-collection protocol.

Durability uses file synchronization plus atomic publication on POSIX and the Windows file/rename APIs. Actual power-loss guarantees also depend on the filesystem and storage stack. Partial temporary files are not committed versions. Corrupt addressed content is excluded from verified inventories and reported. A healthy peer can restore the matching hash; metadata with missing or invalid dependencies is not executable or acknowledged as durable.

## Work ownership and partitions

| Work category | Recovery |
|---|---|
| Explicitly replayable pure/idempotent work | Can retry after an interrupted attempt, subject to configured retry policy. With automatic placement, another eligible peer can take over when the original owner is absent from the current observation. |
| Effectful/default work | Durable ownership remains assigned to its selected peer. An interrupted attempt is retained for inspection; automatic duplicate execution is not assumed safe. |
| Explicitly delegated work | Remains pinned to the requested peer. Loss of that peer does not silently redirect the job. |
| Concurrent successful attempts | Results remain concurrent causal values. The result reports a conflict rather than choosing a winner by arrival time. |

Each submission records a durable task identity, payload, requirements, selected owner, target and replay policy. Before executing, the worker rechecks its own capacity and reserves it atomically with the attempt record. The shared routing observation is advisory; the worker reservation is authoritative for that worker.

An unavailable peer may still be executing in another partition. Two partitions can therefore execute the same replayable task. The `replayable` declaration means duplicates are acceptable, or that the operation supplies its own idempotency mechanism. It does not make an effect idempotent. External payments, email, deployments and similar effects need an external idempotency key or a fenced service before automated replay is appropriate. There is no global lease, quorum ownership, linearizable task register, Byzantine agreement or exactly-once effect guarantee.

Attempts and results survive a process restart through memory records. Retry limits count locally observed attempts from all peers; they are not a globally agreed attempt budget during a partition. Agent/model calls can incur cost on more than one peer if explicitly made replayable. Provider credentials are not replicated as part of an agent task.

A successful result names the durable versions created during its execution as `dependencies`. A receiver exposes `status="replicating"` and `pending_results` until those versions and their causal dependencies are available and verified. An arriving result therefore cannot declare completion before its session/checkpoint and cost records arrive, and a pending result suppresses replay. This is a visibility barrier, not an atomic transaction across keys. Concurrent unrelated versions can be included conservatively and delay visibility.

## Harness execution and recovery

Automatic routing supports file and shell operations, model inference and portable subagents. Stateful Julia tool calls and live host callbacks retain their native owner. A single `mesh` tool also exposes explicit tool, process, inference and independent-agent submission. Empty workspace identity pins automatic workspace-sensitive operations to the source; a shared label asserts that equivalent workspaces have already been prepared. Enabled portable operations enter durable submission and worker admission even when routing selects the local peer.

A delegated subagent carries its selected model and effort, model options, system prompt, tool schemas, loaded skill text, execution limits, read/shell settings, tool-result budget, response settings, pricing policy and cost ancestry. Inference preserves the corresponding request settings and conversation/account identity; pricing cache paths stay local to the worker. Automatic file/shell requests preserve the caller's read/shell settings and result budget. The destination supplies its own credentials and executable implementations. Explicit independent-agent submission without a profile uses the selected worker's configured agent.

Model capability identity combines protocol, model name and the SHA-256 hash of the configured endpoint. Equal model names at different endpoints are not interchangeable. A newly selected model outside the peer's advertised startup profile retains local execution until that profile is rebuilt. Tool roles and model identities are advertised alongside hardware capabilities; an advertised tool name does not certify equivalent implementation across arbitrary code revisions.

Automatic placement checks caller callback identity against the embedded peer's original profile. Replaced file/shell plugins retain source affinity; inference checks provider/context/authentication callbacks; subagents also check policy, tool dispatch, limits, tool plans and tool-owner plugins. Chat lookup callbacks, screen adapters and other captured live state remain attached to their source. Tool schemas describe callable interfaces and do not transport closures. New portable extension behavior requires an explicit compatible implementation on each eligible peer. Inboxes, live child handles and Julia workspace modules are not serialized into task payloads.

Agent orchestration requests zero CPU slots by default, so parents do not consume the slots required by their children. Resource-owning process/tool work requests CPU and memory separately. These are logical admission resources, not hard process isolation. Explicit requirements can override them.

Remote text/thinking deltas use an authenticated transient stream with monotone sequence numbers and a restart epoch. Consumers poll with cursors, avoiding duplicate delivery. A shared byte budget and expiry bound retained deltas; gaps are observable, while final sessions/results remain durable. Streaming is resumable while the original owner's buffer survives; it is not durable token-by-token replay.

Session journals carry portable checkpoint envelopes and stable predecessor fingerprints. A continuation from an old checkpoint attaches to that ancestor and becomes a sibling when another peer has advanced. Loading a conflicting session refuses implicit selection. Retained shell-log paths normalize to their content hashes, allowing the same checkpoint to move between machines. Cost ancestry is stored as replicated cumulative counters per peer/account; restoring or charging an account refreshes its known totals. Gossip alone does not refresh an idle UI's cached cost total.

`result` returns the original work, all attempts, all results and its observed status. `retry` explicitly submits a new task from the old request; it does not erase the old uncertain outcome or claim exactly-once execution. `cancel` records a durable cancellation that prevents future admission after it is observed. Running agents check it cooperatively before subsequent actions. An isolated worker cannot observe that request until reconnection, and a running external command or provider request is not undone.

`read` accepts `namespace = "memory"`, `"session"` or `"result"`. Memory resolution supplies a new `value` and explicit `parents`. Session/result resolution supplies the `version` to retain and explicit `parents`; the old versions remain in history.

## Routing data

`Capabilities` reports OS, architecture, CPU threads, total/free memory, discovered executables, configured capability tags, environment fingerprint and workspace identity. GPU software can be represented by discovered executables and tags; this version does not measure GPU free memory, accelerator utilization or benchmark throughput. Host resource observations and reservations are not an OS sandbox or hard memory limit.

`Requirements` can constrain capabilities, OS, architecture, CPU threads, memory, required data hashes, maximum declared cost, workspace and environment fingerprint. Empty OS/architecture/workspace/project strings leave that dimension unconstrained. A nonempty workspace label is an operator assertion that the task can use that workspace; arbitrary working files are not copied or synchronized by the mesh.

The environment fingerprint hashes `Project.toml` and an existing `Manifest.toml`. It verifies those bytes, not source-tree equality. Platform-specific manifests can differ legitimately; tasks that require heterogeneous placement should constrain the actual capabilities they need instead of asserting identical manifests. Code revisions and execution environments must be provisioned deliberately.

Eligibility excludes unreachable/stale peers, missing capabilities, incompatible environments, insufficient capacity and disallowed costs. Every candidate includes its eligibility and exclusion reasons. Explicit delegation still checks those requirements.

For eligible peer `p`, the score is a weighted mean:

```math
S_p = (w_c C_p + w_l L_p + w_d D_p + w_k K_p)/(w_c+w_l+w_d+w_k)
```

| Term | Calculation |
|---|---|
| Capacity `C` | Available reserved CPU slots divided by machine CPU threads, capped at one. |
| Latency `L` | `1 / (1 + observed_latency_seconds)`. |
| Locality `D` | Fraction of requested block hashes already advertised by the peer; zero when no data hashes are requested. |
| Cost `K` | `1 / (1 + declared_cost)` for a known cost; zero for unknown cost. `costknown` remains explicit. |

Weights are configurable. The configured cost and maximum-cost constraint use the same accounting unit across peers; no duration estimator converts them into a promised total task price. A cost ceiling excludes unknown-cost peers. Lexical peer ID breaks equal-score ties. Snapshots and scores expose precisely the data used for the decision. Freshness is measured from the receiving peer's own clock.

## Configuration

The application merges a user's `[mesh]` section with `src/defaults.toml`, then constructs typed settings. `enabled = false` keeps the ordinary local application behavior. The complete policy surface is:

```toml
[mesh]
enabled = true
bind = "127.0.0.1"
port = 8091
advertise = ""
seeds = []
token_file = ""
replicas = 3
interval_seconds = 2
timeout_seconds = 10
freshness_seconds = 30
wait_seconds = 300
max_body_bytes = 16777216
max_attempts = 3
retry_seconds = 5
restart_seconds = 60
restart_attempts = 3
allow_plaintext = false
runtimes = ["julia", "git", "python3", "node", "nvidia-smi", "blender"]
tags = []
workspace = ""
cost = "unknown"
auto_tools = ["files"]
auto_agents = true
auto_inference = true
ssh_config = "~/.ssh/config"
ssh_hosts = []

[mesh.weights]
capacity = 1
latency = 1
locality = 1
cost = 1
```

An empty `token_file` creates a credential in the node's state directory. Its parent directory must exist when an external token path is supplied. Peers in one fabric share the same token, while their state directories and persisted node identities remain separate. `port = 0` selects a free local port; a fixed advertised origin is preferable for persistent remote peers. A standalone node can commit and execute while its receipt reports a redundancy deficit.

Start a daemon with `jf mesh /absolute/path/peer.toml`, or `julia --project=/absolute/path/JuliaForever.jl /absolute/path/JuliaForever.jl/bin/juliaforever.jl mesh /absolute/path/peer.toml`. Its execution root is the current directory and its persistent state is under `.juliaforever/mesh` there. A regular configured terminal/web application already embeds a peer through agent composition. Use that embedded peer for local interaction and separate daemons for remote workers; a second process cannot open the same state directory. Two local peers need separate execution roots even when they load the same installed project.

### Agent interface

The `mesh` tool uses one `operation` field. `status`, `route`, `submit`, `result`, `retry`, `cancel`, `read`, `write`, `delete`, `resolve`, `repair`, `discover`, `probe` and `bootstrap` share the same node. Representative JSON arguments, one request per line:

```jsonl
{"operation":"route","requirements":{"capabilities":["julia"],"threads":2}}
{"operation":"submit","kind":"agent","payload":{"name":"review","prompt":"Inspect the checkout and report build requirements."},"target":"auto"}
{"operation":"submit","kind":"process","payload":{"argv":["git","status","--short"],"timeout":30},"requirements":{"capabilities":["git"]},"replayable":true}
{"operation":"write","key":"plan","value":{"stage":"research"}}
{"operation":"read","key":"plan"}
```

Submission returns a task `id`, selected route, full snapshot and durability receipt. `result` accepts that ID. A specific peer ID in `target` overrides placement while retaining capability checks. `resolve` requires the observed conflicting version IDs in `parents`; its value is the application-chosen resolution. `delete` writes a tombstone. Memory operations use the `memory/` namespace internally; task/session protocol records are separate.

`kind="tool"` takes `role`, `operation` and `arguments` in its payload. `kind="infer"` is the internal portable inference envelope. Automatic tool roles, agent placement and inference placement remain configuration policies; explicit submission exposes the complete request and its replay declaration.

### Two peers on one machine

The following files inherit the policy defaults above. The common absolute token path is an example; replace it with a durable path on the machine. Run `jf mesh /absolute/path/peer-a.toml` and `jf mesh /absolute/path/peer-b.toml` from separate working directories. This gives each peer its own `.juliaforever/mesh` state. An absolute `--project` path can select the same installed harness for both processes.

`peer-a.toml`:

```toml
[mesh]
enabled = true
port = 8091
seeds = ["http://127.0.0.1:8092"]
token_file = "/tmp/jf-mesh.token"
replicas = 2
workspace = ""
```

`peer-b.toml`:

```toml
[mesh]
enabled = true
port = 8092
seeds = ["http://127.0.0.1:8091"]
token_file = "/tmp/jf-mesh.token"
replicas = 2
workspace = ""
```

Both peer directories must remain available for restart. Copying the token joins the trust domain; copying a peer identity creates an identity conflict. The empty workspace identity keeps automatic workspace-sensitive operations local. A common nonempty label is appropriate only when both workers actually operate on equivalent prepared workspaces.

### Real network: TLS proxy

```toml
[mesh]
enabled = true
bind = "127.0.0.1"
port = 8091
advertise = "https://mesh-a.example.net"
seeds = ["https://mesh-b.example.net"]
token_file = "/srv/jf/mesh.token"
allow_plaintext = false
```

An existing TLS reverse proxy forwards this origin to the loopback listener, preserving the bearer authorization header. The peer advertises the externally reachable HTTPS origin. TLS certificates and proxy deployment are outside the mesh transport implementation.

### Real network: encrypted private overlay

```toml
[mesh]
enabled = true
bind = "100.64.0.10"
port = 8091
advertise = "http://100.64.0.10:8091"
seeds = ["http://100.64.0.11:8091"]
token_file = "/srv/jf/mesh.token"
allow_plaintext = true
```

The addresses are examples for an already encrypted, access-controlled overlay. `allow_plaintext` permits HTTP for that deployment; it does not create encryption. The implementation does not configure VPNs, NAT traversal, public relays or router port forwarding.

## Discovery and provisioning

Running peers automatically retry configured and learned endpoints. Successful exchanges teach peers about other reachable origins, and learned endpoints persist across restart. There is no mDNS, public DHT, subnet scan or cloud-account enumeration.

SSH discovery reads explicit aliases from the configured SSH file plus `ssh_hosts`. Literal `Include` paths are followed; wildcard/negated `Host` patterns and wildcard includes are not expanded into discovery targets. Discovery does not claim that every alias is reachable or has Julia installed. A probe establishes current access and capabilities.

`SSH` plans specify `host`, `system` (`posix`, `linux`, `macos` or `windows`), `executable`, `project`, `config`, an optional `install` argument vector, `timeout`, `restart_seconds` and `restart_attempts`. The mesh tool obtains restart defaults from `[mesh]` and accepts explicit overrides. Supervised platforms require native absolute executable/project/config paths. Windows drive and UNC paths are validated independently of the initiating machine's OS. Detached `posix` also permits an executable name resolved through PATH; project/config paths remain absolute. SSH uses batch authentication and strict host-key checking. It does not request passwords, disable host verification, invoke sudo or buy compute. A configured installer runs as that SSH user; its behavior and idempotency are part of the provisioning contract.

Probes can use the Julia standard library without loading the harness, so they can report OS, architecture and capacity before package installation. Bootstrap requires an existing Julia executable/project or an explicitly supplied installer that establishes them. The mesh tool transfers its join credential in the private configuration over SSH stdin; the daemon establishes the native token file before joining. POSIX config files receive mode `0600`; Windows plans apply an ACL for the current account. Existing identical configuration is reusable; a different existing file requires explicit reconfiguration.

Bootstrap installs the platform's per-user supervisor and requests startup, or uses detached mode when `system="posix"` is selected explicitly. SSH exit/timeout/output reports the provisioning operation; endpoint health still confirms the daemon. The execution working directory is `project`, so its state remains at that project's `.juliaforever/mesh`. Deterministic service names hash the configuration path. Identical launcher/service files are reusable; conflicting definitions require explicit reconfiguration. The daemon's state-directory lock and native single-instance behavior prevent a duplicate active worker.

| System | Supervisor and recovery | Lifecycle limit |
|---|---|---|
| `linux` | A unit under `$XDG_CONFIG_HOME/systemd/user` or `~/.config/systemd/user`, enabled with `systemctl --user enable --now`. `Restart=on-failure`, `RestartSec=restart_seconds`, no start-rate cutoff. Logs use the user journal. | The user manager must be available. Without lingering, startup is tied to user login and logout can stop the manager. Bootstrap does not enable lingering or elevate privileges. Pre-login boot recovery requires lingering to have been enabled separately. |
| `macos` | A LaunchAgent under `~/Library/LaunchAgents`, `RunAtLoad=true`, `KeepAlive=true`, and `ThrottleInterval=restart_seconds`. The current GUI domain is loaded or started idempotently. | A LaunchAgent runs while its user is logged in. Bootstrap through SSH without that GUI login can leave the definition installed but cannot establish a running GUI agent until login. It does not install a root LaunchDaemon. |
| `windows` | A Scheduled Task for the current user, an at-logon trigger, `Interactive` logon, `Limited` run level, `IgnoreNew` instances, no execution time limit, and configured restart interval/count. | The user must have an interactive login and task-registration permission. Automatic failure retries stop after `restart_attempts`; another logon or explicit task start retries again. This is not a pre-login Windows service. |
| `posix` | Detached `nohup` with the configured native Julia/project. | No persistent supervisor or reboot recovery is installed. |

`restart_seconds` and `restart_attempts` concern the daemon supervisor, independently of task replay's `retry_seconds` and `max_attempts`. Windows Task Scheduler requires an interval from 60 seconds through 31 days; invalid plans fail rather than silently changing the requested interval. Linux and macOS repeatedly restart failures while their user supervisor remains active; `restart_attempts` limits Windows scheduler retries. All adapters preserve the supplied configuration and write secrets through stdin into protected files. User logon, disk mounting, credentials and network reachability remain real deployment prerequisites. See [systemd services](https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html), [user lingering](https://www.freedesktop.org/software/systemd/man/latest/loginctl.html), [Apple LaunchAgents](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html) and [Task Scheduler restart intervals](https://learn.microsoft.com/en-us/windows/win32/taskschd/tasksettings-restartinterval).

## Trust, scope and portability

All token holders belong to one trusted execution domain and can access replicated memory. The token authenticates the fabric, not a separately certified identity for each machine. There is no per-agent authorization partition, signed authorship, untrusted public membership or Byzantine-fault defense. A production deployment can place stronger identity and access controls at the transport boundary.

Work carries data and named operation kinds. The wire decoder uses explicit allowed constructors and versioned records; it does not `eval` incoming Julia code or deserialize arbitrary Julia object graphs. Session/event records, attached bytes and retained shell logs have portable codecs. Unsupported extension values fail explicitly and need an extension codec. Model-provider secrets stay local; ordinary work payloads and memory should be treated as visible to every trusted peer.

Model selection and web/terminal interaction are independent of network topology. Agent execution uses the worker's configured provider credentials and installed capabilities. Complete working directories, installed packages, OS services and provider subscriptions are not transparently migrated. An agent can plan their provisioning through the exposed inventory and SSH tools.

## Decision ledger

| Decision | Frame and reason | How to change |
|---|---|---|
| SHA-256 immutable blocks | [BitTorrent v2/BEP 52](https://www.bittorrent.org/beps/bep_0052.html) supplies hash-verified transfer as the frame. This implementation uses whole blocks; it does not implement torrent piece scheduling. | Protocol/storage revision for chunking, digest changes or piece transfer. |
| Causal content-addressed DAG | [IPFS Merkle DAGs](https://docs.ipfs.tech/concepts/merkle-dag/) explains immutable links and content identities. Parent IDs encode causal ancestry. | Protocol revision for another causal representation. |
| Preserve concurrent versions | [Dynamo](https://cdn.amazon.science/ac/1d/eb50c4064c538c8ac440ce6a1d91/dynamo-amazons-highly-available-key-value-store.pdf) motivates application-assisted conflict resolution. Local writes remain available during separation. | Add a domain merge operation; introduce consensus only for values that require exclusive ordering. |
| Failure observations are provisional | [SWIM](https://www.cs.cornell.edu/projects/Quicksilver/public_pdfs/SWIM.pdf) separates failure detection from membership dissemination. This implementation uses direct exchanges, not the SWIM probing algorithm. | Timing settings now; protocol change for indirect probes or bounded gossip fanout. |
| No partition-local quorum ownership | [Raft](https://raft.github.io/raft.pdf) depends on replicated terms/logs and safe membership transitions. A majority of whichever peers are visible is not equivalent. | Add a specified consensus service with persistent membership and fencing if strict ownership is required. |
| Explicit replayability | [Temporal activity idempotency](https://docs.temporal.io/activity-definition) provides the frame for retry-safe effects. Recovery cannot infer whether an external side effect happened. | Task declaration and external idempotency keys; protocol integration for fencing. |
| Full replicas and retained history | Small-mesh design keeps repair and rejoin inspectable and avoids unsafe deletion after a temporary outage. | `replicas` changes the desired count; sharding/GC requires a new protocol. |
| Receiver-clock freshness | Peer clock disagreement cannot impose a global write order or make a remote timestamp authoritative. | Timing settings; alternate failure detector if needed. |
| Explained deterministic placement | Capability filters precede capacity/latency/locality/cost scoring. A fixed score and lexical tie break make decisions reviewable. | Weights/settings or the pure routing function. |
| Worker-side reservations | A stale observation cannot reserve capacity on another machine. Reservation and execution admission occur at that worker. | Resource model, executor and OS isolation integration. |
| Completion dependency barrier | Results wait for their associated checkpoint, cost and causal records before becoming visible as complete. Partial replication must not imply successful recovery. | Dependency tracking granularity or a specified transactional protocol. |
| Typed JSON across the wire | [Julia Serialization](https://docs.julialang.org/en/v1/stdlib/Serialization/) documents platform/version constraints and lack of hostile-input validation. Explicit codecs keep durable records inspectable. | Extend allowlisted codecs; version incompatible schema changes. |
| OS-owned lifetime lock | [POSIX flock](https://man7.org/linux/man-pages/man2/flock.2.html) and [Windows file sharing](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-createfilew) release ownership on process death; elapsed time never proves an owner stopped. | Platform lease implementation; never replace with age-only lock stealing. |
| Portable profiles and native affinity | Preserve caller request settings and account identity, distinguish model endpoints, and retain live callbacks on their owner. | Add a specified portable plugin/profile contract and implementation identity for more remote operations. |
| Bounded transient streaming | Cursors preserve UI progress without persisting every token. Durable checkpoints remain authoritative. | Byte/expiry policies or a durable event-stream protocol. |
| Channel-owned mutable state | [Julia asynchronous programming](https://docs.julialang.org/en/v1/manual/asynchronous-programming/) provides tasks/channels; [performance guidance](https://docs.julialang.org/en/v1/manual/performance-tips/) favors concrete storage and specialization. | Change ownership design only with concurrency evidence. |
| Shared credential and private transport | Fits machines under one operator's trust; default loopback binding avoids assuming a secure public network. | Token/TLS settings now; per-peer certificates and authorization require a security model change. |
| Explicit provisioning plans | Native argv, strict SSH verification and OS-specific quoting make machine configuration reviewable. | Machine plan or configured installer; additional discovery adapters are separate extensions. |
| Native per-user supervision | Existing OS supervisors restore a failed daemon and preserve registration across reboot. User-level installation avoids elevation; login/lingering semantics remain explicit. | `system`, `restart_seconds`, `restart_attempts`; a system service or pre-login deployment requires a separately authorized host policy. |

## Verification

Live verification used Julia 1.14.0-beta2 on Linux x86_64. The three-peer recovery run used three independent Julia processes on one host, each with two worker threads and one interactive thread. Harness and baseline runs used four worker threads and one interactive thread. Provider integration used local fake providers and incurred no paid model calls. Temporary verification programs and evidence stayed outside the repository.

| Scope | Observed result |
|---|---|
| Three-process durability and founder loss | Committed memory reached all three peers. The founder began replayable and effectful tasks before `SIGKILL`; a surviving peer recovered replayable work, while the uncertain effect remained unexecuted. Survivors accepted new work, and the founder restarted with the same identity. |
| Partition and rejoin | An isolated live process continued computing and committed a divergent value. Rejoin retained both causal siblings on all three peers and recovered its completed offline result. Replica receipts reported three copies while connected and two with a deficit of one while the founder was absent. |
| Process ownership | A second live owner was rejected. `SIGKILL` released ownership for restart, and an executed child did not inherit the POSIX lease. |
| Storage, codecs and journals | Corrupt content was rejected and repaired from a healthy peer; missing causal dependencies were gated. Eleven event forms, attachments, retained logs and numeric values round-tripped. Journal continuation from an old ancestor produced a sibling; repeated adoption and cumulative cost ancestry were checked. |
| Partial completion | A result received before its checkpoint/cost dependencies stayed `replicating`, suppressed replay and was excluded from durable receipts; complete arrival made it visible and durable. Nested completion dependencies remained acyclic, and unrelated incomplete imports did not block a finished result. |
| Live worker admission and progress | Worker capacity checks, lifecycle/restart, failed effect execution without automatic repetition, stream cursors, restart epochs, observable gaps and byte budgets passed. IPv6 loopback served an authenticated request. Incremental stream accounting exactly matched encoded JSON sizes. |
| Two-harness integration | Real HTTP peer exchange routed file operations, inference and streamed text using a fake provider; delegated subagents preserved profiles, journal ancestry and cost. Local automatic work recorded its durable task and reduced advertised capacity, enabling a peer selection. Host callback/endpoint affinity and the agent-facing memory interface passed. |
| Existing application with mesh disabled | Twenty-three checks covered model discovery/selection, the local journal, seven live HTTP UI/resource routes, prompt submission, Julia/file/shell execution, three nested tool receipts, restoration and a complete 120×36 terminal buffer. |
| Existing benchmark | All thirteen measurements in `scripts/benchmark/refactor.jl` completed with its default twenty-one samples. This establishes execution coverage, not a comparative performance claim. |
| Service generation | POSIX shell syntax and exact/idempotent protected file creation passed. `systemd-analyze verify` accepted the generated Linux unit, and its Julia launcher preserved arguments and working directory. macOS plist parsing and Windows argv round-trips passed without registering native services. |

These checks do not establish native macOS/Windows execution, cross-architecture compatibility, physical power-loss durability, a real SSH/bootstrap/reboot cycle, production TLS/overlay deployment, paid-provider behavior or large-mesh scaling. No native service was installed during verification. The terminal check exercised the existing renderer; it was not a visual design change or a new screenshot/video review. Replica inventory, hash verification and retained history remain whole-mesh operations whose cost grows with accumulated state.
