### Cilium Behaviors

1. Picks the smallest MTU on host netdevs

- This picked 1280 from `tailscale0` (`enp4s0`/`wlp3s0` are 1500), so `cilium_host`/`cilium_vxlan` got 1280 and pods got a route MTU of 1230 after VXLAN overhead
- QUIC handshake packets are 1280 bytes with don't-fragment set, so they could never leave a pod: `cloudflared` failed with `failed to dial to edge with quic: timeout: handshake did not complete in time`
- TCP was unaffected because it negotiates its segment size to fit the MTU, which hid the problem (HTTP/2 tunnels worked)
- Fix: set the MTU explicitly with `--set MTU=1500` on the Cilium Helm install (`install_cilium` in `salt/state/kubernetes.sls`), giving pods 1450
- Check: `ip link show cilium_vxlan` on the host and `ip route` inside a pod (`default via ... mtu 1450`)

2. L2 announcements answer ARP on every matching interface, and strict `rp_filter` drops the result

- The `CiliumL2AnnouncementPolicy` matches `interfaces: [^en]`, which on .245 is both `eno1` (.243, MAC `…:0e`) and `enp4s0` (.245, MAC `…:0f`), both on the same /24
- An ARP broadcast for a load-balancer IP reaches both NICs, and Cilium replies from each with that NIC's MAC (two replies ~10µs apart). The client keeps whichever wins, so the NIC it sends to is effectively random per IP and per client
- The kernel's route back to the LAN goes out `eno1` (lowest metric). Traffic that arrived on `enp4s0` failed the strict reverse-path check (`rp_filter=1`, the EL10 default) and was silently dropped as spoofed
- Symptom: from a LAN PC, `http://ceph.home.arpa/` (Traefik, .202, learned as `enp4s0`) timed out with SYNs never answered, while the dashboard LB IP (.204, learned as `eno1`) worked. DNS was fine, and everything worked from the node itself because local traffic skips the check. Cilium's `monitor --type drop` showed nothing, since the kernel did the dropping
- Fix: `rp_filter=0` on the LAN interfaces (`salt/state/network.sls`). Source-based routing doesn't help here: LB IPs aren't assigned to any interface and move between nodes, so no `from <ip>` rule matches them
- Cleaner fix: one NIC per node on the LAN (or bond them), or announce from exactly one NIC per node (`interfaces: [^eno[0-9]+$]` = `eno1` on .245, `eno2` on the others)
- Check: `nstat -az TcpExtIPReversePathFilter` (climbing = reverse-path drops), `arping -I <nic> <lb-ip>` from another host (more than one MAC = multiple NICs announcing), `ip route get <client-ip>` vs the interface the traffic arrives on

### CRI-O / overlayfs

1. A pending writeback error on the host filesystem silently blocks every new container

- CRI-O mounts container rootfs as overlayfs with `volatile`. Overlayfs refuses a volatile mount while the upper filesystem (`/var/lib/containers`, here the root XFS on NVMe) has an unseen writeback error: `overlayfs: Cannot mount volatile when upperdir has an unseen error. Sync upperdir fs to clear state.`
- The error stays pending until something calls `syncfs` on that filesystem, and nothing does in normal operation. So it lasts until a reboot or a manual sync
- Running containers are unaffected, which hid it: .249 last started a container on Nov 27 and .244 on Dec 9 (found from container `startedAt` times). The cluster ran on already-running containers for weeks. Symptoms in that time: pods stuck `Terminating` since Nov 29, mc `Pending` for 18 days, `CreateContainerError: failed to mount container ...` in the kubelet log
- It became an outage on 2026-12-17: once etcd/kube-apiserver on those nodes exited, they couldn't be recreated, and etcd lost quorum (see Ceph below)
- Fix: `sync -f /var/lib/containers/storage`. The first run returns `Input/output error` (the pending error being reported, which clears it), the second runs clean. Containers start again immediately, no reboot needed
- Root cause of the original write error unknown: no disk errors, SMART clean, XFS mounted `noquota`, no disk pressure. The logs from late Nov / early Dec were gone (in-memory journal, see Logging)
- Check: `dmesg | grep "unseen error"`, `sync -f /var/lib/containers/storage` (error = pending), and when each node last started a container (`.status.containerStatuses[].state.running.startedAt`)
- Note: the message is logged once per failed container start, so "no new messages" can just mean nothing tried to start. Confirm with `sync -f` and a container actually starting

### Ceph

1. One mon + one OSD on one node: rebooting that node takes storage away from the whole cluster

- `cluster.yaml` had `mon.count: 1`, `mgr.count: 1`, one OSD (the T-FORCE QLC SSD on .245) and `osd_pool_default_size: "1"`. Every RBD volume, CephFS mount and RGW bucket depended on .245
- 2026-12-17: .245 shut down cleanly at 21:41 and was off for 16 min, then rebooted at 23:09 (the kernel changed at both boots; nothing automated does updates or reboots, and what triggered them isn't recorded). With it down, RBD writes hung on every node (postgres on .244 stuck in `fsync` on `/dev/rbd0`, `INFO: task postgres blocked for more than 122 seconds`), and Cortex, Tempo and Loki lost their buckets
- Recovery deadlocked: after a reboot the kubelet needs the API to restart the OSD/mon pods, the API needs etcd quorum, and etcd on .244/.249 couldn't start because of the overlay error above. Nothing recovers until that loop is broken by hand (here: `sync -f` on the peers, then etcd, API, OSD in order)
- mgr and RGW pods scheduled on a broken node stay in `Init`. Cordon it and delete the pods to move them (mgr = dashboard, metrics, balancing; RGW = S3 for Cortex/Tempo/logs. Neither is in the RBD data path)
- Fixes: `mon.count: 3` / `mgr.count: 2` with `allowMultiplePerNode: false` (staged in `cluster.yaml`). For data to survive a node: an OSD on .244 and .249, then pool size 2–3. Longer term: a drive with power-loss protection instead of the QLC SSD (BlueStore slow-op warnings)
- Gotcha: the storage node is named `localhost.localdomain` in `cluster.yaml` (and as the k8s node name), so renaming .245 would orphan the OSD config
- Check: `kubectl -n rook-ceph exec deploy/rook-ceph-tools -- ceph -s`, `ceph health detail`, `ceph osd metadata 0` (which device). `ceph log last 500 cluster` holds the mon's cluster log, but it's trimmed, so it may not reach back far enough

2. Cortex can't be queried after an RGW outage until the bucket index is refreshed

- Queries fail with `bucket index is too old and the last time it was updated exceeds the allowed max staleness`
- The compactor updates the index, but if it started while RGW was down its startup cleanup failed and it waits for the next interval
- Fix (unconfirmed): restart `cortex-compactor-0` once RGW is up so its startup cleanup rewrites the index. On 2026-12-18 the restart logged a completed cleanup, but queries still failed minutes later; the queriers may need to reload the index first

### Logging

1. The journal lived only in memory, so the evidence was gone

- Rocky's journald kept logs in `/run/log/journal` (no `/var/log/journal`) with a size cap. Rebooting .245 erased everything from before the reboot, and thousands of overlay error lines pushed older entries out on .244/.249 (their journals only reached back a few hours)
- The old `otel-logs` collector shipped only pod logs (`/var/log/pods`) to Loki, never kernel/kubelet/CRI-O logs, and Loki's 14 days wouldn't have reached Nov 27 anyway. It also kept its chunks in RGW, so it went down with Ceph
- Fixes: `salt/state/journald.sls` (`Storage=persistent`, `SystemMaxUse=1G`) and the Vector DaemonSet, which ships journald and pod logs to ClickHouse (1 year, last 7 days on a local PVC; Vector buffers up to 1 GiB per node on disk while ClickHouse is unreachable)
- Local Prometheus only had data since its last restart; the history is in Cortex
