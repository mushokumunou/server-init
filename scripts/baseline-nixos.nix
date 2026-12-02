# server-init baseline — NixOS adapter (9 items)
#
# Usage (channel style — this baseline does NOT use flake.nix):
#   imports = [ ./baseline-nixos.nix ];
#   nixos-rebuild switch
#
# Architecture gating: items marked KVM-only are skipped for containers.
# In an LXC/Incus container the netns has no net.core.default_qdisc node and
# systemd-timesyncd is blocked by ConditionVirtualization=!container, so writing
# them only produces sysctl errors / a dead unit.
#
# VERIFY AFTER REBUILD BY READING THE GENERATED FILES (nixos-option cannot
# enumerate freeform keys and prints «error» — that is not a failure):
#   grep -A2 DefaultLimitNOFILE /etc/systemd/system.conf
#   grep -i SystemMaxUse        /etc/systemd/journald.conf
#   grep -A2 'NTP='             /etc/systemd/timesyncd.conf
#   sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc
#   systemctl list-timers 'nix-*' --no-pager
{ config, lib, pkgs, ... }:

let
  isContainer = config.boot.isContainer;

  # journald API split: nixpkgs ≤ 26.05 exposes services.journald.extraConfig;
  # ≥ 27.05 removed it (hard error) in favour of services.journald.settings.Journal.
  # Probe the attribute instead of comparing version strings — release strings
  # carry suffixes and lib.versionAtLeast is easy to get wrong across branches.
  hasJournaldSettings = builtins.hasAttr "settings" config.services.journald;
in
{
  # ---- ② timezone -----------------------------------------------------------
  time.timeZone = "Etc/UTC";

  # ---- ③ locale -------------------------------------------------------------
  i18n.defaultLocale = "en_US.UTF-8";
  i18n.extraLocaleSettings = {
    LANG = "en_US.UTF-8";
    LC_ALL = "en_US.UTF-8";
  };

  # ---- ④ NTP (KVM only) -----------------------------------------------------
  # services.timesyncd.enable already defaults to !config.boot.isContainer.
  # Do NOT set it to plain `true`: that would force a dead unit inside LXC
  # (ConditionVirtualization=!container). Only the server list is set here.
  services.timesyncd.servers = [ "time.cloudflare.com" "time.google.com" ];

  # ---- ⑤ BBR (KVM only) -----------------------------------------------------
  boot.kernelModules = lib.mkIf (!isContainer) [ "tcp_bbr" ];
  boot.kernel.sysctl = lib.mkIf (!isContainer) {
    "net.core.default_qdisc" = "fq";
    "net.ipv4.tcp_congestion_control" = "bbr";
  };

  # ---- ⑥ DefaultLimitNOFILE -------------------------------------------------
  # Generates /etc/systemd/system.conf. Applies to units started after the
  # switch; PID 1 keeps its own limits (verify with a throwaway unit).
  systemd.settings.Manager.DefaultLimitNOFILE = "65535:524288";

  # ---- ⑦ journald ------------------------------------------------------------
  # systemd-journald restarts on journald.conf change on ≥27.05 (restartTriggers);
  # on older releases check the self-report and restart by hand if needed.
  services.journald =
    if hasJournaldSettings
    then { settings.Journal.SystemMaxUse = "500M"; }
    else { extraConfig = "SystemMaxUse=500M"; };

  # ---- ⑧ Nix GC --------------------------------------------------------------
  nix.gc = {
    automatic = true;
    dates = "weekly";                    # systemd.time calendar event; default ["03:15"]
    options = "--delete-older-than 30d"; # keep generations / store paths newer than 30d
    randomizedDelaySec = "45min";        # default "0"; spread the load
  };

  # ---- ⑨ Nix optimisation ----------------------------------------------------
  # Periodic whole-store hardlink dedupe. Different from
  # nix.settings.auto-optimise-store, which only affects newly added paths.
  nix.optimise.automatic = true;
  nix.optimise.dates = [ "03:45" ];

  # ---- ① system update -------------------------------------------------------
  # (a) immediate update:   nixos-rebuild switch --upgrade
  # (b) auto upgrade + (c) auto reboot OFF — declared below.
  # Channel style only: `flake` stays null. Generates
  #   nixos-rebuild switch --no-build-output --upgrade   (daily, 04:40)
  # allowReboot=false is the default; kept explicit so nobody flips it silently.
  system.autoUpgrade = {
    enable = true;
    allowReboot = false;            # never reboot automatically
    dates = "04:40";                # systemd.time; package default
    randomizedDelaySec = "45min";   # default "0" — spread multiple hosts
    operation = "switch";           # "boot" = install only, activate next boot
    persistent = true;              # default; catch up missed runs after downtime
  };
}
