# kubestack

Homelab Kubernetes cluster (kubeadm, 3 control-plane nodes, Cilium, CRI-O, Rook-Ceph). Salt bootstraps the
nodes, Cilium and Argo CD; Argo CD syncs everything else from this repo. Read `notes.md` before debugging:
it has past incidents with causes, fixes and checks. Add to it after a new one.

## Making changes

- Pushing to `main` deploys: Argo CD auto-syncs with self-heal, so manual edits to synced resources get
  reverted. To sync now: `kubectl -n argocd annotate applications.argoproj.io <app> argocd.argoproj.io/refresh=normal --overwrite`
- `kubernetes/argocd/apps/*.yaml`: one Application per app. `kubernetes/helm/<chart>`: vendored charts; only
  edit `values-kubestack.yaml` (and `values-events.yaml`), never the chart. `kubernetes/infrastructure`,
  `kubernetes/manifests`: plain manifests. `salt/`: node state, applied at boot and nightly at 00:00
- Removing an app file from git does not delete its resources (the apps have no finalizer); clean up by hand
- Secrets come from Infisical (`InfisicalSecret` resources). Never commit or print secret values
- Check before pushing: `helm template <release> kubernetes/helm/<chart> -f .../values-kubestack.yaml`

## Nodes

| IP (10.144.138.x) | Name | Notes |
|---|---|---|
| .245 | `localhost.localdomain` | the only Ceph OSD: if it is down, all storage is. Don't rename it, the OSD config uses the name |
| .244 | `optiplex-cncv9t2-16gb` | |
| .249 | `optiplex-cnjn9t2-32gb` | |

## Where to look

Timestamps are UTC everywhere; the nodes' local time is America/Chicago.

**Logs and events**: ClickHouse, table `logs.logs`, 365 days. Columns: `timestamp, source, host, namespace,
pod, container, service, stream, level, message, trace_id`. `source` is:
- `pod`: container output
- `journald`: node logs (kubelet, crio, kernel, salt-highstate); `service` is the unit, `namespace` is empty
- `event`: Kubernetes events; `stream` is the reason

Levels are `debug, info, warn, error, fatal`. Pod logs before 2026-12-19 08:33 have an empty level.

```sh
ch() { kubectl -n logging exec clickhouse-0 -- clickhouse-client -q "$1"; }
# errors by service
ch "select namespace, service, count() c from logs.logs where timestamp > now() - interval 1 hour and level in ('error','fatal') group by all order by c desc limit 20"
# one pod
ch "select timestamp, level, message from logs.logs where namespace = 'cortex' and pod like 'cortex-querier%' and timestamp > now() - interval 1 hour order by timestamp desc limit 50"
# everything that happened around an incident: events and node logs
ch "select timestamp, source, host, namespace, level, substring(message,1,200) from logs.logs where source in ('event','journald') and timestamp between '2026-12-19 08:16:00' and '2026-12-19 08:18:00' order by timestamp limit 100"
```

**Metrics**: Cortex (30 days), PromQL. ClusterIPs are reachable from the nodes; `*.svc` names are not.

```sh
IP=$(kubectl -n cortex get svc cortex-nginx -o jsonpath='{.spec.clusterIP}')
curl -sG http://$IP/prometheus/api/v1/query --data-urlencode 'query=topk(10, increase(kube_pod_container_status_restarts_total[1d]))'
```

**Traces**: Tempo, TraceQL. `trace_id` in `logs.logs` joins the two.

```sh
IP=$(kubectl -n tracing get svc tempo -o jsonpath='{.spec.clusterIP}')
curl -sG http://$IP:3200/api/search --data-urlencode 'q={ status = error }' -d limit=20
```

**Profiles**: Pyroscope (namespace `profiling`). **Dashboards**: Grafana, http://grafana.home.arpa
(`/d/logs`, `/d/pod-overview`), from `kubernetes/infrastructure/grafana/dashboards`.

**Ceph**: `kubectl -n rook-ceph exec deploy/rook-ceph-tools -- ceph -s`. `radosgw-admin` needs
`--rgw-realm=objectstore --rgw-zonegroup=objectstore --rgw-zone=objectstore`; without them it looks at an
empty default zone and lists no buckets.

## Traps

- The pipelines share failure points: ClickHouse, Cortex and Tempo all keep data on Ceph (.245). Vector
  buffers up to 1 GiB per node while ClickHouse is down, so recent logs may arrive late
- Cortex answering some queries with 500 `empty ring`: queriers split off from the ring. Compare
  `http://<pod-ip>:8080/memberlist` between pods; restarting `deploy/cortex-querier` fixes it
- A very noisy log source may be the symptom of something recent. Check its rate over time before dropping it
- ClickHouse config is mounted with `subPath`: changes need a pod restart. Schema changes are applied by
  hand (see the top of `kubernetes/infrastructure/logging/clickhouse.yaml`)
- A new app never appears after a push: the root app syncs in waves and waits for each app to be healthy.
  Any Ceph warning (e.g. `MON_DISK_LOW`) makes `ceph-cluster` Degraded and blocks every later wave. Fix the
  warning (`ceph health detail`); until then `kubectl apply --server-side -f kubernetes/argocd/apps/<app>.yaml`
