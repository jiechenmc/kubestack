# Homelab Stuff

A mix of Docker and Kubernetes deployments for learning and breaking things.

## Nodes

### 1x Kamrui Mini PC

- 6C/12T AMD Ryzen 5 5500U
- 16GB DDR4 RAM
- Rocky Linux 9.5

### 2x Dell Optiplex 7060

- 6C/6T Intel Core i5 8500T
- 32GB DDR4 RAM
- Rocky Linux 9.5

## Deployment

A highly available 3 node `k3s` and `kind` cluster is primarily used for exploring `Kubernetes` features such as ingress, stateful deployments, persistent storage management, etc.

<figure>
  <img src="lab.svg" alt="">
  <figcaption>Rough depiction of the setup. FluxCD is no longer used.</figcaption>
</figure>

In addition to the `k3s` and `kind` clusters, I use `Docker` compose since it is easier to maintain and allows me to focus on learning the applications.

## Kubestack

<figure>
  <img src="docs/kubestack-homelab.svg" alt="Kubestack architecture: network and ingress, apps and platform, observability, and Rook-Ceph storage on one node">
  <figcaption>LAN devices resolve <code>*.home.arpa</code> through Pi-hole to Traefik; internet traffic reaches trix through a Cloudflare tunnel; Cortex and Tempo keep their data in S3 buckets on Ceph, and ClickHouse moves logs older than 7 days there.</figcaption>
</figure>

## Applications

- Pi-hole
  - Pi-hole is a DNS and DHCP server. I use the `DNS` server to block social media when I have to study, and the `DHCP` server to assign IP to my virtual machines and `JetKVM`.
- Grafana Observability Stack
  - Grafana, Prometheus, Vector, ClickHouse
- Open Telemetry
  - Looking to make some apps implementing OTEL using Go and Python
- Jenkins

## Running the Playbook

### Preqs

1. sudo dnf -y install ansible-core
2. ansible-galaxy collection install community.general

```
ansible-playbook -i ansible/inventory.yaml ansible/site.yaml
```
