# agent-sandbox-lab

The lab behind my post *AI Agent Sandboxes on Kubernetes*. It runs the same toy agent under runc, gVisor and Kata on one GKE cluster, then puts it to sleep and wakes it up again to see what survives and how long it takes.

These are the scripts that produced the numbers in the post, as they ran in December 2026.

## What you need

A Google Cloud project with billing on, plus `gcloud`, `kubectl`, `python3`, `jq` and `envsubst`. Grab a recent gcloud: older ones refuse `--sandbox type=microvm`, and even the newer help text still says only gVisor is supported (it isn't, the flag works). The cluster is a handful of n2-standard-4 nodes plus a small runner VM, so run the teardown when you're done.

## How it's split

Infra runs from your laptop with your own credentials. The tests run on a small VM in the same zone (`agent-lab-runner`), because a few timings subtract a runner timestamp from one taken inside the cluster, so the clocks need to agree. Point chrony on the runner at `metadata.google.internal`, the same NTP source the GKE nodes use.

## Run it

```bash
cp env.sh.example env.sh      # set PROJECT_ID
source env.sh

make infra                    # cluster, Kata pool, Agent Sandbox, snapshot storage, images, templates
make runner sync              # create the runner VM and copy the lab to it

# then on the runner (infra/runner.sh ssh, or bg/tail to run things in tmux)
make sanity                   # each runtime is what it claims to be, plus a snapshot smoke test
make env                      # versions, CPU platforms, RuntimeClass overhead into results/env.json
make t1 t2 t3 t5 t4 t6        # T5 before T4 keeps the gVisor block T4 to T6 uninterrupted
make second-pass summary

# back on the laptop
make pull                     # results/ from the runner
make teardown
```

Every test writes CSVs to `results/`. The full run takes several hours because of the cool-downs between rounds.

## What's in here

- `lab/agent/`: a tiny Python agent that keeps a transcript in memory, writes scratch files and holds a stream open to a fake MCP server
- `lab/mcp-stub/`: that fake MCP server
- `infra/`: cluster, node pools, Agent Sandbox, snapshot storage, images, the runner VM and teardown
- `scripts/render.py`: builds every template, sandbox, pool and claim from the same pod spec, so all tests run the same pod
- `scripts/t*.sh`: the tests, one per section of the post
- `lab/summarize.py` and `lab/spotcheck.py`: medians, p95s and a random recompute of one sample per test

## Gotchas

- **Kata is GKE's managed microVM sandbox**, not kata-deploy. The pool gets `--sandbox type=microvm --enable-nested-virtualization` and GKE ships a `microvm` RuntimeClass (Kata with Cloud Hypervisor) that adds a fixed 250m CPU and 130Mi to every pod. `infra/kata.sh` only falls back to kata-deploy if the API refuses the microVM pool.
- **Pin the CPU platform.** Every lab pool uses `--min-cpu-platform="Intel Ice Lake"`. A whole-pod snapshot won't restore onto a node with different CPU features, and N2 in us-central1-a mixes Cascade Lake and Ice Lake.
- **Pod snapshots only work with gVisor.** T5 tries anyway on Kata and records the refusal.
- **The templates set `networkPolicyManagement: Unmanaged`.** The managed default blocks private-range egress, which cuts the agent off from the in-cluster MCP stub. Keep it in production and allow your tool servers explicitly.
- **A SandboxClaim always needs a warm pool**, so the cold start test creates plain Sandbox objects from the same pod template.
- **Kata density is lower than the math says.** Each idle microVM sandbox took 750m of schedulable CPU in our run, so only 5 fit on one n2-standard-4. T3 runs Kata with `COUNT_KATA=5`, and `scripts/probe_capacity.sh` is how we found it.
- **No E2.** Pod snapshots don't support it, so everything runs on N2.

Written against GKE 1.37.1 (Rapid) and Agent Sandbox v1.0.6. This stuff moves fast, so if a flag broke, open an issue.

Apache 2.0
