# Networking Cheatsheet

> Mastering k3s Course | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [Service Types Reference](#service-types-reference)
- [kubectl for Services & Endpoints](#kubectl-for-services--endpoints)
- [Port-Forward Patterns](#port-forward-patterns)
- [Flannel / CNI Status](#flannel--cni-status)
- [DNS Testing](#dns-testing)
- [Traefik IngressRoute Templates](#traefik-ingressroute-templates)
- [NetworkPolicy Templates](#networkpolicy-templates)
- [Netshoot One-liners](#netshoot-one-liners)
- [iptables Inspection](#iptables-inspection)

---

> Placeholders are in UPPERCASE (for example `POD`, `NAME`, `NAMESPACE`): replace them with real values before you run a command.

## Service Types Reference

| Type | Cluster Access | External Access | Use Case |
|------|---------------|-----------------|----------|
| `ClusterIP` | Yes (cluster DNS) | No | Internal microservices |
| `NodePort` | Yes | Yes (node IP + port 30000-32767) | Dev/test, no load balancer |
| `LoadBalancer` | Yes | Yes (external IP via cloud or Klipper) | Production external access |
| `ExternalName` | Yes (CNAME) | No | Alias to external DNS name |
| `ClusterIP` with `clusterIP: None` ("headless") | Yes (DNS → pod IPs) | No | StatefulSets, direct pod addressing |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## kubectl for Services & Endpoints

```bash
# List services
kubectl get svc
kubectl get svc -A -o wide

# Service details (includes selectors and ports)
kubectl describe svc NAME

# Get endpoints (backing pod IPs)
kubectl get endpoints NAME
kubectl get ep NAME -o yaml

# Check if service has endpoints
kubectl get ep NAME -o jsonpath='{.subsets}'

# List all services with their types
kubectl get svc -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,TYPE:.spec.type,CLUSTER-IP:.spec.clusterIP,EXTERNAL-IP:.status.loadBalancer.ingress[0].ip,PORT:.spec.ports[0].port'

# Get NodePort
kubectl get svc NAME -o jsonpath='{.spec.ports[0].nodePort}'

# Watch service external IP assignment
kubectl get svc NAME -w
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Port-Forward Patterns

```bash
# Forward local port to pod
kubectl port-forward pod/NAME LOCAL:POD

# Forward to deployment (picks ONE pod; traffic is not load balanced)
kubectl port-forward deploy/NAME 8080:80

# Forward to service
kubectl port-forward svc/NAME 8080:80

# Bind to all interfaces (accessible from network)
kubectl port-forward svc/NAME 8080:80 --address=0.0.0.0

# Background port-forward
kubectl port-forward svc/grafana 3000:80 -n monitoring &
PF_PID=$!
# ... do work ...
kill $PF_PID

# Common port-forwards
kubectl port-forward svc/kube-prometheus-stack-grafana 3000:80 -n monitoring
kubectl port-forward svc/kube-prometheus-stack-prometheus 9090:9090 -n monitoring
kubectl port-forward svc/argocd-server 8080:443 -n argocd
kubectl port-forward svc/longhorn-frontend 8000:80 -n longhorn-system
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Flannel / CNI Status

```bash
# Flannel is embedded in k3s: no kube-flannel namespace, pods, DaemonSet or ConfigMap.
# Its logs are in the k3s journal (k3s-agent on agent nodes)
sudo journalctl -u k3s --since "-1h" | grep -i flannel

# Flannel subnet lease and MTU for this node
cat /run/flannel/subnet.env

# Flannel backend and network config
sudo cat /var/lib/rancher/k3s/agent/etc/flannel/net-conf.json

# CNI config on node (k3s path, not /etc/cni/net.d)
sudo ls /var/lib/rancher/k3s/agent/etc/cni/net.d/
sudo cat /var/lib/rancher/k3s/agent/etc/cni/net.d/10-flannel.conflist

# Pod CIDR per node
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.podCIDR}{"\n"}{end}'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## DNS Testing

```bash
# Test DNS from a debug pod
kubectl run dns-test --image=busybox:1.38 -it --rm -- nslookup kubernetes
kubectl run dns-test --image=busybox:1.38 -it --rm -- nslookup SERVICE.NAMESPACE.svc.cluster.local

# Test with netshoot
kubectl run netshoot --image=nicolaka/netshoot:v0.17 -it --rm -- dig kubernetes.default.svc.cluster.local

# Test DNS from inside existing pod
kubectl exec -it POD -- nslookup SERVICE
kubectl exec -it POD -- cat /etc/resolv.conf

# Check CoreDNS pods
kubectl get pods -n kube-system -l k8s-app=kube-dns
kubectl logs -n kube-system -l k8s-app=kube-dns

# Check CoreDNS config
kubectl get cm -n kube-system coredns -o yaml

# Test service DNS resolution patterns
# SERVICE                              (same namespace)
# SERVICE.NAMESPACE                  (cross-namespace)
# SERVICE.NAMESPACE.svc              (explicit svc)
# SERVICE.NAMESPACE.svc.cluster.local  (FQDN)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Traefik IngressRoute Templates

```yaml
# Basic IngressRoute (Traefik v3)
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: my-app
  namespace: default
spec:
  entryPoints:
    - web          # HTTP (port 80)
    - websecure    # HTTPS (port 443)
  routes:
    - match: Host(`app.example.com`)
      kind: Rule
      services:
        - name: my-service
          port: 80
  tls:
    secretName: app-example-com-tls   # Secret issued by cert-manager (k3s Traefik has no certResolver configured)
```

```yaml
# IngressRoute with path prefix and middleware
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: my-app-api
  namespace: default
spec:
  entryPoints:
    - websecure
  routes:
    - match: Host(`app.example.com`) && PathPrefix(`/api`)
      kind: Rule
      middlewares:
        - name: strip-prefix
      services:
        - name: api-service
          port: 8080
  tls: {}
---
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: strip-prefix
  namespace: default
spec:
  stripPrefix:
    prefixes:
      - /api
```

```yaml
# Standard Kubernetes Ingress (also works with Traefik)
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: my-app
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: websecure
    traefik.ingress.kubernetes.io/router.tls: "true"
spec:
  ingressClassName: traefik
  rules:
    - host: app.example.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: my-service
                port:
                  number: 80
  tls:
    - hosts:
        - app.example.com
      secretName: app-tls-secret
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## NetworkPolicy Templates

```yaml
# Default deny-all ingress
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: production
spec:
  podSelector: {}
  policyTypes:
    - Ingress
```

```yaml
# Default deny-all (ingress + egress)
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-all
  namespace: production
spec:
  podSelector: {}
  policyTypes:
    - Ingress
    - Egress
```

```yaml
# Allow specific ingress from namespace + label
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-frontend-to-backend
  namespace: production
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: production   # set automatically on every namespace
          podSelector:
            matchLabels:
              app: frontend
      ports:
        - protocol: TCP
          port: 8080
```

```yaml
# Allow DNS egress (required if default-deny-egress)
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns-egress
  namespace: production
spec:
  podSelector: {}
  policyTypes:
    - Egress
  egress:
    - ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Netshoot One-liners

```bash
# Launch netshoot debug pod
kubectl run netshoot --image=nicolaka/netshoot:v0.17 -it --rm

# Inside netshoot:
# Test TCP connectivity
nc -zv SERVICE PORT

# HTTP test
curl -v http://SERVICE.NAMESPACE.svc.cluster.local

# DNS lookup
dig SERVICE.NAMESPACE.svc.cluster.local
nslookup SERVICE

# Trace route
traceroute IP

# TCP dump
tcpdump -i any port 80 -n

# Check listening ports
ss -tlnp
netstat -tlnp

# Bandwidth test (with iperf3 server on other end)
iperf3 -c SERVER_IP

# Run as specific service account
kubectl run netshoot --image=nicolaka/netshoot:v0.17 -it --rm \
  --overrides='{"spec":{"serviceAccountName":"mysa"}}'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## iptables Inspection

```bash
# List all rules
sudo iptables -L -n -v

# List NAT rules (ClusterIP/NodePort/LoadBalancer)
sudo iptables -t nat -L -n -v

# List KUBE-SERVICES chain (ClusterIP entries)
sudo iptables -t nat -L KUBE-SERVICES -n -v

# List rules for specific service
sudo iptables -t nat -L KUBE-SERVICES -n -v | grep CLUSTERIP

# Show FORWARD chain (inter-pod routing)
sudo iptables -L FORWARD -n -v

# IPVS mode inspection (if using kube-proxy IPVS mode)
sudo ipvsadm -Ln
sudo ipvsadm -Ln --stats

# Check conntrack table
sudo conntrack -L
sudo conntrack -L | grep IP

# Count connections per state
sudo ss -s

# Show all active connections
sudo ss -tnp
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---
*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*
