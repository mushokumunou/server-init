#!/usr/bin/env python3
"""Probe a Debian/Ubuntu/NixOS host over SSH — read-only.

Checks exactly the baseline items declared in SKILL.md:
  1 system update pending   2 timezone   3 locale   4 NTP
  5 BBR                     6 DefaultLimitNOFILE   7 journald
  8 Nix GC                  9 Nix optimisation (NixOS only)

Read-only: it never installs anything. The pending-upgrade count comes from
`apt-get -s upgrade` (simulation only).

Usage:
  python3 check_init.py <host> <port> <user>            # key auth (SSH agent)
  KEY=~/.ssh/id_ed25519 python3 check_init.py <host> <port> <user>
  PASSWORD=... python3 check_init.py <host> <port> <user>
  VPS_HOST/VPS_PORT/VPS_USER/VPS_KEY/VPS_PASSWORD env vars also accepted

Requires: paramiko  (pip install paramiko)
Output: JSON to stdout.
"""
import json
import os
import sys

import paramiko


def _arg(i, env, default=""):
    if len(sys.argv) > i:
        return sys.argv[i]
    return os.environ.get(env, default)


def get_conn():
    host = _arg(1, "VPS_HOST")
    port = int(_arg(2, "VPS_PORT", "22"))
    user = _arg(3, "VPS_USER", "root")
    key = os.environ.get("VPS_KEY") or os.environ.get("KEY")
    pwd = os.environ.get("VPS_PASSWORD") or os.environ.get("PASSWORD")

    if not host:
        sys.exit("Usage: check_init.py <host> <port> <user>  [KEY=... | PASSWORD=...]")

    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    kwargs = dict(port=port, username=user, timeout=15, allow_agent=True, look_for_keys=True)
    if key:
        kwargs["key_filename"] = os.path.expanduser(key)
    if pwd:
        kwargs["password"] = pwd
        kwargs["allow_agent"] = False
        kwargs["look_for_keys"] = False
    c.connect(host, **kwargs)
    return c


def run(c, cmd, timeout=25):
    _, out, err = c.exec_command(cmd, timeout=timeout)
    return out.read().decode(errors="replace").strip(), err.read().decode(errors="replace").strip()


def main():
    c = get_conn()
    r = {}

    r["virt"], _ = run(c, "systemd-detect-virt 2>/dev/null || echo unknown")
    r["os"], _ = run(c, "grep -E '^(PRETTY_NAME|ID)=' /etc/os-release | tr '\\n' ' '")
    r["kernel"], _ = run(c, "uname -r")
    is_nixos = "nixos" in r["os"].lower()

    # 1 system update — simulate only, no install
    if is_nixos:
        r["gen_count"], _ = run(c, "nixos-rebuild list-generations 2>/dev/null | tail -n +2 | wc -l")
        r["gens_latest"], _ = run(c, "nixos-rebuild list-generations 2>/dev/null | tail -3")
    else:
        r["apt_pending"], _ = run(
            c, "apt-get update -qq >/dev/null 2>&1; apt-get -s upgrade 2>/dev/null | grep -c '^Inst'", 90
        )

    # 2 timezone
    r["timezone"], _ = run(c, "timedatectl show --property=Timezone --value 2>/dev/null")

    # 3 locale
    r["charmap"], _ = run(c, "locale charmap 2>/dev/null")
    r["locale_default"], _ = run(c, "grep -E '^(LANG|LC_ALL)=' /etc/default/locale 2>/dev/null | tr '\\n' ' '")
    if is_nixos:
        r["locale_nix"], _ = run(c, "grep -rn 'defaultLocale' /etc/nixos/*.nix 2>/dev/null | head -3")

    # 4 NTP
    r["ntp_enabled"], _ = run(c, "timedatectl show --property=NTP --value 2>/dev/null")
    r["ntp_synced"], _ = run(c, "timedatectl show --property=NTPSynchronized --value 2>/dev/null")
    r["timesyncd_active"], _ = run(c, "systemctl is-active systemd-timesyncd 2>/dev/null")
    r["timesyncd_conf"], _ = run(
        c, "systemd-analyze cat-config systemd/timesyncd.conf 2>/dev/null | grep -E '^\\s*(NTP|FallbackNTP)=' || echo none"
    )

    # 5 BBR
    r["congestion"], _ = run(c, "sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null")
    r["qdisc"], _ = run(c, "sysctl -n net.core.default_qdisc 2>/dev/null || echo no-node")
    r["bbr_available"], _ = run(c, "cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null")
    r["bbr_module"], _ = run(c, "lsmod | grep -c tcp_bbr")
    r["bbr_modules_load"], _ = run(c, "cat /etc/modules-load.d/bbr.conf 2>/dev/null || echo none")
    if is_nixos:
        r["bbr_nix"], _ = run(c, "grep -n 'tcp_congestion_control\\|tcp_bbr' /etc/nixos/*.nix 2>/dev/null | head -5")

    # 6 DefaultLimitNOFILE — config value + effective value of a fresh unit
    r["nofile_conf"], _ = run(
        c, "systemd-analyze cat-config systemd/system.conf 2>/dev/null | grep -i '^DefaultLimitNOFILE' || echo unset"
    )
    r["nofile_effective"], _ = run(
        c,
        "systemd-run --unit=probe-nofile sleep 12 >/dev/null 2>&1; sleep 1; "
        "P=$(systemctl show probe-nofile -p MainPID --value); "
        "grep -i 'open files' /proc/$P/limits 2>/dev/null; systemctl stop probe-nofile >/dev/null 2>&1",
        30,
    )
    r["nofile_pid1"], _ = run(c, "grep -i 'open files' /proc/1/limits 2>/dev/null")

    # 7 journald
    r["journald_conf"], _ = run(
        c, "systemd-analyze cat-config systemd/journald.conf 2>/dev/null | grep -i '^SystemMaxUse' || echo unset"
    )
    r["journal_usage"], _ = run(c, "journalctl --disk-usage 2>/dev/null")
    r["journald_active"], _ = run(c, "systemctl is-active systemd-journald 2>/dev/null")

    # 8 / 9 NixOS GC + optimisation + auto upgrade
    if is_nixos:
        r["nix_gc_nix"], _ = run(c, "grep -rn 'nix.gc' /etc/nixos/*.nix 2>/dev/null | head -5 || echo none")
        r["nix_optimise_nix"], _ = run(c, "grep -rn 'nix.optimise' /etc/nixos/*.nix 2>/dev/null | head -5 || echo none")
        r["nix_autoupgrade_nix"], _ = run(c, "grep -rn 'autoUpgrade' /etc/nixos/*.nix 2>/dev/null | head -8 || echo none")
        r["nix_timers"], _ = run(c, "systemctl list-timers 'nix-*' 'nixos-upgrade*' --all --no-pager 2>/dev/null | head -8")
        r["nixos_upgrade_svc"], _ = run(
            c, "systemctl cat nixos-upgrade.service 2>/dev/null | grep -E 'ExecStart|OnSuccess' || echo none"
        )
        r["nix_store_size"], _ = run(c, "du -sh /nix/store 2>/dev/null")
        r["nix_generations"], _ = run(c, "nixos-rebuild list-generations 2>/dev/null | wc -l")

    # context
    r["uptime"], _ = run(c, "uptime -p 2>/dev/null")
    r["sh_link"], _ = run(c, "readlink /bin/sh 2>/dev/null")

    c.close()
    print(json.dumps(r, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
