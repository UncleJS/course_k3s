# Network Debugging
> Module 15 · Lesson 04 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
1. [Network Troubleshooting Flowchart](#network-troubleshooting-flowchart)
2. [DNS Debugging In-Cluster](#dns-debugging-in-cluster)
   - [Basic DNS Resolution Test](#basic-dns-resolution-test)
   - [DNS with dig (more detail)](#dns-with-dig-more-detail)
   - [DNS Service Name Formats](#dns-service-name-formats)
   - [Check CoreDNS Configuration](#check-coredns-configuration)
3. [Connectivity Testing with netshoot and busybox](#connectivity-testing-with-netshoot-and-busybox)
   - [netshoot — All-in-one Network Debug Image](#netshoot--all-in-one-network-debug-image)
   - [busybox — Lightweight Testing](#busybox--lightweight-testing)
4. [Checking Flannel CNI State](#checking-flannel-cni-state)
   - [MTU Issues](#mtu-issues)
5. [Service Endpoint Debugging](#service-endpoint-debugging)
   - [EndpointSlices (Kubernetes 1.21+)](#endpointslices-kubernetes-121)
   - [Test Service Cluster IP Directly](#test-service-cluster-ip-directly)
6. [Traefik Routing Debug](#traefik-routing-debug)
   - [Check Traefik Status](#check-traefik-status)
   - [Inspect Traefik Configuration](#inspect-traefik-configuration)
   - [Debug Routing Issues](#debug-routing-issues)
7. [iptables / nftables Rules Inspection](#iptables--nftables-rules-inspection)
   - [Checking Conntrack](#checking-conntrack)
8. [Checking kube-proxy and Flannel Logs](#checking-kube-proxy-and-flannel-logs)
9. [Common Network Problems](#common-network-problems)
   - [Pod-to-Pod Connectivity Failure](#pod-to-pod-connectivity-failure)
   - [Pod-to-Service Connectivity Failure](#pod-to-service-connectivity-failure)
   - [External DNS Resolution Failure](#external-dns-resolution-failure)
   - [High Latency / Packet Loss](#high-latency--packet-loss)
10. [Further Reading](#further-reading)

---

## Network Troubleshooting Flowchart

```mermaid
flowchart TD
    Start([Network issue reported]) --> Classify{"What is failing?"}

    Classify -->|Pod cannot reach another pod| PP[Pod-to-Pod]
    Classify -->|Pod cannot reach a Service| PS[Pod-to-Service]
    Classify -->|Service not reachable from outside| EXT[External Access]
    Classify -->|DNS not resolving| DNS[DNS Issue]

    PP --> PP1[Check both pods are Running]
    PP1 --> PP2["kubectl exec pod-a -- ping <pod-b-ip>"]
    PP2 --> PP3{"Ping works?"}
    PP3 -->|Yes| PP4["Check app-level connection / port"]
    PP3 -->|No| PP5[Check Flannel CNI logs and state]
    PP5 --> PP6[Check node-to-node network connectivity]

    PS --> PS1["kubectl get endpoints <svc>"]
    PS1 --> PS2{"Endpoints populated?"}
    PS2 -->|No| PS3["Fix selector / labels mismatch"]
    PS2 -->|Yes| PS4[Check kube-proxy iptables or IPVS rules on node]
    PS4 --> PS5["kubectl exec -- curl <svc-cluster-ip>"]

    EXT --> EXT1[kubectl get ingress kubectl get svc]
    EXT1 --> EXT2[Check Traefik logs and IngressRoute]
    EXT2 --> EXT3[Check TLS certificate and host header]

    DNS --> DNS1["kubectl exec -- nslookup <svc>"]
    DNS1 --> DNS2{"Returns NXDOMAIN?"}
    DNS2 -->|Yes| DNS3[Check CoreDNS pods and ConfigMap]
    DNS2 -->|Timeout| DNS4[Check network to CoreDNS ClusterIP]

    style Start fill:#cce5ff,stroke:#004085
    style PP5 fill:#f8d7da,stroke:#dc3545
    style PS3 fill:#fff3cd,stroke:#ffc107
    style DNS3 fill:#fff3cd,stroke:#ffc107
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## DNS Debugging In-Cluster

### Basic DNS Resolution Test

```bash
# Quick DNS test — should return the cluster IP of the kubernetes service
kubectl run dns-test --rm -it --restart=Never \
  --image=busybox:1.38 \
  -- nslookup kubernetes.default.svc.cluster.local

# Expected output:
# Server:    10.43.0.10
# Address 1: 10.43.0.10 kube-dns.kube-system.svc.cluster.local
# Name:      kubernetes.default.svc.cluster.local
# Address 1: 10.43.0.1
```

### DNS with dig (more detail)

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

kubectl run dns-test --rm -it --restart=Never \
  --image=nicolaka/netshoot:v0.17 \
  -- dig kubernetes.default.svc.cluster.local

# Short answer only
kubectl run dns-test --rm -it --restart=Never \
  --image=nicolaka/netshoot:v0.17 \
  -- dig +short kubernetes.default.svc.cluster.local

# Full DNS trace (to see which server responds)
kubectl run dns-test --rm -it --restart=Never \
  --image=nicolaka/netshoot:v0.17 \
  -- dig +trace kubernetes.default.svc.cluster.local

# Test from inside an existing pod
kubectl exec "${POD}" -- nslookup my-service.my-namespace.svc.cluster.local
kubectl exec "${POD}" -- nslookup my-service   # short name (same namespace)
```

### DNS Service Name Formats

| Format | Resolves To | Notes |
|---|---|---|
| `my-service` | Service in same namespace | Only works from pods in the same namespace |
| `my-service.my-namespace` | Service in specific namespace | Works across namespaces |
| `my-service.my-namespace.svc` | Same as above | More explicit |
| `my-service.my-namespace.svc.cluster.local` | FQDN | Most explicit; always works |

### Check CoreDNS Configuration

```bash
# View CoreDNS ConfigMap
kubectl get configmap coredns -n kube-system -o yaml

# View CoreDNS pod logs
kubectl logs -n kube-system -l k8s-app=kube-dns --tail=50

# Check CoreDNS metrics (if Prometheus is running)
kubectl port-forward -n kube-system svc/kube-dns 9153:9153 >/dev/null & PF_PID=$!
sleep 3
curl -s localhost:9153/metrics | grep coredns_dns_requests_total
kill "$PF_PID"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Connectivity Testing with netshoot and busybox

### netshoot — All-in-one Network Debug Image

`nicolaka/netshoot:v0.17` includes: `curl`, `wget`, `nmap`, `tcpdump`, `iperf3`, `dig`, `netstat`, `ss`,
`traceroute`, `mtr`, `ping`, `iptables`, `conntrack`, and many more.

```bash
# One-shot interactive session
kubectl run netshoot --rm -it --restart=Never \
  --image=nicolaka/netshoot:v0.17 \
  -- /bin/bash

# Test HTTP connectivity to a service
curl -v http://my-service.my-namespace.svc.cluster.local:8080/healthz

# Test TCP connectivity (without HTTP)
nc -zv my-service.my-namespace.svc.cluster.local 5432

# TCP port scan
nmap -p 80,443,8080 my-service.my-namespace.svc.cluster.local

# Bandwidth test between pods (requires iperf3 server in target)
iperf3 -c my-iperf-server.my-namespace.svc.cluster.local

# Trace the network path to the target
mtr --report my-service.my-namespace.svc.cluster.local

# Capture packets (tcpdump — requires hostNetwork or netadmin cap)
# (each runs until Ctrl-C; run them one at a time)
tcpdump -i any -n host 10.43.1.5
tcpdump -i any -n port 80 -w /tmp/capture.pcap

# Show current connections
ss -tulnp
netstat -an | grep ESTABLISHED
```

### busybox — Lightweight Testing

```bash
kubectl run busybox-test --rm -it --restart=Never \
  --image=busybox:1.38 \
  -- /bin/sh

# Inside busybox:
wget -qO- http://my-service.my-namespace.svc.cluster.local/
ping -c3 my-service
nslookup my-service.my-namespace.svc.cluster.local
telnet my-service 8080   # test TCP connection
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Checking Flannel CNI State

k3s uses Flannel as its default CNI (Container Network Interface). Flannel provides pod-to-pod
networking across nodes using a VXLAN overlay.

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself
# Set these to your own values first (or export them once in your shell):
POD_ON_NODE_1="${POD_ON_NODE_1:-REPLACE_ME}"
POD_IP_ON_NODE_2="${POD_IP_ON_NODE_2:-REPLACE_ME}"
[ "$POD_ON_NODE_1" != REPLACE_ME ] && [ "$POD_IP_ON_NODE_2" != REPLACE_ME ] || echo "set POD_ON_NODE_1 POD_IP_ON_NODE_2 first"

# Flannel is embedded in the k3s process: there is no flannel pod or DaemonSet.
# Its logs are in the k3s journal (k3s-agent on agent nodes)
sudo journalctl -u k3s --since "-1h" | grep -i flannel

# Check the flannel network configuration on the node
cat /run/flannel/subnet.env
# FLANNEL_NETWORK=10.42.0.0/16
# FLANNEL_SUBNET=10.42.1.0/24
# FLANNEL_MTU=1450
# FLANNEL_IPMASQ=true

# Inspect the VXLAN interface
ip link show flannel.1
ip route show | grep flannel
ip route show | grep 10.42

# Check the flannel configuration
cat /var/lib/rancher/k3s/agent/etc/flannel/net-conf.json

# View the node's pod CIDR assignment
kubectl get node "${NODE}" \
  -o jsonpath='{.spec.podCIDR}'

# Cross-node flannel connectivity test
# From pod on node-1, ping a pod IP on node-2:
kubectl exec "${POD_ON_NODE_1}" -- ping -c3 "${POD_IP_ON_NODE_2}"
```

### MTU Issues

MTU mismatches are a common cause of intermittent connectivity failures (large packets drop):

```bash
# Set these to your own values first (or export them once in your shell):
POD_IP="${POD_IP:-REPLACE_ME}"
[ "$POD_IP" != REPLACE_ME ] || echo "set POD_IP first"

# Check effective MTU on flannel interface
ip link show flannel.1 | grep mtu

# Default: VXLAN overhead reduces MTU by 50 bytes
# Physical NIC MTU 1500 → VXLAN MTU 1450 → Flannel flannel.1 MTU 1450

# Test with a large packet
ping -c3 -M do -s 1400 "${POD_IP}"  # 1400 bytes + 28 header = 1428
```

**Fix:** flannel takes its MTU from the interface it uses (minus 50 for VXLAN). Point flannel at the right NIC with a config drop-in, then restart k3s (k3s-agent on agent nodes). If the NIC itself has the wrong MTU, fix it in the host network configuration first. Run this only if you diagnosed an MTU problem: it restarts k3s. Rocky/RHEL names NICs `ens*`/`enp*`, not `eth0`, so the block uses the interface of the default route. It does nothing until you set `FIX_MTU=yes` in its first line, and it only sets the interface: the flannel backend you chose in Module 02 stays as it is.

```bash
( FIX_MTU=REPLACE_ME   # set to yes only if you diagnosed an MTU problem (restarts k3s)
[ "$FIX_MTU" = yes ] || { echo "Skipped: set FIX_MTU=yes"; exit 0; }
IFACE=$(ip -o route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}')
echo "Using interface: ${IFACE:-NONE}"
[ -n "$IFACE" ] && ip link show "$IFACE" >/dev/null || { echo "no default-route interface found: nothing changed"; exit 0; }
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
printf 'flannel-iface: %s\n' "$IFACE" | \
  sudo tee /etc/rancher/k3s/config.yaml.d/60-flannel.yaml
sudo systemctl restart k3s
)
```

To undo it, remove the drop-in and restart k3s:

```bash
( FIX_MTU=REPLACE_ME   # set to yes to remove the 60-flannel.yaml drop-in (restarts k3s)
[ "$FIX_MTU" = yes ] || { echo "Skipped: set FIX_MTU=yes"; exit 0; }
sudo test -f /etc/rancher/k3s/config.yaml.d/60-flannel.yaml || { echo "no 60-flannel.yaml drop-in: nothing to undo"; exit 0; }
sudo rm -f /etc/rancher/k3s/config.yaml.d/60-flannel.yaml
sudo systemctl restart k3s
)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Service Endpoint Debugging

A Kubernetes Service routes traffic to pods via Endpoints. If endpoints are empty, no traffic
reaches any pod.

```bash
command -v jq >/dev/null || sudo dnf install -y jq   # jq is used below
# List services and their cluster IPs
kubectl get svc -n my-app

# Check endpoints for a service
kubectl get endpoints my-service -n my-app

# Example output (healthy):
# NAME         ENDPOINTS                         AGE
# my-service   10.42.1.5:8080,10.42.2.3:8080    5d

# Example output (broken — no endpoints):
# NAME         ENDPOINTS   AGE
# my-service   <none>      5d

# Diagnose missing endpoints
kubectl describe endpoints my-service -n my-app

# Check if the service selector matches any pods
kubectl get svc my-service -n my-app \
  -o jsonpath='{.spec.selector}' | jq .
# e.g. {"app":"my-api"}

kubectl get pods -n my-app -l app=my-api
# If no pods are returned, the labels don't match

# Fix: correct the service selector or pod labels. kubectl edit opens an
# editor, so run it on its own:
#   kubectl edit svc my-service -n my-app
```

### EndpointSlices (Kubernetes 1.21+)

```bash
# Set these to your own values first (or export them once in your shell):
NAME="${NAME:-REPLACE_ME}"
[ "$NAME" != REPLACE_ME ] || echo "set NAME first"

# k3s uses EndpointSlices by default
kubectl get endpointslices -n my-app
kubectl describe endpointslice "${NAME}" -n my-app
```

### Test Service Cluster IP Directly

```bash
# Set these to your own values first (or export them once in your shell):
ANY_POD="${ANY_POD:-REPLACE_ME}"
[ "$ANY_POD" != REPLACE_ME ] || echo "set ANY_POD first"

# From inside a pod in the same cluster:
kubectl exec "${ANY_POD}" -- curl -v http://10.43.XXX.XXX:80/

# Resolve the cluster IP
kubectl get svc my-service -n my-app \
  -o jsonpath='{.spec.clusterIP}'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Traefik Routing Debug

k3s bundles Traefik as its default ingress controller.

### Check Traefik Status

```bash
# Traefik runs in the kube-system namespace
kubectl get pods -n kube-system -l app.kubernetes.io/name=traefik

# View Traefik logs
kubectl logs -n kube-system -l app.kubernetes.io/name=traefik --tail=100

# Follow logs while making requests (Ctrl+C to stop). Run it on its own:
#   kubectl logs -n kube-system -l app.kubernetes.io/name=traefik -f
```

### Inspect Traefik Configuration

```bash
# View the Traefik dashboard (port-forward)
# The traefik Service exposes only 80/443; the dashboard/API entrypoint (8080) is on the pod.
# The dashboard must be enabled first (see Module 07, ingressRoute.dashboard.enabled).
kubectl port-forward -n kube-system deploy/traefik 8080:8080 >/dev/null & PF_PID=$!
sleep 3
curl -s -o /dev/null -w "dashboard: HTTP %{http_code}\n" http://localhost:8080/dashboard/
kill "$PF_PID"
# To browse http://localhost:8080/dashboard/, run the port-forward on its own
# (without the &) and stop it with Ctrl+C.

# List all IngressRoutes
kubectl get ingressroutes -A
kubectl get ingress -A

# Describe a specific Ingress
kubectl describe ingress my-ingress -n my-app

# Check if the Traefik middleware is applied correctly
kubectl get middlewares -A
kubectl describe middleware my-middleware -n my-app
```

### Debug Routing Issues

```bash
# Set these to your own values first (or export them once in your shell):
NODE_IP="${NODE_IP:-REPLACE_ME}"
[ "$NODE_IP" != REPLACE_ME ] || echo "set NODE_IP first"

# Test external routing
curl -v -H "Host: my-app.example.com" http://"${NODE_IP}"/api/v1/health

# Check TLS certificate
openssl s_client -connect my-app.example.com:443 -servername my-app.example.com \
  </dev/null 2>/dev/null | openssl x509 -noout -dates

# Check if Traefik picked up the IngressRoute (via dashboard or API)
kubectl port-forward -n kube-system deploy/traefik 8080:8080 >/dev/null & PF_PID=$!
sleep 3
curl -s http://localhost:8080/api/rawdata | jq '.routers | keys[]'
kill "$PF_PID"

# Traefik access log (if enabled)
kubectl logs -n kube-system -l app.kubernetes.io/name=traefik | grep 404
kubectl logs -n kube-system -l app.kubernetes.io/name=traefik | grep 502
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## iptables / nftables Rules Inspection

kube-proxy (or the kube-proxy-free mode in k3s) programs iptables rules to implement Service
ClusterIP routing. Inspecting these rules can reveal broken DNAT entries.

```bash
# List all iptables rules (run on the node)
sudo iptables -t nat -L -n -v

# List only the KUBE-SERVICES chain (service ClusterIP rules)
sudo iptables -t nat -L KUBE-SERVICES -n -v

# Find rules for a specific ClusterIP
CLUSTER_IP=$(kubectl get svc my-service -n my-app -o jsonpath='{.spec.clusterIP}')
sudo iptables -t nat -L -n -v | grep "${CLUSTER_IP}"

# For nftables (some newer OS versions)
sudo nft list ruleset | grep -A5 "kube-"

# Flush and reload (CAUTION — this will break existing connections temporarily)
# Only do this if you are sure the rules are corrupt:
# sudo iptables -t nat -F KUBE-SERVICES
# sudo systemctl restart k3s
```

### Checking Conntrack

```bash
# Set these to your own values first (or export them once in your shell):
CLUSTER_IP="${CLUSTER_IP:-REPLACE_ME}"
[ "$CLUSTER_IP" != REPLACE_ME ] || echo "set CLUSTER_IP first"

# conntrack is not installed by default: sudo dnf install -y conntrack-tools
# Show established connections through the service
sudo conntrack -L -p tcp | grep "${CLUSTER_IP}"

# Show connection tracking stats
sudo conntrack -S

# Clear conntrack table (CAUTION — drops all existing connections)
# sudo conntrack -F
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Checking kube-proxy and Flannel Logs

k3s does not run a separate kube-proxy binary. Service routing is handled internally by the k3s
process using iptables.

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself

# k3s logs contain both Flannel and service routing logs
sudo journalctl -u k3s | grep -i flannel
sudo journalctl -u k3s | grep -i "proxy\|iptables\|service"

# On agent nodes:
sudo journalctl -u k3s-agent | grep -i flannel

# Check the Flannel subnet configuration
cat /run/flannel/subnet.env

# Check node annotations for VTEP information
kubectl get node "${NODE}" -o jsonpath='{.metadata.annotations}' | jq .
# Look for: flannel.alpha.coreos.com/public-ip
#           flannel.alpha.coreos.com/backend-data
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Network Problems

### Pod-to-Pod Connectivity Failure

```bash
# Set these to your own values first (or export them once in your shell):
POD_B_IP="${POD_B_IP:-REPLACE_ME}"
NODE_2_IP="${NODE_2_IP:-REPLACE_ME}"
CLUSTER_CIDR="${CLUSTER_CIDR:-REPLACE_ME}"
[ "$POD_B_IP" != REPLACE_ME ] && [ "$NODE_2_IP" != REPLACE_ME ] && [ "$CLUSTER_CIDR" != REPLACE_ME ] || echo "set POD_B_IP NODE_2_IP CLUSTER_CIDR first"

# Symptoms: ping/curl between pods on different nodes fails
# Diagnosis:
kubectl get pods -o wide    # Note pod IPs and nodes

# Test from pod-a to pod-b's IP
kubectl exec pod-a -- ping -c3 "${POD_B_IP}"

# Check if node-to-node traffic is blocked (firewall/security groups)
# From node-1, try to reach the VXLAN port on node-2:
curl telnet://"${NODE_2_IP}":8472    # VXLAN UDP port (use nc -zu instead)
nc -zu "${NODE_2_IP}" 8472

# Fix: open UDP 8472 between all cluster nodes (VXLAN)
# AWS Security Group: UDP 8472 from the cluster CIDR
# UFW: sudo ufw allow from $CLUSTER_CIDR to any port 8472 proto udp
```

### Pod-to-Service Connectivity Failure

```bash
# Set these to your own values first (or export them once in your shell):
CLUSTER_IP="${CLUSTER_IP:-REPLACE_ME}"
if [ "$CLUSTER_IP" = REPLACE_ME ]; then
  echo "set CLUSTER_IP first"
else
  # Symptoms: curl http://my-service fails; endpoint IPs work directly
  # Diagnosis:
  kubectl get endpoints my-service -n my-app
  # Check for <none>

  # If endpoints exist but ClusterIP doesn't work:
  # iptables rules may be stale — check on the node:
  sudo iptables -t nat -L KUBE-SERVICES -n -v | grep "${CLUSTER_IP}"

  # Fix: restart k3s to re-sync iptables
  sudo systemctl restart k3s
fi
```

### External DNS Resolution Failure

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
if [ "$POD" = REPLACE_ME ]; then
  echo "set POD first"
else
  # Symptoms: pods can reach internal services but not external hostnames
  # e.g. curl https://api.example.com fails with "Temporary failure in name resolution"

  # Check CoreDNS forwards to upstream DNS
  kubectl get configmap coredns -n kube-system -o yaml
  # Look for: forward . 8.8.8.8 (or your upstream resolver)

  # Test external DNS from inside a pod
  kubectl exec "${POD}" -- nslookup google.com

  # Check if the node has external DNS working (run on the node):
  nslookup google.com

  # Fix: CoreDNS forwards to the node's /etc/resolv.conf. k3s manages the
  # "coredns" ConfigMap and reverts edits to it, so fix the node's DNS instead,
  # or point k3s at another file with the resolv-conf setting in config.yaml
  # (see Module 04, Lesson 03). Then restart CoreDNS:
  kubectl rollout restart deployment/coredns -n kube-system
fi
```

### High Latency / Packet Loss

```bash
# Set these to your own values first (or export them once in your shell):
POD_IP="${POD_IP:-REPLACE_ME}"
IPERF_SERVER_POD_IP="${IPERF_SERVER_POD_IP:-REPLACE_ME}"
[ "$POD_IP" != REPLACE_ME ] && [ "$IPERF_SERVER_POD_IP" != REPLACE_ME ] || echo "set POD_IP IPERF_SERVER_POD_IP first"

# Run a latency test between pods
kubectl run latency-test --rm -it --restart=Never \
  --image=nicolaka/netshoot:v0.17 \
  -- mtr --report --report-cycles=10 "${POD_IP}"

# Run iperf3 bandwidth test
# First, start iperf3 server in a pod:
kubectl run iperf-server --rm -it --restart=Never \
  --image=nicolaka/netshoot:v0.17 \
  -- iperf3 -s

# From another pod, run the client:
kubectl run iperf-client --rm -it --restart=Never \
  --image=nicolaka/netshoot:v0.17 \
  -- iperf3 -c "${IPERF_SERVER_POD_IP}" -t 10

# Typical intra-node bandwidth: 5–10 Gbps
# Typical inter-node bandwidth: depends on physical NIC (1–25 Gbps)
# Inter-node VXLAN overhead: ~50 bytes per packet
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Kubernetes — Debug Services](https://kubernetes.io/docs/tasks/debug/debug-application/debug-service/)
- [Kubernetes — DNS Debugging Resolution](https://kubernetes.io/docs/tasks/administer-cluster/dns-debugging-resolution/)
- [k3s — Networking Services](https://docs.k3s.io/networking/networking-services)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*
