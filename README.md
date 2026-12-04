# agent-sandbox-lab

The lab behind my post *AI Agent Sandboxes on Kubernetes: The Wake-Up Is the Scaling Event* (link once it's live). It runs the same toy agent under runc, gVisor and Kata on one GKE cluster, then puts it to sleep and wakes it up again to see what survives and how long it takes.

## What you need

A Google Cloud project with billing on, plus `gcloud`, `kubectl`, `python3` and `envsubst`. The cluster is a handful of n2-standard-4 nodes, so run the teardown when you're done.

## Run it

```bash
cp env.sh.example env.sh      # set PROJECT_ID
source env.sh

for s in infra/0*.sh; do $s; done   # cluster, node pools, Kata, Agent Sandbox, snapshots, images
tests/00-sanity.sh                  # make sure each runtime is what it claims to be

tests/t1-cold-start.sh        # cold start per runtime
tests/t2-warm-pool.sh         # claim from a warm pool
tests/t3-idle-footprint.sh    # what an idle sandbox costs on the node
tests/t4-suspend-resume.sh    # snapshot, suspend to zero, resume
tests/t5-kata.sh              # the same on Kata
tests/t6-burst.sh             # wake 1, 5, 10 and 20 agents at once
tests/t6-drain.sh             # 8 claims against a pool of 3

analysis/summarize.py         # medians and p95 from results/
infra/99-teardown.sh
```

Every test writes CSVs to `results/`. The full run takes a few hours because of the cool-downs between rounds. If you just want a feel for it, `ROUNDS=1 ITERS=3` works on any test.

## What's in here

- `agent/`: a tiny Python agent that keeps a transcript in memory, writes scratch files and holds a stream open to a fake MCP server
- `mcp-stub/`: that fake MCP server
- `infra/`: the cluster setup, in order
- `tools/render.py`: builds every template, sandbox, pool and claim from the same pod spec, so all tests run the same pod
- `tests/` and `analysis/`: the measurements

## Things that might bite you

- GKE Pod snapshots only work with gVisor. Kata gets its own test so you can see what happens there.
- A SandboxClaim always needs a warm pool, so the cold start test creates plain Sandbox objects.
- SandboxTemplates come with a default NetworkPolicy that blocks private IPs. The templates here open DNS and the MCP stub, otherwise the agent can't reach it.
- Pod snapshots don't support E2 machines, so everything runs on N2.

Written against GKE Rapid and Agent Sandbox v1.0.6 in December 2026. This stuff moves fast, so if a flag broke, open an issue.

Apache 2.0
