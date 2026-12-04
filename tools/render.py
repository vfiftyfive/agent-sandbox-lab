#!/usr/bin/env python3
"""Render the lab's Kubernetes objects as JSON (kubectl apply -f - accepts it).

One pod spec per (runtime, mode) feeds both the SandboxTemplates and the bare Sandboxes
used for cold starts, so every test runs exactly the same pod.

Usage:
  render.py template  <runtime> <mode>
  render.py sandbox   <runtime> <mode> <name>
  render.py warmpool  <name> <template> <replicas>
  render.py claim     <name> <warmpool>
  render.py trigger   <name> <target-pod>

runtime: runc | gvisor | kata     mode: idle | active
Environment: IMG (required for template/sandbox), NS (default agents), KSA (default agent-ksa),
KATA_RUNTIMECLASS (default kata-qemu), WORKSPACE_VOLUME (emptyDir | rootfs, default emptyDir).
"""
import json
import os
import sys

NS = os.environ.get("NS", "agents")
KSA = os.environ.get("KSA", "agent-ksa")
APP_LABEL = {"app": "agent-sandbox-workload"}

RUNTIMES = {
    "runc": {"runtimeClassName": None, "pool": "runc"},
    # GKE Sandbox adds the gVisor node taint and the toleration through the gvisor RuntimeClass.
    "gvisor": {"runtimeClassName": "gvisor", "pool": None},
    "kata": {"runtimeClassName": os.environ.get("KATA_RUNTIMECLASS", "kata-qemu"), "pool": "kata"},
}


def pod_spec(runtime, mode):
    rt = RUNTIMES[runtime]
    img = os.environ.get("IMG")
    if not img:
        sys.exit("IMG is not set (source env.sh)")
    container = {
        "name": "agent",
        "image": f"{img}/toy-agent:v1",
        "env": [
            {"name": "AGENT_MODE", "value": mode},
            {"name": "POD_NAME", "valueFrom": {"fieldRef": {"fieldPath": "metadata.name"}}},
            {"name": "MCP_HOST", "value": f"mcp-stub.{NS}.svc.cluster.local"},
        ],
        "ports": [{"containerPort": 8000}],
        "resources": {
            "requests": {"cpu": "250m", "memory": "512Mi"},
            "limits": {"cpu": "1", "memory": "1Gi"},
        },
        "readinessProbe": {
            "httpGet": {"path": "/", "port": 8000},
            "periodSeconds": 1,
            "failureThreshold": 1,
        },
    }
    spec = {"serviceAccountName": KSA, "containers": [container]}
    if os.environ.get("WORKSPACE_VOLUME", "emptyDir") == "emptyDir":
        container["volumeMounts"] = [{"name": "workspace", "mountPath": "/workspace"}]
        spec["volumes"] = [{"name": "workspace", "emptyDir": {}}]
    if rt["runtimeClassName"]:
        spec["runtimeClassName"] = rt["runtimeClassName"]
    if rt["pool"]:
        spec["nodeSelector"] = {"lab-runtime": rt["pool"]}
        spec["tolerations"] = [{"key": "lab-runtime", "operator": "Equal",
                                "value": rt["pool"], "effect": "NoSchedule"}]
    return spec


def pod_template(runtime, mode):
    labels = dict(APP_LABEL, **{"lab-runtime": runtime, "lab-mode": mode})
    return {"metadata": {"labels": labels}, "spec": pod_spec(runtime, mode)}


def network_policy():
    # Templates default to a managed "secure default" policy that blocks RFC1918 egress,
    # which would cut the agent off from the in-cluster MCP stub. Allow DNS and the stub only.
    return {
        "egress": [
            {
                "to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "kube-system"}},
                        "podSelector": {"matchLabels": {"k8s-app": "kube-dns"}}}],
                "ports": [{"protocol": "UDP", "port": 53}, {"protocol": "TCP", "port": 53}],
            },
            {
                "to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": NS}},
                        "podSelector": {"matchLabels": {"app": "mcp-stub"}}}],
                "ports": [{"protocol": "TCP", "port": 8080}],
            },
        ]
    }


def template(runtime, mode):
    return {
        "apiVersion": "extensions.agents.x-k8s.io/v1beta1",
        "kind": "SandboxTemplate",
        "metadata": {"name": f"agent-{runtime}-{mode}", "namespace": NS},
        "spec": {"podTemplate": pod_template(runtime, mode), "networkPolicy": network_policy()},
    }


def sandbox(runtime, mode, name):
    return {
        "apiVersion": "agents.x-k8s.io/v1beta1",
        "kind": "Sandbox",
        "metadata": {"name": name, "namespace": NS, "labels": {"lab-test": "true"}},
        "spec": {"podTemplate": pod_template(runtime, mode)},
    }


def warmpool(name, tmpl, replicas):
    return {
        "apiVersion": "extensions.agents.x-k8s.io/v1beta1",
        "kind": "SandboxWarmPool",
        "metadata": {"name": name, "namespace": NS},
        "spec": {"replicas": int(replicas), "sandboxTemplateRef": {"name": tmpl}},
    }


def claim(name, pool):
    return {
        "apiVersion": "extensions.agents.x-k8s.io/v1beta1",
        "kind": "SandboxClaim",
        "metadata": {"name": name, "namespace": NS, "labels": {"lab-test": "true"}},
        "spec": {"warmPoolRef": {"name": pool}},
    }


def trigger(name, pod):
    return {
        "apiVersion": "podsnapshot.gke.io/v1",
        "kind": "PodSnapshotManualTrigger",
        "metadata": {"name": name, "namespace": NS, "labels": {"lab-test": "true"}},
        "spec": {"targetPod": pod},
    }


def main(argv):
    if len(argv) < 2:
        sys.exit(__doc__)
    kind, args = argv[1], argv[2:]
    builders = {"template": template, "sandbox": sandbox, "warmpool": warmpool,
                "claim": claim, "trigger": trigger}
    if kind not in builders:
        sys.exit(f"unknown kind {kind}\n{__doc__}")
    if kind in ("template", "sandbox") and args[0] not in RUNTIMES:
        sys.exit(f"unknown runtime {args[0]}")
    print(json.dumps(builders[kind](*args), indent=2))


if __name__ == "__main__":
    main(sys.argv)
