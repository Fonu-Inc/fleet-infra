# Running truckmoov with Ansible

One playbook builds truckmoov either on **your own machine** (to test a change) or on **the server**. The target you give it decides which.

## What you need first

- **Ansible:** `brew install ansible` on a Mac, `sudo apt install ansible` on Linux. That is the only thing you install yourself; the playbook installs the rest.
- **The repos side by side** in one folder, as cloned from GitHub:
  ```
  some-folder/
    truckmoov-gitops/          <- run the commands from here
    truckmoov-services-ts/     auth, fleet, realtime
    truckmoov-services-go/     tracking, dispatch, notification
    truckmoov-services-py/     route-solver
  ```
  You only need the repos of the apps you run. If yours live elsewhere, add `-e src_dir=/path/to/some-folder`.
- **Secrets**, one of:
  - **Doppler** (simplest): run `doppler login` once.
  - **.env files**: see [Secrets from .env files](#secrets-from-env-files).

## On your machine

```bash
cd truckmoov-gitops
ansible-playbook -i localhost, ansible/site.yml
```

The trailing comma after `localhost` is required. The playbook asks whether secrets come from Doppler or `.env` files; press Enter for Doppler.

The first run takes a while: it installs kind, kubectl and Helm (and Colima on a Mac without Docker), creates a local cluster, and builds every app from your checkout. When it finishes:

- **API (through Kong):** http://localhost:30081, only reachable from your own machine.
- **kubectl:** `export KUBECONFIG=~/.kube/truckmoov-local`, then `kubectl -n truckmoov get pods`.

### Everyday commands

| You want to | Run |
|---|---|
| Run everything | `ansible-playbook -i localhost, ansible/site.yml` |
| Run only some apps | `... -e apps=fleet,tracking` |
| Test your change to one app | edit the code, then `... -e apps=fleet`. It rebuilds that app from your checkout and restarts it |
| Skip the secrets question | `... -e env_source=doppler` or `... -e env_source=env` |
| Add Traccar, Valhalla, Grafana, Loki, Promtail | `... -e platform=full` |
| Delete the local cluster | `... -e state=absent`. Also revokes the Doppler tokens it created, so they don't pile up |
| Read an app's logs | `kubectl -n truckmoov logs deploy/fleet-service -f` |

App names: `auth`, `fleet`, `realtime`, `tracking`, `dispatch`, `notification`, `route-solver`. The default is `apps=all`.

When you select only some apps, include the ones they call. For example, tracking reads from auth and fleet.

### Know this before you run it locally

- **With Doppler, your local apps use the shared dev database and the real SMS, WhatsApp and email providers.** Messages you trigger are really sent, and scheduled jobs run alongside the dev server's. To stay isolated, use `.env` files pointing at your own database and test credentials.
- The local cluster lives in Docker. Locally every app runs one replica, without autoscalers, so `apps=all` fits in 8 GB of Docker memory (tested on a Mac with 7.7 GB). Close other heavy containers if pods stay `Pending`.
- Each local run uses Doppler service tokens named `k8s-local-<your user>-<your machine>-<config>-<date>`. `-e state=absent` finds them by that name and revokes them, even when the cluster is broken or already gone.
- `platform=core` (the default) runs NATS, Redis, Kong and TimescaleDB. `platform=full` also runs Traccar, Valhalla (downloads map tiles, large and slow), the map tile server (downloads the Nigeria basemap), Grafana, Loki and Promtail.

## Secrets from .env files

Put one file per name in `ansible/env/` (git ignores that folder):

| File | Same keys as the Doppler config |
|---|---|
| `platform.env` | `stg_platform` |
| `auth.env` | `stg_auth` |
| `fleet.env` | `stg_fleet` |
| `realtime.env` | `stg_realtime` |
| `tracking.env` | `stg_tracking` |
| `dispatch.env` | `stg_dispatch` |
| `notification.env` | `stg_notification` |
You need `platform.env` plus one file per app you run (route-solver needs none). The playbook stops and names any file that is missing.

To start from the dev values and then edit them:

```bash
doppler secrets download -p truckmoov -c stg_fleet --no-file --format env > ansible/env/fleet.env
```

Format: one `KEY=value` per line.

## On the server

Run it **on the server itself, as root**. Root is needed once, to install Kubernetes (containerd, the kubelet and kernel settings are system services). After that the `deploy` user runs `kubectl` and `helm`, and ArgoCD deploys the apps from git.

You need:

- `gitops_repo_token`: a GitHub token that can read `truckmoov-gitops` (ArgoCD uses it to pull the repo).
- `argocd_admin_password`: the password for the ArgoCD admin login.
- The eight Doppler service tokens, one per Doppler config, exported as environment variables. The run stores each in the cluster secret of the same name:

  ```
  DOPPLER_TOKEN_PLATFORM      doppler-token-platform      stg_platform
  DOPPLER_TOKEN_AUTH          doppler-token-auth          stg_auth
  DOPPLER_TOKEN_FLEET         doppler-token-fleet         stg_fleet
  DOPPLER_TOKEN_REALTIME      doppler-token-realtime      stg_realtime
  DOPPLER_TOKEN_TRACKING      doppler-token-tracking      stg_tracking
  DOPPLER_TOKEN_NOTIFICATION  doppler-token-notification  stg_notification
  DOPPLER_TOKEN_DISPATCH      doppler-token-dispatch      stg_dispatch
  DOPPLER_TOKEN_SECRET        doppler-token-secret        stg (the ghcr pull secret)
  ```

  Export them whichever way suits you:

  - **By hand**, one line per token:

    ```bash
    export DOPPLER_TOKEN_PLATFORM=dp.st...
    export DOPPLER_TOKEN_AUTH=dp.st...
    # ...and so on for the rest
    ```

  - **Copied from the running k3s cluster**, before the run removes it:

    ```bash
    for s in platform auth fleet realtime tracking notification dispatch secret; do
      export DOPPLER_TOKEN_${s^^}="$(k3s kubectl -n doppler-operator-system get secret doppler-token-$s -o jsonpath='{.data.serviceToken}' | base64 -d)"
    done
    ```

Log in to the server the usual way, switch to root, install Ansible (`apt install ansible`), export the tokens, then:

```bash
git clone https://github.com/Fonu-Inc/truckmoov-gitops.git /root/truckmoov-gitops
cd /root/truckmoov-gitops
 ansible-playbook -i localhost, ansible/site.yml -e target=server \
  -e gitops_repo_token=<token> -e argocd_admin_password=<password>
```

Start each `export` and the command with a space; that keeps the values out of the shell history when `echo $HISTCONTROL` shows `ignorespace` or `ignoreboth` (Ubuntu's default).

Without `-e target=server` it refuses to run as root, because on `localhost` it would otherwise build a local dev cluster.

The run:

1. Stops before changing anything if a value or token is missing, naming it.
2. Removes k3s if it is there.
3. Prepares the host and installs containerd, Kubernetes and Helm at pinned versions.
4. Creates the cluster with kubeadm and gives `deploy` its kubeconfig (`/home/deploy/.kube/config`). Another user: `-e kube_user=<name>`.
5. Installs Cilium, storage, metrics-server, the pod rules, ArgoCD and the Doppler tokens.
6. Hands over to ArgoCD, which deploys every app from git `main` using the CI images.

The server always uses Doppler. `apps=` works here too: only those apps (plus the platform) are handed to ArgoCD. The clone is not needed after the run.

For the staging cluster add `-e apps_dir=apps-stage` (single node, `manifests/stage/*` and `manifests/platform/overlays/stage`); for production add `-e apps_dir=apps-prod`: ArgoCD then syncs the `apps-prod/` Applications, which deploy `manifests/prod/*` and `manifests/platform/overlays/prod` with the `prd_` Doppler configs. Before that run, create the `prd_` configs in Doppler and replace the two `placeholder.invalid` hostnames in that environment's database patch (`manifests/platform/overlays/stage/databases.yaml` or `manifests/platform/overlays/prod/managed-databases.yaml`) with its Postgres and TimescaleDB endpoints.

The host nginx stays as it is: it forwards the API to `127.0.0.1:30081` and ArgoCD to `127.0.0.1:30080`. Those ports answer only on the server itself.

## How it is built

| File | What it holds |
|---|---|
| `site.yml` | Options, versions, and which mode runs |
| `server.yml` | Host setup, kubeadm, add-ons, ArgoCD |
| `local.yml` | Tools, the kind cluster, building and deploying your apps |
| `cluster.yml` | Steps both modes share: Cilium, namespaces, pod rules, secrets |
| `../bootstrap/k8s/` | kubeadm, kind and Cilium settings |

Every step checks whether it is already done, so running the playbook again is always safe.

**Pod rules.** Pods in the `truckmoov` namespace are refused when they are privileged, use host folders (Promtail excepted), or use an image that is neither from `ghcr.io/fonu-inc` nor pinned by digest. A refused pod shows the reason in `kubectl -n truckmoov get events`.

### Changing a version

All versions are at the top of `site.yml`. Server add-on image digests are in `server.yml` next to their versions. When you change a version, update its digest too:

```bash
docker buildx imagetools inspect <image>:<new-version> | grep Digest
```

## When something goes wrong

| Symptom | Do this |
|---|---|
| "missing in ansible/env: ..." | Create the named files, or use `-e env_source=doppler` |
| A pod is stuck in `Pending` | Docker has too little memory. Raise it, or run fewer apps |
| Everything is slow and kubectl says `TLS handshake timeout` | Docker is out of memory and swapping. Raise its memory, close other containers, or run fewer apps |
| Apps restart a few times right after a fresh start | Normal: they started before NATS finished downloading. They settle on their own |
| The first run sits at "Wait until every deployment..." for a long time | It is downloading the platform images (TimescaleDB is the largest). On a slow connection this takes up to an hour; `kubectl -n truckmoov get pods` shows `ContainerCreating` meanwhile. Later runs reuse them, unless you delete the cluster |
| A pod is refused by the pod rules | `kubectl -n truckmoov get events` shows which rule |
| A step fails halfway | Fix the cause and run the same command again |
| Start over completely | `... -e state=absent`, then run it again |
| Linux: "Docker is installed. Log out and back in" | Do that once, then re-run |
| "Running as root builds a local dev cluster" | On the server, add `-e target=server`. On your machine, run it as your own user |
| "pass -e gitops_repo_token=..." or "export DOPPLER_TOKEN_..." | Pass or export the named value (see On the server) |
