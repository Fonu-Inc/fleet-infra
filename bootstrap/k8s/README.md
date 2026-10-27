# Rebuilding the dev server on kubeadm

Replaces k3s on the same machine. Everything stored in the cluster is lost (TimescaleDB, Loki, Grafana, Traccar, NATS streams, Valhalla tiles); the hosted Postgres is untouched. Assumes Debian or Ubuntu and a recent kernel.

Pinned versions: Kubernetes v1.36.5, Cilium 1.20.4, local-path-provisioner v0.0.37, metrics-server v0.9.0, Doppler operator chart 1.7.5, ArgoCD v3.5.1, Reloader v1.4.21. containerd is the 2.x line from Docker's apt repo (`containerd.io`), held with `apt-mark`.

Host nginx and fail2ban stay as they are. nginx keeps forwarding `dev-api.truckmoov.com` to `127.0.0.1:30081` (Kong) and `argocd.truckmoov.com` to `127.0.0.1:30080` (ArgoCD).

## 1. Remove k3s
Optional safety copy of ArgoCD's hand-made settings: `kubectl -n argocd get cm argocd-cm argocd-cmd-params-cm -o yaml > ~/argocd-cm-backup.yaml`

    sudo /usr/local/bin/k3s-uninstall.sh
    sudo rm -rf /etc/cni/net.d /var/lib/cni
    sudo reboot

The uninstall script removes only k3s's own firewall rules, so fail2ban and your other rules stay.

## 2. Prepare the host
Why: kubelet refuses to run with swap on, and pod networking needs these kernel modules and settings.

    sudo swapoff -a && sudo sed -i '/ swap / s/^/#/' /etc/fstab
    printf 'overlay\nbr_netfilter\n' | sudo tee /etc/modules-load.d/k8s.conf
    sudo modprobe overlay br_netfilter
    printf 'net.ipv4.ip_forward=1\nnet.bridge.bridge-nf-call-iptables=1\nnet.bridge.bridge-nf-call-ip6tables=1\n' | sudo tee /etc/sysctl.d/k8s.conf
    sudo sysctl --system

Install `containerd.io`, then use systemd cgroups (must match the kubelet setting in kubeadm-config.yaml):

    containerd config default | sudo tee /etc/containerd/config.toml
    sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
    sudo systemctl restart containerd

Install the pinned Kubernetes packages:

    sudo mkdir -p /etc/apt/keyrings
    curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.36/deb/Release.key | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
    echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.36/deb/ /' | sudo tee /etc/apt/sources.list.d/kubernetes.list
    sudo apt-get update && sudo apt-get install -y kubelet=1.36.5-* kubeadm=1.36.5-* kubectl=1.36.5-*
    sudo apt-mark hold kubelet kubeadm kubectl

## 3. Create the cluster
Why this config: keeps the old pod and service ranges (`10.42/10.43`, hardcoded in Kong and the audit settings), allows pods on the only node, makes NodePorts answer only on localhost so nobody can reach Kong or ArgoCD around nginx, and pins the service-account key type that auth's token check needs (RSA).

    sudo kubeadm init --config bootstrap/k8s/kubeadm-config.yaml
    mkdir -p ~/.kube && sudo cp /etc/kubernetes/admin.conf ~/.kube/config && sudo chown $(id -u):$(id -g) ~/.kube/config

## 4. Networking, storage, metrics
Cilium gives pods networking and enforces the NetworkPolicies. Without a working one the node stays NotReady.

    helm repo add cilium https://helm.cilium.io && helm repo update
    helm install cilium cilium/cilium --version 1.20.4 -n kube-system -f bootstrap/k8s/cilium-values.yaml
    kubectl -n kube-system rollout status ds/cilium

Storage (volumes stay Pending without a default class) and metrics (the autoscalers need them):

    kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.37/deploy/local-path-storage.yaml
    kubectl patch storageclass local-path -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
    kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.9.0/components.yaml
    kubectl -n kube-system patch deploy metrics-server --type json -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'

The last line is a dev shortcut: metrics-server skips checking the kubelet certificate on traffic inside the node.

## 5. GitOps
Push the prepared commits only now. While k3s still runs, its ArgoCD would pick up `apps/doppler-operator.yaml` and start a second Doppler operator.

    git -C <gitops repo> push origin main
    GITOPS_REPO_TOKEN=<read-only token> bootstrap/install.sh

The script installs ArgoCD and Reloader, makes ArgoCD answer on `127.0.0.1:30080`, gives it read access to this repo, creates the 8 Doppler token secrets, and applies the root app. ArgoCD then installs the Doppler operator (wave -2), the secret definitions (wave -1) and every service.

## 6. Firewall
Open 80 and 443 to everyone. Allow SSH, 6443 (Kubernetes API) and 10250 (kubelet) only from your admin addresses. Keep 2379-2380 (etcd) and NodePorts 30000-32767 closed from outside.

## 7. Check it
- `kubectl get nodes` shows Ready, and `kubectl -n argocd get applications` shows every app Synced and Healthy.
- `curl -s -o /dev/null -w '%{http_code}\n' https://dev-api.truckmoov.com/auth/me` prints 401.
- From another machine, `curl -m 5 http://<server-ip>:30081` must fail. From the server, `curl -m 5 http://127.0.0.1:30081` must answer.
- `kubectl -n truckmoov get pods` shows everything Running, including realtime, tracking and NATS (3 of 3).
- `kubectl -n truckmoov logs deploy/tracking-service | grep -i "permissions violation"` is empty.
- Run a k6 test and watch `kubectl -n truckmoov get hpa`.
- From a throwaway pod outside the allow-list, `curl fleet-service:3002` must time out.
