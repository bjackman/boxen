# HostSystemdServiceRestartLoop

**Rule:** `nixos_modules/prometheus/rules.nix`, group `host`. Fires when
`increase(node_systemd_service_restart_total[1h]) > 10` for 15m. The metric
comes from node exporter's `--collector.systemd.enable-restarts-metrics`
(`nixos_modules/node-exporter.nix`) and is systemd's `NRestarts`, so it counts
only automatic `Restart=` restarts, not deploys or manual restarts. The unit is
in the `name` label.

This is the complement of `HostSystemdServiceCrashed`: a `Restart=always` unit
with no start limit never reaches `failed`, so a unit that can't start at all
loops silently forever.

```bash
ssh <host> 'systemctl show <unit> -p NRestarts -p ActiveEnterTimestamp'
ssh <host> 'journalctl -u <unit> --no-pager -n 50'
```

The restart counter dates the breakage roughly: `NRestarts × (RestartSec + run
time)` back from now.

## Log

- 2026-12-12: `claude-remote-control.service` on pizza, ~25k restarts since
  2026-11-30. Its claude.ai login had hit its time limit: `.credentials.json`
  still existed (so `ConditionPathExists` passed) but held
  `loginEnded: "time_limit"` and empty tokens, and `claude remote-control`
  exited with "You must be logged in to use Remote Control". Fix is
  interactive, from a real terminal (`!` in Claude Code has no TTY, so the code
  prompt never gets input):
  `ssh -t pizza sudo -u claude -H /etc/profiles/per-user/claude/bin/claude auth login`.
  Check token state without printing secrets:
  `sudo cat /var/lib/claude/.claude/.credentials.json | jq '.claudeAiOauth | {loginEnded, expiresAt, l: (.accessToken|length)}'`.
