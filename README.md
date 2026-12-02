# server-init

A deliberately small, opinionated **server baseline** skill for [Hermes Agent](https://hermes-agent.nousresearch.com/docs).

Two OS adapters, nothing more:

| OS | Items |
| --- | --- |
| Debian / Ubuntu | 7 |
| NixOS (channel-based, no flake) | 9 |

The flow is fixed: **Probe → Audit → Init**. Probe is read-only, Audit presents every item with
What / How / Why / platform so you can approve or skip it individually, Init applies only what
you approved and then reports **measured** values.

[日本語版 README はこちら / Japanese README](README.ja.md)

---

## Why this exists

Most "server hardening" checklists are a 40-item wall that nobody finishes. This one is the
opposite: seven (Debian) or nine (NixOS) items that are cheap, reversible, and actually matter
for a fresh box, plus the measurement for each so you never mistake "the file was written" for
"it works".

Explicitly **out of scope** — do these as a separate task, never silently re-add them:
hostname changes, SSH authentication / firewall / NIC / routing, malware scanning, deleting logs
or user traces, swap and `vm.*` tuning, CPU governor, `/bin/sh` switching, cloud-init removal,
qemu-guest-agent.

---

## What gets applied

### Debian / Ubuntu

| Item | Value | Platform |
| --- | --- | --- |
| system update | `apt-get update && upgrade && autoremove --purge` | KVM / LXC |
| timezone | `Etc/UTC` | KVM / LXC |
| Locale | `en_US.UTF-8` | KVM / LXC |
| NTP | `systemd-timesyncd` → cloudflare + google | KVM |
| BBR | `net.core.default_qdisc=fq`, `net.ipv4.tcp_congestion_control=bbr` | KVM |
| DefaultLimitNOFILE | `65535:524288` | KVM / LXC |
| journald | `SystemMaxUse=500M` | KVM / LXC |

### NixOS

The same seven, expressed declaratively, plus:

| Item | Value | Platform |
| --- | --- | --- |
| Nix GC | `automatic = true`, `dates = "weekly"`, `--delete-older-than 30d` | KVM / LXC |
| Nix optimisation | `nix.optimise.automatic = true` | KVM / LXC |

`system update` on NixOS means three things: `nixos-rebuild switch --upgrade` once, plus
`system.autoUpgrade` with `allowReboot = false` (auto-update on, auto-reboot off).
Channel path only — `flake.nix` is not used anywhere.

The **Platform** column is real gating, not documentation: inside an LXC container
`net.core.default_qdisc` does not exist and `systemd-timesyncd` can never start, so those items
are skipped rather than written and silently failing.

---

## Install (Hermes Agent)

The repository root *is* the skill directory — `SKILL.md` plus `scripts/` and `references/`.

```bash
# 1. drop it into the skills tree
git clone https://github.com/mushokumunou/server-init.git \
  ~/.hermes/skills/infrastructure/server-init

# 2. dependencies for the probe script (optional but recommended)
pip install paramiko

# 3. check Hermes sees it
hermes skills list | grep server-init
```

Hermes loads `SKILL.md` automatically when the task matches (server init / tuning / "do the
initial pass on this box"). You can also point at it explicitly:

```text
use the server-init skill on this host
```

If you run Hermes with a non-default profile, the path is
`~/.hermes/profiles/<name>/skills/infrastructure/server-init` instead.

### Manual install (no git)

```bash
mkdir -p ~/.hermes/skills/infrastructure/server-init
curl -fsSL https://raw.githubusercontent.com/mushokumunou/server-init/main/SKILL.md \
  -o ~/.hermes/skills/infrastructure/server-init/SKILL.md
```

`scripts/` and `references/` are optional for reading the skill, but the two executable helpers
below are what make it pleasant.

---

## Usage

### 1. Probe (read-only)

```bash
python3 scripts/check_init.py <host> <port> <user>              # SSH agent / default key
KEY=~/.ssh/id_ed25519 python3 scripts/check_init.py <host> <port> <user>
PASSWORD=...          python3 scripts/check_init.py <host> <port> <user>
```

Prints JSON with every baseline value: virtue type, OS, pending package count or NixOS
generations, timezone, locale, NTP servers, congestion control, the **effective** nofile limit of
a fresh unit, journald limits and timers. Read-only: it never writes anything.

### 2. Apply (Debian / Ubuntu)

```bash
scripts/apply-debian.sh                                # dry-run, prints what would change
sudo scripts/apply-debian.sh --apply                   # apply, idempotent, self-verifying
sudo scripts/apply-debian.sh --apply --only tz,bbr,nofile,journald
sudo scripts/apply-debian.sh --apply --with-update     # additionally upgrade packages
```

Every item is verified with a measured value, not the written one — e.g. `DefaultLimitNOFILE` is
confirmed by spawning a throwaway `systemd-run` unit and reading `/proc/<pid>/limits`, and
journald by its own `System Journal (...) is X, max 500.0M` line.

### 3. Apply (NixOS)

```nix
# /etc/nixos/configuration.nix
{
  imports = [
    ./hardware-configuration.nix
    ./baseline-nixos.nix            # <- scripts/baseline-nixos.nix from this repo
  ];
}
```

```bash
nixos-rebuild switch                 # or: nixos-rebuild switch --upgrade
```

The module already contains the container gating and the journald API split (nixpkgs ≤ 26.05 uses
`services.journald.extraConfig`, ≥ 27.05 removed it in favour of
`services.journald.settings.Journal.*`; the module probes with
`builtins.hasAttr "settings"` instead of comparing version strings).

---

## Verifying a running box

```bash
echo "tz=$(timedatectl show -p Timezone --value) ntp=$(timedatectl show -p NTPSynchronized --value)"
echo "cc=$(sysctl -n net.ipv4.tcp_congestion_control) qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null)"
echo "bbr_mod=$(lsmod | grep -c tcp_bbr)"
grep -i DefaultLimitNOFILE /etc/systemd/system.conf
grep -i SystemMaxUse /etc/systemd/journald.conf
systemctl list-timers 'nix-*' 'nixos-upgrade*' --all --no-pager   # NixOS only
```

| Item | Expected | Gotcha |
| --- | --- | --- |
| timezone | `Etc/UTC` | applies immediately |
| NTP sync | `yes` | `no` during the first 10–30 s after boot is normal timing |
| charmap | `UTF-8` | an old SSH session keeps the old value; check `/etc/default/locale` |
| congestion / qdisc | `bbr` / `fq` | no qdisc node inside LXC is expected |
| DefaultLimitNOFILE | fresh unit `65535` soft / `524288` hard | read `/proc/<pid>/limits`, **not** `systemctl show` |
| journald | `SystemMaxUse=500M`, self-report `max 500.0M` | requires a journald restart |

---

## Repository layout

```text
SKILL.md                        the skill (Hermes loads this)
README.md                       this file
README.ja.md                    Japanese translation
scripts/check_init.py           read-only probe over SSH (paramiko)
scripts/apply-debian.sh         Debian/Ubuntu applier, dry-run by default
scripts/baseline-nixos.nix      NixOS module — import it, rebuild, done
references/lxc-ntp-errors.md    verbatim LXC NTP failure transcripts and the working override
```

---

## Notes on the measured quirks

The parts of this repo that took the longest are the ones you cannot guess:

- `DefaultLimitNOFILE` takes effect on a plain `daemon-reload` — no reboot. PID 1 keeps its own
  limits, so `systemctl show -p DefaultLimitNOFILE` is a trap; a throwaway unit is the only honest
  check.
- journald ignores `daemon-reload`; it needs `systemctl restart systemd-journald`.
- `services.timesyncd.enable` already defaults to `!config.boot.isContainer`. Hard-coding `true`
  creates a unit that can never start inside a container.
- `nix.gc.randomizedDelaySec` and `system.autoUpgrade.randomizedDelaySec` both default to `"0"`
  and `system.autoUpgrade.dates` to `"04:40"` — the docs' examples make them look mandatory.
- nixpkgs 27.05 replaced `services.journald.extraConfig` with
  `services.journald.settings.Journal.*` as a *hard error*, not a warning.

Full list, with the reasoning, is in `SKILL.md` §7.

---

## License

MIT. Use it, fork it, prune it further.
