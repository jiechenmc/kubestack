# keep the systemd journal on disk (/var/log/journal) instead of only in /run. vector's journald
# source (kubernetes/helm/vector) reads it from there and ships it to clickhouse, so the copy here
# only has to cover vector being down; 1G per node is plenty
journald_persistent:
  file.managed:
    - name: /etc/systemd/journald.conf.d/kubestack.conf
    - makedirs: true
    - mode: "0644"
    - contents: |
        [Journal]
        Storage=persistent
        SystemMaxUse=1G

journald_dir:
  file.directory:
    - name: /var/log/journal
    - user: root
    - group: systemd-journal
    - mode: "2755"

# flush moves what's in /run/log/journal into the new directory
journald_restart:
  cmd.run:
    - name: systemctl restart systemd-journald && journalctl --flush
    - onchanges:
      - file: journald_persistent
      - file: journald_dir
