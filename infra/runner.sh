#!/usr/bin/env bash
# Runner VM for the measurement harness. Usage: runner.sh create|sync|ssh|pull|delete
set -euo pipefail
source "$(dirname "$0")/../env.sh"

cmd=${1:?create|sync|ssh|pull|delete}
case $cmd in
create)
  gcloud iam service-accounts describe "$RUNNER_SA" --project "$PROJECT_ID" >/dev/null 2>&1 || \
    gcloud iam service-accounts create agent-lab-runner --project "$PROJECT_ID" \
      --display-name "agent sandbox lab runner"
  gcloud projects add-iam-policy-binding "$PROJECT_ID" --member "serviceAccount:${RUNNER_SA}" \
    --role roles/container.admin --condition=None --quiet >/dev/null
  gcloud compute instances create "$RUNNER" --project "$PROJECT_ID" --zone "$ZONE" \
    --machine-type n2-standard-2 --image-family debian-12 --image-project debian-cloud \
    --boot-disk-size 30GB --service-account "$RUNNER_SA" --scopes cloud-platform \
    --metadata enable-oslogin=TRUE
  ;;
setup)
  gcloud compute ssh "$RUNNER" --zone "$ZONE" --project "$PROJECT_ID" --command '
    set -e
    sudo apt-get update -qq
    sudo apt-get install -y -qq jq tmux git python3 chrony rsync google-cloud-cli kubectl google-cloud-cli-gke-gcloud-auth-plugin >/dev/null
    gcloud version | head -1; kubectl version --client | head -1; chronyc tracking'
  ;;
sync)
  gcloud compute ssh "$RUNNER" --zone "$ZONE" --project "$PROJECT_ID" --command 'mkdir -p ~/agent-sandbox-lab'
  COPYFILE_DISABLE=1 tar -C "$LAB_DIR" --exclude .tools --exclude logs --exclude .kube --exclude 'results/*.zip' -czf - . | \
    gcloud compute ssh "$RUNNER" --zone "$ZONE" --project "$PROJECT_ID" --command 'tar -C ~/agent-sandbox-lab -xzf -'
  ;;
pull)
  gcloud compute ssh "$RUNNER" --zone "$ZONE" --project "$PROJECT_ID" --command 'tar -C ~/agent-sandbox-lab -czf - results state' | \
    tar -C "$LAB_DIR" -xzf -
  ;;
bg)  # bg <name> <command...>: run in tmux on the runner, log to logs/<name>.log with a final EXIT line
  name=$2; shift 2
  gcloud compute ssh "$RUNNER" --zone "$ZONE" --project "$PROJECT_ID" --command \
    "cd ~/agent-sandbox-lab && mkdir -p logs && tmux new -d -s $name \"bash -c '{ $*; } > logs/$name.log 2>&1; echo EXIT \\\$? >> logs/$name.log'\" && echo started $name"
  ;;
tail)  # tail <name> [lines]
  gcloud compute ssh "$RUNNER" --zone "$ZONE" --project "$PROJECT_ID" --command "tail -n ${3:-20} ~/agent-sandbox-lab/logs/$2.log 2>/dev/null; tmux capture-pane -p -t $2 -S -${3:-20} 2>/dev/null | grep -v '^\$' | tail -n ${3:-20}" 2>/dev/null
  ;;
ssh)
  shift
  gcloud compute ssh "$RUNNER" --zone "$ZONE" --project "$PROJECT_ID" --command "cd ~/agent-sandbox-lab && $*"
  ;;
delete)
  gcloud compute instances delete "$RUNNER" --zone "$ZONE" --project "$PROJECT_ID" --quiet || true
  gcloud projects remove-iam-policy-binding "$PROJECT_ID" --member "serviceAccount:${RUNNER_SA}" \
    --role roles/container.admin --condition=None --quiet >/dev/null || true
  gcloud iam service-accounts delete "$RUNNER_SA" --project "$PROJECT_ID" --quiet || true
  ;;
esac
