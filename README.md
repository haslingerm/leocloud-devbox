# leocloud-devbox

A development container for running the [Pi coding agent](https://github.com/earendil-works/pi) in
LeoCloud (the HTL Leonding Kubernetes cluster), one isolated pod
per task. You start a task, Pi runs inside tmux in that pod, you can close your terminal and
reattach later, and you delete the task when you are done.

```text
your machine                          LeoCloud (your namespace)
────────────                          ──────────────────────────────────────────
kubectl ──── Kubernetes API ────────▶ Deployment devbox-foo ─▶ pod: tmux ─▶ pi
                                      Deployment devbox-bar ─▶ pod: tmux ─▶ pi
                                      Secret pi-credentials (API key, injected as env)
```

No SSH server, Service or Ingress is involved: all access goes through `kubectl exec` with your
own LeoCloud credentials.

> **Status:** the image, its build pipeline and the task manifest are ready. A `leodev`
> launcher script (`leodev start|attach|list|kill TASK`) is planned; until then, tasks are
> managed with the plain `kubectl` commands below.

## What is in the image

`ghcr.io/haslingerm/leocloud-devbox` is a public, tools-only image based on Fedora 45:

| | |
|---|---|
| .NET | SDK 11.0.100 (official tarball, SHA512-verified) |
| Python | 3.x from Fedora, pip, virtualenv, `uv` |
| Java | OpenJDK 25, Maven (Gradle projects use their `./gradlew` wrapper) |
| Node | Node.js 22, npm |
| Pi | `@earendil-works/pi-coding-agent` 1.6.1, every dependency pinned by `pi/package-lock.json` |
| Tools | git, git-lfs, ssh client, tmux, ripgrep, fd, jq, fzf, gcc/g++, make, curl, zip/unzip, nano |

- Runs as the non-root user `dev` (UID/GID 10001) in `/workspace`, with `LANG=C.UTF-8`.
- `npm install -g`, `dotnet tool install -g`, `uv tool install` and `pip install --user` work
  without root; they install into `/home/dev` (and are gone when the task is deleted).
- tmux is preconfigured with extended keys, so Shift+Enter works in Pi.
- PID 1 is `catatonit`, an idle init that keeps the pod alive, reaps orphaned processes and
  stops immediately when the task is deleted.
- `/usr/share/devbox/versions.txt` lists exactly what a given image contains (`rpm -qa`, SDK and Pi
  versions).

The image contains **no credentials, configuration or source code**. `.dockerignore` only admits
the Dockerfile and the Pi lockfile to the build.

### Tags

Each build is pushed as an immutable timestamp tag, e.g. `ghcr.io/haslingerm/leocloud-devbox:20261127-1654`,
and as `latest`. Always deploy a timestamp tag: a running task then never changes underneath you,
and you decide when to move to a newer image. The available tags are listed on the
[package page](https://github.com/haslingerm/leocloud-devbox/pkgs/container/leocloud-devbox).

### How it is built

[`.github/workflows/build-image.yml`](.github/workflows/build-image.yml) builds the image for
`linux/amd64`, smoke-tests it (tool versions, UID, locale, a .NET console app, prompt shutdown)
and only then pushes it to GHCR. It runs when the Dockerfile or `pi/` changes, weekly (to pick up
Fedora security updates) and on demand (*Actions → Build image → Run workflow*).

The repository and the package are public, so the Actions minutes, package storage and image
downloads are free and count against no quota. (GitHub disables scheduled workflows in public
repositories after 60 days without commits; re-enable it on the Actions tab if that happens.)

## Setup on your machine

You need only `kubectl` and your LeoCloud access. Docker/podman is optional (for trying the image
locally).

### 1. kubectl and LeoCloud access

1. Install `kubectl` (e.g. `sudo dnf install kubectl`).
2. Get your kubeconfig/token from LeoCloud as described in its user manual. It contains a
   context named `leocloud` with your namespace (`student-<name>`) preselected.
3. Check that it works:

   ```bash
   kubectl config current-context                 # must print: leocloud
   kubectl auth can-i create deployments          # yes
   kubectl auth can-i create pods/exec            # yes
   ```

   `error: You must be logged in to the server (Unauthorized)` means the token has expired: get a
   new one from LeoCloud.

All commands below pass `--context leocloud` explicitly, so they cannot hit a different cluster by
accident. For brevity:

```bash
alias kl='kubectl --context leocloud'
```

### 2. Your terminal

Pi distinguishes Enter from Shift+Enter, which needs a terminal that reports modified keys
(e.g. kitty, WezTerm, Ghostty, foot, recent GNOME Terminal/Konsole, Windows Terminal). See Pi's
[terminal setup](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/terminal-setup.md)
if Shift+Enter submits instead of inserting a new line.

### 3. Get your model API key into the pods

Pi reads provider credentials from environment variables (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`,
`OPENROUTER_API_KEY`, `GEMINI_API_KEY`, …; full list in Pi's
[provider docs](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/providers.md)).
Store the key **once** as a Kubernetes Secret named `pi-credentials` in your namespace; every task
pod loads all of its entries as environment variables (`envFrom` in [`k8s/task.yaml`](k8s/task.yaml)).

Create it without the key landing in your shell history (example: Anthropic API key):

```bash
read -rsp 'API key: ' KEY; echo
printf %s "$KEY" | kubectl --context leocloud create secret generic pi-credentials \
  --from-file=ANTHROPIC_API_KEY=/dev/stdin
unset KEY
```

To use several providers, add one `--from-file=VARIABLE=…` per key, or recreate the secret.
To replace a key:

```bash
kubectl --context leocloud delete secret pi-credentials   # then create it again as above
```

Pods read the secret when they start, so a changed key applies to tasks started afterwards.

**Using a Claude Pro/Max subscription instead of an API key:** generate a long-lived token with
`claude setup-token` (Claude Code), and store it as `ANTHROPIC_OAUTH_TOKEN` instead of
`ANTHROPIC_API_KEY`. Check that your subscription terms allow this use.

**Alternative without a secret:** run `/login` inside Pi in each task. Pi then stores the credential
in that pod's `~/.pi/agent/auth.json`, and it is lost when the task is deleted or its pod replaced.

Things to keep in mind:

- A Kubernetes Secret is only base64-encoded. Anyone with access to your namespace, including the
  LeoCloud administrators, can read it. Use a dedicated key with a spending limit, and revoke it
  at the provider if in doubt.
- Inside a task, Pi and every command it runs can read the key (it is an environment variable).
  That is inherent to running an agent with a key.
- Never put keys into the image, the repository or `/workspace`.

### 4. Optional: Git push access from tasks

Cloning public repositories needs nothing. To push from a task, use a
[fine-grained GitHub token](https://github.com/settings/personal-access-tokens) limited to the
repositories involved, add it to the secret as `GITHUB_TOKEN`, and inside the task run once:

```bash
git config --global credential.helper '!f() { echo username=x-access-token; echo "password=$GITHUB_TOKEN"; }; f'
git config --global user.name "Your Name"; git config --global user.email "you@example.com"
```

## Working with tasks

Pick an image tag from the package page and a task name (lowercase letters, digits and `-`).

```bash
TASK=foo
IMAGE=ghcr.io/haslingerm/leocloud-devbox:20261127-1654   # use a current tag
```

**Start** a task and wait until its pod is ready (the first pull of the ~2.5 GB image takes a while):

```bash
sed -e "s/__TASK__/$TASK/g" -e "s|__IMAGE__|$IMAGE|g" k8s/task.yaml \
  | kubectl --context leocloud apply -f -
kubectl --context leocloud rollout status deploy/devbox-$TASK --timeout=10m
```

**Open Pi** (creates the tmux session on first use, reattaches afterwards):

```bash
kubectl --context leocloud exec -it deploy/devbox-$TASK -- tmux new-session -A -s pi pi
```

Detach with `Ctrl+b d`: Pi keeps working in the pod. Reattach with the same command. For a
plain shell next to Pi, press `Ctrl+b c` inside tmux, or run
`kubectl --context leocloud exec -it deploy/devbox-$TASK -- bash`.

**List** tasks:

```bash
kubectl --context leocloud get deploy,pods -l app.kubernetes.io/name=leocloud-devbox
```

**Copy files** out of (or into) a task:

```bash
POD=$(kubectl --context leocloud get pod -l app.kubernetes.io/instance=$TASK -o name | head -1)
kubectl --context leocloud cp "${POD#pod/}:/workspace/myproject" ./myproject
```

**Delete** a task (this destroys its workspace, so push or copy out what you need first):

```bash
kubectl --context leocloud delete deploy devbox-$TASK
```

## Storage: what survives and what does not

Each task's files live in temporary pod storage (`/workspace`, `$HOME`, package caches, build
output). **They are lost when:**

- the task is deleted,
- LeoCloud replaces the pod (node maintenance, crash). The Deployment then starts a fresh, empty
  pod, and the old tmux/Pi session is gone,
- the task writes more than its storage limit (4 GiB by default; set in `k8s/task.yaml`), in
  which case Kubernetes evicts the pod. `kubectl get pods` then shows `Evicted`.

Treat tasks as scratch space: commit and push often. The namespace allows at most 40 GiB of
ephemeral-storage limits across all pods, so with the default 4 GiB about eight tasks fit
alongside other workloads. Resource limits (CPU 2, memory 4 GiB) are starting values. Check
real usage with `kubectl --context leocloud top pod` and adjust `k8s/task.yaml`.

## Trying the image locally

```bash
podman run -it --rm \
  --userns=keep-id:uid=10001,gid=10001 \
  -v "$PWD":/workspace:Z \
  -e ANTHROPIC_API_KEY \
  ghcr.io/haslingerm/leocloud-devbox:latest \
  tmux new-session -s pi pi
```

`--userns=keep-id` makes the mounted folder writable for the container's `dev` user. With
Docker, use `--user "$(id -u):$(id -g)"` instead. The container has full write access to the
mounted folder.

## Maintaining the image

Everything except Fedora's packages is pinned. To update:

| What | How |
|---|---|
| Pi | `scripts/update-pi-lock 1.7.0` regenerates `pi/package-lock.json` through the [Socket CLI](https://socket.dev) (resolve only, nothing is installed or run locally). Review its findings, commit, push. |
| .NET SDK | Set `DOTNET_SDK_VERSION` and `DOTNET_SDK_SHA512` (the `linux-x64` `.tar.gz` hash from [the release metadata](https://github.com/dotnet/core/blob/main/release-notes/11.0/releases.json)) in the Dockerfile. |
| Fedora base | Update `FEDORA_DIGEST` (`skopeo inspect --raw docker://registry.fedoraproject.org/fedora:45 \| sha256sum`), or `FEDORA_VERSION` plus digest for a new release. |
| Fedora packages | Updated automatically by `dnf upgrade` on each (weekly) build. Not reproducible: compare `versions.txt` between images if something changes. |

A push to `main` that touches the Dockerfile or `pi/` builds and publishes a new tag. Existing
tasks keep their image until you delete and recreate them with the new tag.

To build locally: `podman build --platform linux/amd64 -t leocloud-devbox:dev .`

## Caveat

LeoCloud's user manual states that the cluster is not intended for software development. Use this
only if that is acceptable under the school's current usage policy. LeoCloud maintenance or
namespace cleanup can remove tasks at any time.

## License

[MIT](LICENSE). The image bundles third-party software under its own licenses.
