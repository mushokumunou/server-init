---
name: server-init
description: "Use when initializing or tuning a Debian/Ubuntu or NixOS server — a fixed 7-item (Debian) / 9-item (NixOS) baseline with a Probe → Audit → Init flow and per-item yes/skip."
version: 3.2.0
platforms: [linux]
tags: [server-init, initialization, debian, ubuntu, nixos, kvm, lxc, probe, audit, baseline, systemd, bbr, journald]
---

# Server Init — Baseline v3

A deliberately small, opinionated baseline for initializing and tuning Linux servers.
Only two OS adapters exist:

- **Debian / Ubuntu** — 7 items
- **NixOS** — 9 items (the same 7 plus Nix GC and Nix optimisation); **channel-based, no flake.nix**

Explicitly **out of scope** (do it as a separate task, never silently add it back):
hostname changes, SSH authentication / firewall / NIC / routing, malware scanning,
deleting logs or user traces, swap and `vm.*` tuning, CPU governor, `/bin/sh` switching,
cloud-init removal, qemu-guest-agent.

## Table of contents

1. [Contract](#0-contract)
2. [SSH risk matrix](#1-ssh-risk-matrix-read-only-anchor)
3. [Baseline](#2-baseline)
4. [Probe phase](#3-probe-phase)
5. [Init — Debian / Ubuntu](#4-init--debian--ubuntu)
6. [Init — NixOS](#5-init--nixos)
7. [Acceptance](#6-acceptance)
8. [Known quirks](#7-known-quirks-measured)

---

## 0. Contract

```
Probe (read-only, no side effects) → Audit (What/How/Why + platform) → Init (user approves item by item)
```

- **Present the whole Audit table at once.** The user answers "do all of it" or names items.
  Do **not** ask one item at a time — that reads as slow.
- Every item must state **What** it does, **How**, **Why**, and **which platform** (KVM or LXC).
- Before writing anything, print a **Preflight Summary** (files to be created/modified + expected
  value per item). Any extra constraint the user adds becomes a hard gate; verify each one at the end.
- Finish with three things: **measured values** (not written values), `/root/full.log` +
  `/root/error.log`, and a "not touched + recommendations" list.
- `apt upgrade -y` / `nixos-rebuild switch --upgrade` on a live machine needs explicit approval.

---

## 1. SSH risk matrix (read-only anchor)

> SSH is the only control channel. The following are **forbidden** — they can permanently
> lock you out.

| Layer | Forbidden |
|-------|-----------|
| Network | firewall rules, SSH port, disabling/changing NICs, routing table, host IP, MTU, enabling/disabling IPv6 |
| Process | stopping sshd, restarting sshd with an unverified config, editing sshd.service, PAM, nsswitch.conf, deleting /var/run/sshd, SELinux/AppArmor |
| Config | changing auth method (keys/password/disabling root), deleting authorized_keys, chmod 777 on home, editing /etc/passwd or /etc/shadow |

Credential permissions: `~/.ssh` = **700**, `~/.ssh/authorized_keys` = **600**.

---

## 2. Baseline

### Debian / Ubuntu

| Item | Recommended | Purpose | Platform |
| --- | --- | --- | --- |
| system update | update / upgrade | Install security patches, shrink the known-vulnerability surface | KVM / LXC |
| timezone | Etc/UTC | Cross-timezone collaboration standard; avoids log time confusion | KVM / LXC |
| Locale | en_US.UTF-8 | Correct handling of Latin/non-ASCII text and symbols, no mojibake | KVM / LXC |
| NTP | systemd-timesyncd | Foundation for audit logs, TLS certificate validation, distributed coordination | KVM |
| BBR | enable | Significantly higher throughput, lower latency (especially long-fat networks) | KVM |
| DefaultLimitNOFILE | 65535:524288 | Raise the default soft nofile for systemd services | KVM / LXC |
| journald | SystemMaxUse=500M | Stop abnormal log growth from filling /var | KVM / LXC |

### NixOS

| Item | Recommended | Purpose | Platform |
| --- | --- | --- | --- |
| system update | rebuild / autoUpgrade / autoReboot | Update the system, enable auto-upgrade, keep auto-reboot off | KVM / LXC |
| timezone | Etc/UTC | Cross-timezone collaboration standard; avoids log time confusion | KVM / LXC |
| Locale | en_US.UTF-8 | Correct handling of Latin/non-ASCII text and symbols, no mojibake | KVM / LXC |
| NTP | systemd-timesyncd | Foundation for audit logs, TLS certificate validation, distributed coordination | KVM |
| BBR | enable | Significantly higher throughput, lower latency (especially long-fat networks) | KVM |
| DefaultLimitNOFILE | 65535:524288 | Raise the default soft nofile for systemd services | KVM / LXC |
| journald | SystemMaxUse=500M | Stop abnormal log growth from filling /var | KVM / LXC |
| Nix GC | weekly / older-than 30d | Collect once a week, deleting only generations / store paths older than 30 days | KVM / LXC |
| Nix optimisation | automatic = true | Automatic store deduplication | KVM / LXC |

> Platform column: items marked **KVM** are skipped inside LXC containers (the container's
> netns has no such kernel node, or the clock follows the host). Items marked
> **KVM / LXC** are applied on both.

---

## 3. Probe phase

Read-only, no state change. Run it in one pass:

```text
# one-shot probe (needs paramiko: pip install paramiko)
python3 scripts/check_init.py <host> <port> <user>            # SSH agent / default key
KEY=~/.ssh/id_ed25519 python3 scripts/check_init.py <host> <port> <user>
PASSWORD=...          python3 scripts/check_init.py <host> <port> <user>
```

Debian/Ubuntu also has an executable baseline applier (dry-run by default):

```bash
scripts/apply-debian.sh                       # print what would change, touch nothing
sudo scripts/apply-debian.sh --apply          # apply (idempotent, self-verifying per item)
sudo scripts/apply-debian.sh --apply --only tz,bbr,nofile,journald
sudo scripts/apply-debian.sh --apply --with-update   # additionally run apt update/upgrade
```

It bakes in the platform gating (KVM vs LXC) and "verify with measured values": NTP/BBR are
skipped automatically inside LXC, DefaultLimitNOFILE is verified by spawning a throwaway unit
and reading `/proc/<pid>/limits`, journald is verified through its own self-reported line.

Manual equivalent commands, item by item:

```bash
# 0. Environment
systemd-detect-virt; grep PRETTY_NAME /etc/os-release; uname -r

# 1. system update
#   Debian
apt-get update -qq >/dev/null 2>&1; apt-get -s upgrade 2>/dev/null | grep -c '^Inst'
#   NixOS: generation count + whether auto-upgrade is on + the actual rebuild command
nixos-rebuild list-generations 2>/dev/null | wc -l
grep -rn 'autoUpgrade' /etc/nixos/*.nix 2>/dev/null
systemctl list-timers 'nix-*' 'nixos-upgrade*' --all --no-pager
systemctl cat nixos-upgrade.service 2>/dev/null | grep -E 'ExecStart|OnSuccess'

# 2. timezone
timedatectl show --property=Timezone --value

# 3. Locale
locale charmap; grep -E '^(LANG|LC_ALL)=' /etc/default/locale 2>/dev/null
# NixOS: nixos-option i18n.defaultLocale 2>/dev/null || grep -n defaultLocale /etc/nixos/*.nix

# 4. NTP
systemctl is-active systemd-timesyncd; timedatectl show --property=NTP --value --property=NTPSynchronized --value
systemd-analyze cat-config systemd/timesyncd.conf 2>/dev/null | grep -vE '^\s*#|^$'
# NixOS: nixos-option services.timesyncd.servers 2>/dev/null

# 5. BBR
sysctl -n net.ipv4.tcp_congestion_control net.core.default_qdisc 2>&1
cat /proc/sys/net/ipv4/tcp_available_congestion_control
lsmod | grep -c tcp_bbr

# 6. DefaultLimitNOFILE (config value; the effective value needs a fresh unit, see §4 item 6)
systemd-analyze cat-config systemd/system.conf 2>/dev/null | grep -i DefaultLimitNOFILE

# 7. journald
systemd-analyze cat-config systemd/journald.conf 2>/dev/null | grep -i SystemMaxUse
journalctl --disk-usage

# 8-9. NixOS GC / optimisation
nixos-option nix.gc 2>/dev/null; nixos-option nix.optimise 2>/dev/null
systemctl list-timers 'nix-*' --no-pager
```

Organize the output as a comparison table (`item / current / target / status`) for the user's audit.

---

## 4. Init — Debian / Ubuntu

All drop-ins use the name `99-server-init.conf` so they sort after the distribution's own files.

### 1. system update

- **What**: refresh indexes, upgrade all packages, remove orphaned packages
- **How**: `apt-get update && apt-get -y upgrade && apt-get -y autoremove --purge`
- **Why**: install security patches, shrink the known-vulnerability surface
- **Platform**: KVM / LXC; **needs approval on a live machine**

```bash
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get -y upgrade
apt-get -y autoremove --purge
apt-get clean
```

Verify: `apt-get -s upgrade | grep -c '^Inst'` → 0.

### 2. timezone → Etc/UTC

```bash
timedatectl set-timezone Etc/UTC
timedatectl show --property=Timezone --value   # must print Etc/UTC
```

If the user asks for a local zone (e.g. `Asia/Tokyo`), honour it; do not change it unasked.

### 3. Locale → en_US.UTF-8

```bash
# generate the locale (when it is still commented out in /etc/locale.gen)
grep -q '^en_US.UTF-8' /etc/locale.gen || sed -i 's/^# *en_US\.UTF-8/en_US.UTF-8/' /etc/locale.gen
locale-gen

# write LANG / LC_ALL
update-locale LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
```

Verify: `locale charmap` → `UTF-8`; `grep -E '^(LANG|LC_ALL)=' /etc/default/locale`.
⚠ The current SSH session still shows the old locale — it only changes on re-login.
Verify the file, not the session.

### 4. NTP → systemd-timesyncd (KVM only)

```bash
mkdir -p /etc/systemd/timesyncd.conf.d
cat > /etc/systemd/timesyncd.conf.d/99-server-init.conf << 'EOF'
[Time]
NTP=time.cloudflare.com time.google.com
FallbackNTP=0.debian.pool.ntp.org 1.debian.pool.ntp.org
EOF
timedatectl set-ntp true
systemctl restart systemd-timesyncd
```

- **Why**: foundation for audit logs, TLS certificate validation, distributed coordination
- **LXC**: `systemd-timesyncd` can never start there — it is gated by
  `ConditionVirtualization=!container` → **do nothing inside the container**; the clock follows
  the host kernel, so the host must do NTP (do not install chrony instead).
- ⚠ With a large clock offset timesyncd only slews, it does not step (it can be months behind
  and still report `synchronized: yes`). `systemctl restart systemd-timesyncd` corrects it at once.

Verify: `timedatectl show -p NTPSynchronized --value` → `yes` (during the first 10–30 s after
boot `no` is normal timing; wait 15 s and re-check). Details: `timedatectl timesync-status`.

### 5. BBR (KVM only)

```bash
modprobe tcp_bbr
echo tcp_bbr > /etc/modules-load.d/bbr.conf      # persist the module

cat > /etc/sysctl.d/99-server-init.conf << 'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF
sysctl --system
```

- **Why**: significantly higher throughput, lower latency (especially long-fat networks)
- **LXC**: `net.core.default_qdisc` **does not exist** in the container netns
  (`sysctl: cannot stat /proc/sys/net/core/default_qdisc`) — skip it; BBR inside a container
  is decided by the host.
- ⚠ "The file was written" is not success: `tcp_available_congestion_control` must list `bbr`,
  otherwise the module was never loaded.

Verify: `sysctl -n net.ipv4.tcp_congestion_control` → `bbr`;
`sysctl -n net.core.default_qdisc` → `fq`.

### 6. DefaultLimitNOFILE → 65535:524288

```bash
mkdir -p /etc/systemd/system.conf.d
cat > /etc/systemd/system.conf.d/99-server-init.conf << 'EOF'
[Manager]
DefaultLimitNOFILE=65535:524288
EOF
systemctl daemon-reload
```

- **What**: raise the default soft/hard nofile of systemd services from `1024:524288` to `65535:524288`
- **Why**: high-concurrency services (DB, proxy, message queue) are unhappy with the 1024 default
- **Platform**: both KVM and LXC
- ⚠ **`daemon-reload` is enough, no reboot needed** (measured: a unit created right after the
  reload already has soft 65535).
- ⚠ PID 1 itself is not affected by this item, so **`systemctl show -p DefaultLimitNOFILE`
  must not be used for verification** — it reports the manager's own value.

Verify (effective value, not the written one):

```bash
systemd-run --unit=nofile-probe sleep 30 >/dev/null 2>&1; sleep 1
cat /proc/$(systemctl show nofile-probe -p MainPID --value)/limits | grep -i 'open files'
systemctl stop nofile-probe
# expected: Max open files  65535  524288  files
```

### 7. journald → SystemMaxUse=500M

```bash
mkdir -p /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/99-server-init.conf << 'EOF'
[Journal]
SystemMaxUse=500M
EOF
systemctl restart systemd-journald
```

- **Why**: stop abnormal log growth from filling `/var`
- **Platform**: both KVM and LXC
- ⚠ Requires `restart systemd-journald`; a daemon-reload is not enough.

Verify: `systemd-analyze cat-config systemd/journald.conf | grep -i SystemMaxUse`, plus the
self-reported line after the restart: `System Journal (...) is X.XM, max 500.0M`.

---

## 5. Init — NixOS

Everything is declarative: write it into `/etc/nixos/configuration.nix`, then
`nixos-rebuild switch`. **Not rebuilding means nothing happened** — acceptance always uses
post-rebuild measured values.

> **This baseline does not use flake.nix**: channel / `/etc/nixos/*.nix` only.
> Any `--flake`, `nix flake update` or `system.autoUpgrade.flake` form is out of scope.

> `imports = [ ./baseline-nixos.nix ];` is enough — the ready-made module lives in
> `scripts/baseline-nixos.nix` (platform gating and the journald API split are already in it;
> this section explains what it does step by step).

### 1. system update — rebuild / autoUpgrade / autoReboot

Three parts: a one-shot command plus declarative configuration:

**(a) update once, now**

```bash
nixos-rebuild switch --upgrade
```

**(b) enable auto-upgrade (once a day, 04:40 by default)**

```nix
{ config, lib, ... }: {
  system.autoUpgrade = {
    enable = true;
    allowReboot = false;              # ← (c) auto-reboot stays off
    dates = "04:40";                  # systemd.time; this is already the default
    randomizedDelaySec = "45min";     # default "0"; spread multiple hosts
    operation = "switch";             # or "boot" (install only, active on next boot)
    persistent = true;                # default true: missed runs are caught up after downtime
  };
}
```

> **No flake.nix capability**: `system.autoUpgrade.flake` stays `null` (the default) and the
> channel / `nixos-rebuild` path is used instead. No `--flake`, no `nix flake update`.

**(c) auto-reboot off**

`allowReboot = false` (the default). It only matters when a new generation changes the kernel,
a kernel module or the initrd, and with `operation = "boot"` it is handled by the service's post
step. `rebootWindow = { lower = "01:00"; upper = "05:00"; }` only has an effect when
`allowReboot = true` — this baseline always keeps it false, so the window is not written.

Verify (after rebuild):

```bash
systemctl list-timers 'nixos-upgrade' --all --no-pager   # nixos-upgrade.timer should exist
nixos-option system.autoUpgrade | head -20               # enable/allowReboot should be true/false
systemctl cat nixos-upgrade | grep ExecStart             # see the actual rebuild command
```

Measured generated result (27.05, channel mode = both `channel` and `flake` left null):

```
nixos-rebuild switch --no-build-output --upgrade
timer: OnCalendar=04:40  RandomizedDelaySec=45min  Persistent=yes
```

One-off clean-up of old generations: `nix-collect-garbage -d`; ongoing collection is item 8.
**Needs approval on a live machine** (a rebuild restarts the affected services).

### 2. timezone / 3. Locale / 4. NTP (KVM)

```nix
{ config, pkgs, lib, ... }: {
  time.timeZone = "Etc/UTC";

  i18n.defaultLocale = "en_US.UTF-8";
  i18n.extraLocaleSettings = {
    LANG = "en_US.UTF-8";
    LC_ALL = "en_US.UTF-8";
  };

  # KVM: enable already defaults to !config.boot.isContainer — only set servers, never enable = true
  services.timesyncd.servers = [ "time.cloudflare.com" "time.google.com" ];
}
```

⚠ Do not write `services.timesyncd.enable = true;`: inside a container that forces a dead unit
that `ConditionVirtualization=!container` will always block. The default is already
"enabled unless container".

### 5. BBR (KVM only)

```nix
{ config, lib, ... }: {
  boot.kernelModules = lib.mkIf (!config.boot.isContainer) [ "tcp_bbr" ];
  boot.kernel.sysctl = lib.mkIf (!config.boot.isContainer) {
    "net.core.default_qdisc" = "fq";
    "net.ipv4.tcp_congestion_control" = "bbr";
  };
}
```

Inside a container `net.core.default_qdisc` does not exist, so even the `tcp_bbr` module is
unnecessary (measured: container eval yields an empty `kernelModules` and no sysctl keys).

### 6. DefaultLimitNOFILE / 7. journald

```nix
{ config, lib, ... }: {
  # 6: generates /etc/systemd/system.conf; new units pick it up after the switch
  systemd.settings.Manager.DefaultLimitNOFILE = "65535:524288";

  # 7: journald — the API was renamed in nixpkgs 27.05:
  #    <= 26.05: services.journald.extraConfig = "SystemMaxUse=500M";
  #    >= 27.05: services.journald.settings.Journal.SystemMaxUse = "500M";
  #    the old name is a hard error (mkRemovedOptionModule), not a warning.
  services.journald =
    if builtins.hasAttr "settings" config.services.journald
    then { settings.Journal.SystemMaxUse = "500M"; }
    else { extraConfig = "SystemMaxUse=500M"; };
}
```

Detect with `builtins.hasAttr "settings"`, **never compare version strings with
`lib.versionAtLeast`** (release strings carry `pre…` suffixes and get it wrong across branches).
Measured: the 27.05 branch has `settings`, the 25.11 branch does not → one file evaluates on both.

On >= 27.05 `journald.conf` has `restartTriggers`, so the switch restarts journald itself;
on older branches restart it by hand if it did not take effect.

### 8. Nix GC

```nix
{
  nix.gc = {
    automatic = true;
    dates = "weekly";                     # systemd.time calendar event; default ["03:15"]
    options = "--delete-older-than 30d";  # only drop generations / store paths older than 30d
    randomizedDelaySec = "45min";         # default "0"; add it only to spread the load
  };
}
```

### 9. Nix optimisation

```nix
{
  nix.optimise.automatic = true;    # a timer hardlink-dedupes the whole store periodically
  nix.optimise.dates = [ "03:45" ]; # already the default, may be omitted
}
```

- This is a **periodic whole-store scan**; `nix.settings.auto-optimise-store = true` only affects
  **newly added** paths. They are different; the baseline uses the former.
- On first enable, run `nix-store --optimise` by hand once (it can take a long time), otherwise
  old paths are never deduplicated.

### How to verify after rebuild (NixOS specific)

`nixos-option` returns `error: … hasAttrByPath` / `«error»` for
`systemd.settings.Manager.DefaultLimitNOFILE` and for journald's freeform keys (keys that were
never declared inside a freeform submodule cannot be enumerated). **That does not mean the
config is wrong.** Always read the real generated files:

```bash
grep -A2 'DefaultLimitNOFILE' /etc/systemd/system.conf
grep -i 'SystemMaxUse'        /etc/systemd/journald.conf
grep -A2 'NTP='               /etc/systemd/timesyncd.conf
systemctl list-timers 'nix-*' --no-pager     # only items 8/9 have timers
```

To confirm the declarations were absorbed **before** rebuilding, eval the generated content
(measured to work):

```bash
nix-instantiate --eval --strict --json --expr '
let ec = import <nixpkgs/nixos/lib/eval-config.nix>;
    c  = ec { system = "x86_64-linux"; modules = [ ./baseline-nixos.nix ]; };
in {
  journald = c.config.environment.etc."systemd/journald.conf".text;
  system   = c.config.environment.etc."systemd/system.conf".text;
  gc       = c.config.nix.gc;
  opt      = c.config.nix.optimise;
}'
```

---

## 6. Acceptance

**After a reboot / rebuild**, measure every item (do not read the config files):

```bash
# real-reboot check: a short uptime means it actually rebooted; a successful ssh reconnect does not
uptime -p
```

```bash
echo "tz=$(timedatectl show --property=Timezone --value)"
echo "ntp=$(timedatectl show --property=NTPSynchronized --value)"
echo "charmap=$(locale charmap)"
echo "sh=$(readlink /bin/sh)"                                   # Debian: dash is this environment's convention
echo "cc=$(sysctl -n net.ipv4.tcp_congestion_control)"          # KVM: bbr
echo "qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null)"    # KVM: fq / LXC: no node
echo "bbr_mod=$(lsmod | grep -c tcp_bbr)"                       # KVM: 1
echo "journald=$(systemd-analyze cat-config systemd/journald.conf 2>/dev/null | grep -i SystemMaxUse)"
journalctl --disk-usage
systemctl list-timers 'nix-*' 'nixos-upgrade*' --all --no-pager   # NixOS: GC / optimise / upgrade
systemctl cat nixos-upgrade.service 2>/dev/null | grep ExecStart  # the actual rebuild command
```

| Item | Expected | Reading notes |
|------|----------|---------------|
| tz | Etc/UTC | timedatectl applies immediately |
| ntp | yes | `no` during the first 10–30 s is normal timing; sleep 15 and re-check |
| charmap | UTF-8 | an old SSH session still shows the old value; check `/etc/default/locale` |
| cc / qdisc | bbr / fq | follows the sysctl.d file; no qdisc node in LXC is normal |
| DefaultLimitNOFILE | fresh unit soft 65535 / hard 524288 | must read `/proc/<pid>/limits`, not `systemctl show` |
| journald | SystemMaxUse=500M, self-report max 500.0M | requires a journald restart |
| nix-gc / nix-optimise / nixos-upgrade timer | active | only appear after a rebuild; `--all` is needed to see inactive ones |

---

## 7. Known quirks (measured)

- **Drop-in paths**: `/etc/systemd/{system,journald,timesyncd}.conf.d/99-server-init.conf`.
  `systemd-analyze cat-config <file>` prints the drop-ins too (with a trailing `# /path`
  comment) — use it to confirm "it was actually read", do not just `ls` the file.
- **DefaultLimitNOFILE needs no reboot**: `systemctl daemon-reload` is enough for units created
  afterwards; PID 1 itself is unaffected. Config value and effective value must be verified
  separately (see §4 item 6).
- **Two core LXC limits**: `net.core.default_qdisc` does not exist; `systemd-timesyncd` cannot
  start. So BBR and NTP are not touched in LXC; writing them only produces errors from
  `sysctl --system`.
- **journald**: a daemon-reload does not apply journald settings, `restart systemd-journald`
  is required; the proof is the log line `System Journal (...) is X, max 500.0M`.
- **NTP large step**: with a large offset timesyncd only slews and never steps; restart the service.
- **NixOS journald option rename**: `services.journald.extraConfig` was removed in nixpkgs 27.05
  by `mkRemovedOptionModule` (hard error); use `services.journald.settings.Journal.*`.
  Probe with `builtins.hasAttr "settings"` instead of comparing version strings.
- **NixOS timesyncd**: `services.timesyncd.enable` defaults to `!config.boot.isContainer`;
  never hard-code `true` (inside a container it becomes a permanently dead unit).
- **NixOS option names**: `systemd.settings.Manager.*` (the old `systemd.extraConfig` is gone);
  `nix.gc.dates` accepts a systemd.time calendar event, `"weekly"` is valid (default `["03:15"]`);
  `nix.gc.randomizedDelaySec` defaults to `"0"`, write it only to spread the load.
- **NixOS autoUpgrade**: `dates` defaults to `"04:40"`; `randomizedDelaySec` defaults to `"0"`;
  `allowReboot = false` is both the default and this baseline's hard choice (no auto-reboot);
  `rebootWindow` only has an effect with `allowReboot = true`, so it is not written.
  **No flake support**: with both `channel` and `flake` left null, the measured generated
  command is `nixos-rebuild switch --no-build-output --upgrade` (`--upgrade` comes from the
  `upgrade = true` default); setting `channel` would insert
  `-I nixpkgs=<channel>/nixexprs.tar.xz`.
  ⚠ The timer is created inside containers too (measured: `enable` is still true with
  `boot.isContainer = true`) — a container must be able to build before you enable it.
- **Items deliberately removed from the baseline**: `vm.swappiness` / `dirty_*` / `fs.file-max`,
  `ulimit` limits.d, CPU governor, `/bin/sh` switching, `/etc/resolv.conf`, cloud-init removal,
  qemu-guest-agent, the LXC chrony override, hostname. Do them as a separate task; never sneak
  them back in.

### Log contract

`/root/full.log` (full operations + measured values) and `/root/error.log`
(`NO ERRORS` when everything succeeded).

⚠ A quoted heredoc on the remote side (`<< 'EOF'`) does not expand `$()`, so the log ends up
containing a literal `$(date ...)`; putting two heredocs into one ssh invocation also tends to
trip interception. Reliable approach: generate locally, then `scp` it up.

---

## Related skills

- `server-reboot-acceptance` — post-reboot acceptance, persistence checks, user-deletion preflight
- `multi-server-ops` — SSH script pitfalls (heredoc / `&` / nested ssh), target-machine confirmation
- `nixos-server-init` — NixOS-specific networking / Incus preparation (this skill is baseline tuning only)
- `incus-container-init` — creating LXC containers; reuse the same baseline inside (KVM-only items skipped)
