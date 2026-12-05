SHELL := /bin/bash
S := scripts
I := infra

.PHONY: runner sync pull cluster kata controller snapshots images workloads infra sanity env t1 t2 t3 t4 t5 t6 second-pass summary teardown

# --- Mac (infra, user credentials) ---
runner:     ; bash $(I)/runner.sh create && bash $(I)/runner.sh setup
sync:       ; bash $(I)/runner.sh sync
pull:       ; bash $(I)/runner.sh pull
cluster:    ; bash $(I)/cluster.sh
kata:       ; bash $(I)/kata.sh
controller: ; bash $(I)/controller.sh
snapshots:  ; bash $(I)/snapshots.sh
images:     ; bash $(I)/images.sh
workloads:  ; bash $(I)/workloads.sh
infra: cluster kata controller snapshots images workloads

# --- runner VM (harness) ---
sanity: ; bash $(S)/sanity.sh all
env:    ; bash $(S)/env_json.sh
t1:     ; bash $(S)/t1.sh 1 2 3
t2:     ; bash $(S)/t2.sh 1 2 3
t3:     ; bash $(S)/t3.sh 1 2 3
t4:     ; bash $(S)/t4.sh 1 2 3
t5:     ; bash $(S)/t5.sh 1 2 3
t6:     ; bash $(S)/t6-burst.sh 1 2 3 && bash $(S)/t6-drain.sh 1 2 3
second-pass:
	CSV=results/t1-pass2.csv PASS=p2 bash $(S)/t1.sh 1
	CSV=results/t4-pass2.csv PASS=p2 bash $(S)/t4.sh 1
summary: ; python3 lab/summarize.py

teardown: ; bash $(I)/teardown.sh
