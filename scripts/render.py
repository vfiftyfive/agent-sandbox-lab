#!/usr/bin/env python3
"""Render lab objects as JSON (valid YAML) for kubectl apply -f -.

  render.py template <runtime> <mode>            SandboxTemplate agent-<runtime>-<mode>
  render.py sandbox  <name> <runtime> <mode> [test]  cold Sandbox carrying the template's podTemplate
  render.py pool     <name> <template> <replicas>
  render.py claim    <name> <pool> [test]
  render.py trigger  <name> <pod> [test]
"""
import json, os, sys

NS = os.environ.get("NS", "agents")
IMG = os.environ["IMG"]
KSA = os.environ.get("KSA", "agent-ksa")
KATA_RC = os.environ.get("KATA_RC", "kata-qemu")
WORKSPACE_MODE = os.environ.get("WORKSPACE_MODE", "emptydir")


def pod_template(runtime, mode):
    spec = {
        "serviceAccountName": KSA,
        "containers": [{
            "name": "agent",
            "image": f"{IMG}/toy-agent:v1",
            "env": [
                {"name": "AGENT_MODE", "value": mode},
                {"name": "POD_NAME", "valueFrom": {"fieldRef": {"fieldPath": "metadata.name"}}},
            ],
            "resources": {"requests": {"cpu": "250m", "memory": "512Mi"},
                          "limits": {"cpu": "1", "memory": "1Gi"}},
            "readinessProbe": {"httpGet": {"path": "/", "port": 8000},
                               "periodSeconds": 1, "failureThreshold": 1},
        }],
    }
    if WORKSPACE_MODE == "emptydir":
        spec["containers"][0]["volumeMounts"] = [{"name": "workspace", "mountPath": "/workspace"}]
        spec["volumes"] = [{"name": "workspace", "emptyDir": {}}]
    if runtime == "gvisor":
        spec["runtimeClassName"] = "gvisor"
    elif runtime == "kata":
        spec["runtimeClassName"] = KATA_RC
    if runtime in ("runc", "kata"):
        spec["nodeSelector"] = {"lab-runtime": runtime}
        spec["tolerations"] = [{"key": "lab-runtime", "operator": "Equal",
                                "value": runtime, "effect": "NoSchedule"}]
    return {"metadata": {"labels": {"app": "agent-sandbox-workload"}}, "spec": spec}


def meta(name, test=None):
    m = {"name": name, "namespace": NS, "labels": {"lab": "agent-sandbox"}}
    if test:
        m["labels"]["lab-test"] = test
    return m


def main(a):
    kind = a[0]
    if kind == "template":
        rt, mode = a[1], a[2]
        obj = {"apiVersion": "extensions.agents.x-k8s.io/v1beta1", "kind": "SandboxTemplate",
               "metadata": meta(f"agent-{rt}-{mode}"),
               "spec": {"podTemplate": pod_template(rt, mode),
                        "networkPolicyManagement": "Unmanaged"}}
    elif kind == "sandbox":
        name, rt, mode = a[1], a[2], a[3]
        obj = {"apiVersion": "agents.x-k8s.io/v1beta1", "kind": "Sandbox",
               "metadata": meta(name, a[4] if len(a) > 4 else None),
               "spec": {"podTemplate": pod_template(rt, mode)}}
    elif kind == "pool":
        obj = {"apiVersion": "extensions.agents.x-k8s.io/v1beta1", "kind": "SandboxWarmPool",
               "metadata": meta(a[1]),
               "spec": {"replicas": int(a[3]), "sandboxTemplateRef": {"name": a[2]}}}
    elif kind == "claim":
        obj = {"apiVersion": "extensions.agents.x-k8s.io/v1beta1", "kind": "SandboxClaim",
               "metadata": meta(a[1], a[3] if len(a) > 3 else None),
               "spec": {"warmPoolRef": {"name": a[2]}}}
    elif kind == "trigger":
        obj = {"apiVersion": "podsnapshot.gke.io/v1", "kind": "PodSnapshotManualTrigger",
               "metadata": meta(a[1], a[3] if len(a) > 3 else None),
               "spec": {"targetPod": a[2]}}
    else:
        sys.exit(f"unknown kind {kind}")
    print(json.dumps(obj, indent=1))


if __name__ == "__main__":
    main(sys.argv[1:])
