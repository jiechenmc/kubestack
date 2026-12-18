# run the highstate whenever the minion starts (i.e. on boot), so a rebooted node converges
# without a manual `salt '*' state.apply`
minion_startup_highstate:
  file.managed:
    - name: /etc/salt/minion.d/startup.conf
    - contents: |
        startup_states: highstate
    - mode: "0644"
    - user: root
    - group: root

# also run the highstate every night at 00:00 (system local time, America/Chicago), so drift
# (manual helm/kubectl changes, edited files) is put back without waiting for a reboot. a systemd
# timer rather than the minion's scheduler: logs land in `journalctl -u salt-highstate`, and
# `systemctl list-timers` shows the last and next run
# HOME=/root: the states read HOME (e.g. ~/.zshrc); a system service gets none by default
salt_highstate_service:
  file.managed:
    - name: /etc/systemd/system/salt-highstate.service
    - contents: |
        [Unit]
        Description=Salt highstate (converge this node to /root/kubestack)
        Wants=network-online.target
        After=network-online.target salt-minion.service

        [Service]
        Type=oneshot
        Environment=HOME=/root
        ExecStart=/usr/bin/salt-call state.highstate --retcode-passthrough
    - mode: "0644"

# Persistent=false: a run missed while the node was off isn't made up at boot, since the
# minion's startup_states highstate already runs then
salt_highstate_timer:
  file.managed:
    - name: /etc/systemd/system/salt-highstate.timer
    - contents: |
        [Unit]
        Description=Nightly salt highstate

        [Timer]
        OnCalendar=*-*-* 00:00:00
        Persistent=false

        [Install]
        WantedBy=timers.target
    - mode: "0644"

salt_highstate_daemon_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: salt_highstate_service
      - file: salt_highstate_timer

salt_highstate_timer_enabled:
  service.running:
    - name: salt-highstate.timer
    - enable: true
    - require:
      - cmd: salt_highstate_daemon_reload
    - watch:
      - file: salt_highstate_timer

# replaced by the systemd timer above
nightly_highstate:
  schedule.absent: []

salt_minion_service:
  service.enabled:
    - name: salt-minion
