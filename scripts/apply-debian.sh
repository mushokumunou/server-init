#!/usr/bin/env bash
# server-init baseline applier — Debian / Ubuntu adapter (7 items)
#
# Default is DRY-RUN (prints what it would do, touches nothing).
#   ./apply-debian.sh                 # dry-run
#   sudo ./apply-debian.sh --apply    # actually apply (idempotent)
#   sudo ./apply-debian.sh --apply --with-update --only tz,bbr,nofile,journald
#
# Items and architecture gating follow server-init SKILL.md §2:
#   update    KVM/LXC   opt-in (--with-update); never run on a live box unasked
#   tz        KVM/LXC   Etc/UTC
#   locale    KVM/LXC   en_US.UTF-8
#   ntp       KVM only  systemd-timesyncd (in LXC it can never start)
#   bbr       KVM only  net.core.default_qdisc is absent from LXC netns
#   nofile    KVM/LXC   DefaultLimitNOFILE=65535:524288
#   journald  KVM/LXC   SystemMaxUse=500M
#
# Verification is always by measured value (fresh unit / generated config),
# never by "the file exists".
set -uo pipefail

APPLY=0
WITH_UPDATE=0
ONLY=""
for a in "$@"; do
  case "$a" in
    --apply) APPLY=1 ;;
    --with-update) WITH_UPDATE=1 ;;
    --only) shift; ONLY="${1:-}" ;;
    --only=*) ONLY="${a#--only=}" ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown arg: $a" >&2; exit 2 ;;
  esac
done

want() { # want <item>  → true if item selected
  [ -z "$ONLY" ] && return 0
  case ",$ONLY," in *",$1,"*) return 0 ;; *) return 1 ;; esac
}

VIRT="$(systemd-detect-virt 2>/dev/null || echo unknown)"
[ "$VIRT" = "none" ] && VIRT="baremetal"
OS_ID="$( . /etc/os-release 2>/dev/null; echo "${ID:-unknown}" )"
IS_LXC=0; [ "$VIRT" = "lxc" ] && IS_LXC=1
FAILED=0
declare -a REPORT

say()  { printf '%s\n' "$*"; }
head_() { printf '\n=== %s ===\n' "$*"; }
log()  { REPORT+=("$*"); }

# write_file <path> <content>  — honours dry-run, reports change
write_conf() {
  local path="$1" content="$2"
  if [ "$APPLY" -eq 0 ]; then
    say "  [dry-run] would write $path:"
    printf '%s\n' "$content" | sed 's/^/    /'
    return 0
  fi
  mkdir -p "$(dirname "$path")"
  if [ -f "$path" ] && [ "$(cat "$path")" = "$content" ]; then
    say "  = $path already up to date"
    return 0
  fi
  printf '%s\n' "$content" > "$path"
  say "  + wrote $path"
}

head_ "probe  virt=$VIRT  os=$OS_ID  apply=$APPLY  only=${ONLY:-all}"
case "$OS_ID" in debian|ubuntu) ;; *) say "  ! this adapter only handles Debian/Ubuntu (got $OS_ID) — use the NixOS adapter"; exit 3 ;; esac

# ---------------------------------------------------------------- 1. timezone
if want tz; then
  head_ "② timezone → Etc/UTC"
  cur="$(timedatectl show --property=Timezone --value 2>/dev/null)"
  say "  current: $cur"
  if [ "$cur" = "Etc/UTC" ]; then
    say "  = already UTC, nothing to do"
  elif [ "$APPLY" -eq 1 ]; then
    timedatectl set-timezone Etc/UTC && say "  + set-timezone Etc/UTC"
  else
    say "  [dry-run] would run: timedatectl set-timezone Etc/UTC"
  fi
  now="$(timedatectl show --property=Timezone --value 2>/dev/null)"
  say "  verify: $now"
  [ "$now" = "Etc/UTC" ] && log "tz=$now" || { log "tz=FAIL($now)"; FAILED=1; }
fi

# ------------------------------------------------------------------ 2. locale
if want locale; then
  head_ "③ Locale → en_US.UTF-8"
  cm="$(locale charmap 2>/dev/null)"
  say "  current charmap: $cm   /etc/default/locale: $(grep -E '^(LANG|LC_ALL)=' /etc/default/locale 2>/dev/null | tr '\n' ' ')"
  if [ "$APPLY" -eq 1 ]; then
    if ! locale -a 2>/dev/null | grep -qi '^en_US\.utf-\?8$'; then
      if grep -q '^# *en_US.UTF-8' /etc/locale.gen 2>/dev/null; then
        sed -i 's/^# *en_US\.UTF-8/en_US.UTF-8/' /etc/locale.gen
      fi
      locale-gen >/dev/null 2>&1 && say "  + locale-gen done"
    else
      say "  = en_US.UTF-8 already generated"
    fi
    update-locale LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 && say "  + update-locale LANG/LC_ALL"
  else
    say "  [dry-run] would ensure en_US.UTF-8 in /etc/locale.gen + locale-gen"
    say "  [dry-run] would run: update-locale LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8"
  fi
  # verify by file, not by this shell's stale locale env
  v="$(grep -E '^(LANG|LC_ALL)=' /etc/default/locale 2>/dev/null | tr '\n' ' ')"
  say "  verify file: $v"
  case "$v" in *en_US.UTF-8*) log "locale=ok" ;; *) if [ "$APPLY" -eq 1 ]; then log "locale=FAIL"; FAILED=1; else log "locale=pending"; fi ;; esac
fi

# --------------------------------------------------------------------- 3. NTP
if want ntp; then
  head_ "④ NTP → systemd-timesyncd  (KVM only)"
  if [ "$IS_LXC" -eq 1 ]; then
    say "  = SKIP: LXC — systemd-timesyncd is masked by ConditionVirtualization=!container"
    say "    container clock follows the host kernel; host must do NTP itself"
    log "ntp=skip-lxc"
  else
    say "  current: NTP=$(timedatectl show -p NTP --value) synced=$(timedatectl show -p NTPSynchronized --value)"
    write_conf /etc/systemd/timesyncd.conf.d/99-server-init.conf '[Time]
NTP=time.cloudflare.com time.google.com
FallbackNTP=0.debian.pool.ntp.org 1.debian.pool.ntp.org'
    if [ "$APPLY" -eq 1 ]; then
      timedatectl set-ntp true
      systemctl restart systemd-timesyncd && say "  + restarted systemd-timesyncd"
    else
      say "  [dry-run] would run: timedatectl set-ntp true && systemctl restart systemd-timesyncd"
    fi
    conf="$(systemd-analyze cat-config systemd/timesyncd.conf 2>/dev/null | grep -E '^NTP=' | head -1)"
    say "  verify config: ${conf:-<none>}"
    act="$(systemctl is-active systemd-timesyncd 2>/dev/null)"
    say "  verify service: $act"
    [ "$act" = "active" ] && log "ntp=active" || { log "ntp=FAIL($act)"; FAILED=1; }
  fi
fi

# --------------------------------------------------------------------- 4. BBR
if want bbr; then
  head_ "⑤ BBR + fq  (KVM only)"
  cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)"
  qd="$(sysctl -n net.core.default_qdisc 2>/dev/null || echo no-node)"
  say "  current: congestion=$cc qdisc=$qd"
  if [ "$IS_LXC" -eq 1 ] && [ "$qd" = "no-node" ]; then
    say "  = SKIP: LXC netns has no net.core.default_qdisc; BBR is decided by the host"
    log "bbr=skip-lxc"
  else
    if [ "$APPLY" -eq 1 ]; then
      modprobe tcp_bbr 2>/dev/null
      echo tcp_bbr > /etc/modules-load.d/bbr.conf
      say "  + modules-load.d/bbr.conf"
    else
      say "  [dry-run] would run: modprobe tcp_bbr; echo tcp_bbr > /etc/modules-load.d/bbr.conf"
    fi
    write_conf /etc/sysctl.d/99-server-init.conf '# server-init baseline: BBR congestion control
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr'
    if [ "$APPLY" -eq 1 ]; then
      sysctl --system >/dev/null 2>&1
      say "  + sysctl --system"
    else
      say "  [dry-run] would run: sysctl --system"
    fi
    cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)"
    qd="$(sysctl -n net.core.default_qdisc 2>/dev/null || echo no-node)"
    avail="$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)"
    say "  verify: congestion=$cc qdisc=$qd available=[$avail]"
    case "$avail" in *bbr*) ;; *) say "  ! bbr not in available list → module not loaded" ;; esac
    [ "$cc" = "bbr" ] && log "bbr=$cc/$qd" || { log "bbr=FAIL($cc)"; FAILED=1; }
  fi
fi

# ------------------------------------------------------------- 5. NOFILE limit
if want nofile; then
  head_ "⑥ DefaultLimitNOFILE → 65535:524288"
  say "  current config: $(systemd-analyze cat-config systemd/system.conf 2>/dev/null | grep -i '^DefaultLimitNOFILE' || echo unset)"
  write_conf /etc/systemd/system.conf.d/99-server-init.conf '[Manager]
DefaultLimitNOFILE=65535:524288'
  if [ "$APPLY" -eq 1 ]; then
    systemctl daemon-reload && say "  + daemon-reload (no reboot needed)"
  else
    say "  [dry-run] would run: systemctl daemon-reload"
  fi
  # effective value: spawn a throwaway unit and read its /proc limits
  unit="probe-nofile-$$"
  if [ "$APPLY" -eq 1 ]; then
    systemd-run --unit="$unit" sleep 15 >/dev/null 2>&1
    sleep 1
    pid="$(systemctl show "$unit" -p MainPID --value 2>/dev/null)"
    lim="$(grep -i 'open files' "/proc/$pid/limits" 2>/dev/null)"
    systemctl stop "$unit" >/dev/null 2>&1
  else
    lim="<dry-run: not measured>"
  fi
  say "  verify fresh unit: ${lim:-<unavailable>}"
  case "$lim" in *"65535"*) log "nofile=65535" ;; *) if [ "$APPLY" -eq 1 ]; then log "nofile=FAIL(${lim:-unavailable})"; FAILED=1; else log "nofile=pending"; fi ;; esac
  say "  note: PID 1 keeps its own limits — do NOT verify with 'systemctl show -p DefaultLimitNOFILE'"
fi

# ------------------------------------------------------------------ 6. journald
if want journald; then
  head_ "⑦ journald → SystemMaxUse=500M"
  say "  current config: $(systemd-analyze cat-config systemd/journald.conf 2>/dev/null | grep -i '^SystemMaxUse' || echo unset)"
  say "  current usage : $(journalctl --disk-usage 2>/dev/null)"
  write_conf /etc/systemd/journald.conf.d/99-server-init.conf '[Journal]
SystemMaxUse=500M'
  if [ "$APPLY" -eq 1 ]; then
    systemctl restart systemd-journald && say "  + restarted systemd-journald (daemon-reload is NOT enough)"
    sleep 1
    say "  verify journald self-report:"
    journalctl -u systemd-journald -n 3 --no-pager 2>/dev/null | grep -i 'System Journal' | sed 's/^/    /'
  else
    say "  [dry-run] would run: systemctl restart systemd-journald"
  fi
  conf="$(systemd-analyze cat-config systemd/journald.conf 2>/dev/null | grep -i '^SystemMaxUse' | head -1)"
  say "  verify config: ${conf:-<none>}"
  case "$conf" in *500M*) log "journald=500M" ;; *) if [ "$APPLY" -eq 1 ]; then log "journald=FAIL(${conf:-none})"; FAILED=1; else log "journald=pending"; fi ;; esac
fi

# ---------------------------------------------------------------- 7. updates
if [ "$WITH_UPDATE" -eq 1 ]; then
  head_ "① system update (apt update / upgrade / autoremove)"
  pend="$( (apt-get update -qq >/dev/null 2>&1; apt-get -s upgrade 2>/dev/null) | grep -c '^Inst' || true)"
  say "  pending upgrades: $pend"
  if [ "$APPLY" -eq 1 ]; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update && apt-get -y upgrade && apt-get -y autoremove --purge && apt-get clean
    say "  verify pending after: $( (apt-get -s upgrade 2>/dev/null) | grep -c '^Inst' || true)"
  else
    say "  [dry-run] would run: apt-get update && apt-get -y upgrade && apt-get -y autoremove --purge && apt-get clean"
  fi
  log "update=pending:$pend"
else
  head_ "① system update — SKIPPED"
  say "  needs --with-update (live boxes: get explicit go-ahead first)"
  log "update=skipped"
fi

# --------------------------------------------------------------------- report
head_ "summary"
for l in "${REPORT[@]}"; do say "  $l"; done
if [ "$APPLY" -eq 0 ]; then
  say "  (dry-run — nothing was written)"
fi
if [ "$APPLY" -eq 0 ]; then
  say "  dry-run complete — re-run with --apply to write"
elif [ "$FAILED" -eq 0 ]; then
  say "  all selected items verified"
else
  say "  ERRORS PRESENT — see FAIL entries above"
  exit 1
fi
exit 0
