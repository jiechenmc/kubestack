# no reverse-path filtering (rp_filter=0) on the lan interfaces.
# the nodes have several nics on the same /24 (e.g. eno1 + enp4s0 + wifi). cilium answers arp for its
# load-balancer ips from one nic (l2 announcements match ^en), but the kernel's route back to the client
# goes out another, so strict rp_filter (1, the el10 default) dropped the client's packets as spoofed:
# ceph.home.arpa via traefik (.202) timed out from the lan while the dashboard ip (.204) worked.
# off rather than loose (2): the only thing it guards against is spoofed source addresses, and the lan
# is trusted; it also needs no per-ip config for lb ips that move between nodes. cilium already
# sets 0 on its own devices (lxc*, cilium_*). the effective value is max(all, <iface>), so all stays 0
{% set lan_ifaces = salt['grains.get']('hwaddr_interfaces', {}).keys() | select('match', '^(en|eth|wl)') | list %}

rp_filter_all:
  sysctl.present:
    - name: net.ipv4.conf.all.rp_filter
    - value: 0

rp_filter_default:
  sysctl.present:
    - name: net.ipv4.conf.default.rp_filter
    - value: 0

{% for iface in lan_ifaces %}
rp_filter_{{ iface }}:
  sysctl.present:
    - name: net.ipv4.conf.{{ iface }}.rp_filter
    - value: 0
{% endfor %}
