# Deliver with GitOps
> Module 19 · Lesson 04 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Step 1 — Put the App in Git](#step-1--put-the-app-in-git)
- [Step 2 — Point Flux at the Repository](#step-2--point-flux-at-the-repository)
- [Step 3 — Watch the First Reconcile](#step-3--watch-the-first-reconcile)
- [Step 4 — Ship a Change](#step-4--ship-a-change)
- [Step 5 — Ship a Bad Change](#step-5--ship-a-bad-change)
- [Step 6 — Drift Correction](#step-6--drift-correction)
- [Step 7 — Prune](#step-7--prune)
- [Checkpoint](#checkpoint)

---

## Overview

From this lesson on, the cluster follows Git. You do not run `kubectl apply` on the app again; you commit and push, and Flux does the rest.

| You want to... | Old way | GitOps way |
|---|---|---|
| Deploy | `kubectl apply -k app/` | `git push` |
| Roll back | `kubectl rollout undo` | `git revert` + `git push` |
| See what is deployed | `kubectl get ...` and hope | Read `main`; `kubectl get kustomization` shows the commit |
| Fix a manual edit | Notice it, if you ever do | Flux puts it back at the next reconcile |

[`labs/flux-sync.yaml`](labs/flux-sync.yaml) holds the two objects that connect Flux to your repo: a `GitRepository` (where to fetch from) and a `Kustomization` (which path to apply, and how).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 1 — Put the App in Git

Turn the copy from Lesson 03 (with your hostname in it) into a repository. You need an account on a Git host that the cluster can reach (GitHub, GitLab, Gitea, ...). On a fresh VM, install `git` and set your identity first, or `git commit` fails:

```bash
command -v git >/dev/null || sudo dnf install -y git
git config --global user.name  >/dev/null || git config --global user.name  "Your Name"
git config --global user.email >/dev/null || git config --global user.email "you@example.com"

cd ~/k3s-e2e-lab
git init -b main
git add app/
git commit -m "Add podinfo app for the k3s end-to-end lab"
```

Then create the remote repository and push. Choose ONE of the two blocks. Public is simplest for a lab: Flux needs no credentials.

**Choose ONE — A: GitHub with the `gh` CLI.** Install `gh` from the [GitHub CLI repo for RHEL](https://github.com/cli/cli/blob/trunk/docs/install_linux.md) and run `gh auth login` first.

```bash
command -v gh >/dev/null || { echo "install gh and run: gh auth login"; false; } && \
  gh repo create k3s-e2e-lab --public --source . --push && \
  REPO_URL=$(gh repo view --json url -q .url)
echo "REPO_URL=${REPO_URL:-NOT SET}"
```

**Choose ONE — B: any Git host, without `gh`.** Create an empty public repository named `k3s-e2e-lab` in the web UI, then set its HTTPS URL on the first line. If you used block A, leave it as it is: the block then changes nothing.

```bash
NEW_REPO_URL="REPLACE_ME"     # e.g. https://github.com/you/k3s-e2e-lab
if [ "$NEW_REPO_URL" = REPLACE_ME ]; then
  echo "Skipped: set NEW_REPO_URL first (not needed if you used block A)"
else
  REPO_URL="$NEW_REPO_URL"
  git remote add origin "$REPO_URL" 2>/dev/null || git remote set-url origin "$REPO_URL"
  git push -u origin main
fi
```

> **Private repository?** Create a fine-grained access token with read-only access to *Contents* of this one repository, then store it in the cluster (never in Git):
>
> ```bash
> read -rsp "Git token: " GIT_TOKEN; echo
> kubectl create secret generic e2e-lab-git-auth -n flux-system \
>   --from-literal=username=git \
>   --from-literal=password="$GIT_TOKEN"
> unset GIT_TOKEN
> ```
>
> and uncomment `secretRef` in `flux-sync.yaml`. For SSH deploy keys, see [Module 11, Lesson 02](../11_gitops/02_flux_install_and_setup.md).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 2 — Point Flux at the Repository

Copy the sync file and set your repository URL. It stays outside `app/`: it tells Flux where the app is, so it cannot itself be delivered by that same sync.

`COURSE` is the course checkout path you saved in [Lesson 03](03_app_ingress_and_tls.md#step-1--make-your-copy-of-the-app), and `REPO_URL` comes from Step 1. The block stops if either is missing:

```bash
cd ~/k3s-e2e-lab
# Not set (new terminal) or still the placeholder? Fall back to the pushed remote.
[ "${REPO_URL:-REPLACE_ME}" = REPLACE_ME ] && REPO_URL=$(git remote get-url origin 2>/dev/null)
if [ ! -f "$COURSE/19_end_to_end_lab/labs/flux-sync.yaml" ]; then
  echo "STOP: set COURSE first (Lesson 03)"
elif [ -z "$REPO_URL" ] || [ "$REPO_URL" = REPLACE_ME ]; then
  echo "STOP: REPO_URL is not set and the repo has no origin remote: push it first (Step 1)"
else
  cp "$COURSE"/19_end_to_end_lab/labs/flux-sync.yaml ~/k3s-e2e-lab/
  sed -i "s|https://github.com/PLACEHOLDER_ORG/k3s-e2e-lab|${REPO_URL}|" flux-sync.yaml
  grep -n 'url:' flux-sync.yaml
  kubectl apply -f flux-sync.yaml
fi
```

Key settings in the `Kustomization`:

| Field | Value | Why |
|---|---|---|
| `path` | `./app` | The folder `kustomize build` runs in |
| `interval` | `10m` | How often Flux re-applies, which also corrects drift |
| `prune` | `true` | Objects deleted from Git are deleted from the cluster |
| `wait` | `true` | Ready only after every applied object is healthy |
| `timeout` | `5m` | How long `wait` waits before marking the revision failed |

The `GitRepository` polls every minute. Add a webhook receiver ([Module 11, Lesson 02](../11_gitops/02_flux_install_and_setup.md#watching-for-changes)) if you want pushes to land in seconds.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 3 — Watch the First Reconcile

```bash
kubectl -n flux-system wait --for=condition=Ready gitrepository/e2e-lab --timeout=3m
kubectl -n flux-system wait --for=condition=Ready kustomization/podinfo --timeout=6m
kubectl get gitrepository,kustomization -n flux-system
```

To follow it live instead, run `kubectl get gitrepository,kustomization -n flux-system -w` on its own and press Ctrl-C when it shows `True`.

```text
NAME                                             URL                                      READY   STATUS
gitrepository.source.toolkit.fluxcd.io/e2e-lab   https://github.com/you/k3s-e2e-lab       True    stored artifact for revision 'main@sha1:4f1c...'

NAME                                                READY     STATUS
kustomization.kustomize.toolkit.fluxcd.io/podinfo   Unknown   Reconciliation in progress
kustomization.kustomize.toolkit.fluxcd.io/podinfo   True      Applied revision: main@sha1:4f1c...
```

`READY True` appears only when the Deployment has rolled out **and** the Certificate is issued, because of `wait: true`. With the `flux` CLI you get the same with a tree of what was applied:

```bash
flux get kustomizations
flux tree kustomization podinfo
```

Flux labels everything it applies, so you can always find out who owns an object:

```bash
kubectl get deploy podinfo -n podinfo -o jsonpath='{.metadata.labels}' | tr ',' '\n' | grep toolkit
# "kustomize.toolkit.fluxcd.io/name":"podinfo"
# "kustomize.toolkit.fluxcd.io/namespace":"flux-system"
```

Run the HTTPS test from Lesson 03 again. It works, and now Git is the source of truth for it.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 4 — Ship a Change

Change the UI message and colour, and scale to three replicas:

```bash
cd ~/k3s-e2e-lab
sed -i 's/value: "Deployed by Flux"/value: "Shipped with git push"/' app/deployment.yaml
sed -i 's/value: "#0f766e"/value: "#6366f1"/' app/deployment.yaml
sed -i 's/replicas: 2/replicas: 3/' app/deployment.yaml
git diff
git commit -am "podinfo: new message, 3 replicas"
git push
```

Wait for it to arrive (at most about a minute). With the `flux` CLI you can trigger it now with `flux reconcile kustomization podinfo --with-source`.

```bash
sleep 70                                                # the GitRepository polls every minute
kubectl -n flux-system wait --for=condition=Ready kustomization/podinfo --timeout=6m
kubectl -n podinfo rollout status deploy/podinfo --timeout=180s   # a rolling update to 3 pods
kubectl get pods -n podinfo
curl -s --cacert "$CA" "https://${HOST}/" | grep message
# "message": "Shipped with git push",
```

The rollout never drops below the desired count, thanks to `maxUnavailable: 0`.

**Rollback** is a commit too. To try it, set `ROLLBACK=yes`; the block only reverts if Step 4's commit is still the latest one:

```bash
( ROLLBACK=REPLACE_ME
[ "$ROLLBACK" = yes ] || { echo "Skipped: set ROLLBACK=yes to revert Step 4"; exit 0; }
if [ "$(git -C ~/k3s-e2e-lab log -1 --format=%s)" = "podinfo: new message, 3 replicas" ]; then
  git -C ~/k3s-e2e-lab revert --no-edit HEAD && git -C ~/k3s-e2e-lab push
else
  echo "The latest commit is not Step 4's change: nothing to revert"
fi )
```

Leave the revert in place or not, as you like; the rest of the lab works either way.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 5 — Ship a Bad Change

Push an image tag that does not exist:

```bash
sed -i 's|podinfo:6.17.0|podinfo:6.17.99|' app/deployment.yaml
git commit -am "podinfo: bump to a version that does not exist"
git push
```

```mermaid
sequenceDiagram
    participant KC as kustomize-controller
    participant API as API server
    participant D as Deployment
    KC->>API: apply new revision
    API->>D: new ReplicaSet (image 6.17.99)
    D-->>D: new pod ImagePullBackOff
    Note over D: maxUnavailable 0: old pods keep serving
    KC->>API: wait for rollout... (timeout 5m)
    KC-->>KC: Ready=False, HealthCheckFailed
```

After the 5-minute timeout:

```bash
kubectl get kustomization podinfo -n flux-system
# READY   STATUS
# False   health check failed after 5m0s: timeout waiting for: [Deployment/podinfo/podinfo status: 'InProgress']
kubectl get pods -n podinfo
# the old pods Running, 1 new pod ImagePullBackOff
```

Three things to notice:

1. **Users saw nothing.** The old pods kept serving, because the rolling update could not remove an old pod until a new one was ready.
2. **Flux told you.** `Ready=False` on the Kustomization is the signal. In production, Flux's notification-controller sends it to chat (a `Provider` plus an `Alert` object), so nobody has to poll for it.
3. **The fix is a commit.** `git revert --no-edit HEAD && git push`.

Revert it now and wait until the Kustomization is `Ready True` again. The block only reverts if the bad commit is still the latest one, so pasting it twice is safe:

```bash
if [ "$(git -C ~/k3s-e2e-lab log -1 --format=%s)" = "podinfo: bump to a version that does not exist" ]; then
  git -C ~/k3s-e2e-lab revert --no-edit HEAD && git -C ~/k3s-e2e-lab push
else
  echo "The latest commit is not the bad image tag: nothing to revert"
fi
sleep 70                                                # or: flux reconcile kustomization podinfo --with-source
kubectl -n flux-system wait --for=condition=Ready kustomization/podinfo --timeout=6m
kubectl -n podinfo rollout status deploy/podinfo --timeout=180s
kubectl get pods -n podinfo                             # no ImagePullBackOff pod left
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 6 — Drift Correction

Someone "fixes" production by hand:

```bash
kubectl scale deploy/podinfo -n podinfo --replicas=1
kubectl delete networkpolicy allow-prometheus-scrape -n podinfo
kubectl get deploy podinfo -n podinfo          # 1 replica
```

At the next reconcile Flux applies Git again. Force it instead of waiting up to 10 minutes:

```bash
# Works without the flux CLI (with it: flux reconcile kustomization podinfo)
kubectl annotate --overwrite kustomization/podinfo -n flux-system \
  reconcile.fluxcd.io/requestedAt="$(date +%s)"
sleep 20
kubectl -n flux-system wait --for=condition=Ready kustomization/podinfo --timeout=6m

kubectl get deploy podinfo -n podinfo          # back to the replica count in Git
kubectl get networkpolicy -n podinfo           # allow-prometheus-scrape is back
```

> **Drift correction is a feature, not an annoyance.** If you need to change something urgently, change Git. If you truly must intervene by hand during an incident, pause Flux first (`flux suspend kustomization podinfo`), and resume it once the fix is in Git (`flux resume kustomization podinfo`).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 7 — Prune

Remove the PodDisruptionBudget from the app, in Git only:

```bash
sed -i '/- pdb.yaml/d' app/kustomization.yaml
git rm -q app/pdb.yaml
git commit -am "podinfo: drop the PDB"         # -a: also commit the kustomization.yaml edit
git push
sleep 70                              # or: flux reconcile kustomization podinfo --with-source
kubectl -n flux-system wait --for=condition=Ready kustomization/podinfo --timeout=6m
kubectl get pdb -n podinfo            # No resources found
```

Because of `prune: true`, Flux deleted the object from the cluster. Without it, the PDB would stay forever as an orphan that nobody remembers creating.

Put it back the same way, with a revert. You need it in Lesson 06:

```bash
if [ "$(git -C ~/k3s-e2e-lab log -1 --format=%s)" = "podinfo: drop the PDB" ]; then
  git -C ~/k3s-e2e-lab revert --no-edit HEAD && git -C ~/k3s-e2e-lab push
else
  echo "The latest commit is not the PDB removal: nothing to revert"
fi
sleep 70                              # or: flux reconcile kustomization podinfo --with-source
kubectl -n flux-system wait --for=condition=Ready kustomization/podinfo --timeout=6m
kubectl get pdb -n podinfo            # podinfo is back
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Checkpoint

Before you move on to [Lesson 05](05_observe_and_alert.md):

- [ ] `kubectl get kustomization podinfo -n flux-system` is `READY True` at the latest commit on `main` (compare with `git log -1 --format=%h`).
- [ ] You shipped a change and rolled it back with `git revert`.
- [ ] A bad image tag left the old pods serving and the Kustomization `Ready False`.
- [ ] A manual `kubectl scale` was reverted by Flux.
- [ ] Deleting a file from Git removed the object from the cluster, and the PDB is back.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*
