# LXC Container NTP Failure Transcripts

## systemd-timesyncd — ConditionVirtualization block

```
○ systemd-timesyncd.service - Network Time Synchronization
     Loaded: loaded (/lib/systemd/system/systemd-timesyncd.service; enabled; preset: enabled)
     Active: inactive (dead)
  Condition: start condition failed
             └─ ConditionVirtualization=!container was not met
```

The service is enabled but will never start because the container check fails.

## chrony — adjtimex failure (no CAP_SYS_TIME)

```
chronyd version 4.3 starting (+CMDMON +NTP +REFCLOCK +RTC +PRIVDROP +SCFILTER
  +SIGND +ASYNCDNS +NTS +SECHASH +IPV6 -DEBUG)
Fatal error : adjtimex(0x8001) failed : Operation not permitted
```

Container lacks `CAP_SYS_TIME`. The original service file has `ConditionCapability=CAP_SYS_TIME` which also blocks startup.

## chrony — Not superuser (after partial override)

```
Fatal error : Not superuser
```

This happens when:
- `ExecStart=` was cleared and `-x` was added
- But `User=_chrony` from the original service file is still in effect
- The `_chrony` user can't call adjtimex or bind privileged ports

Fix: override BOTH `ConditionCapability` AND `User`, plus add `-x` flag.

## Working systemd override (all three fixes)

```
[Unit]
ConditionCapability=

[Service]
User=root
ExecStart=
ExecStart=/usr/sbin/chronyd -x
```

## chrony.conf for LXC container

```
server time.cloudflare.com iburst
server time.google.com iburst
pool 0.debian.pool.ntp.org iburst
pool 1.debian.pool.ntp.org iburst
makestep 1.0 3
driftfile /var/lib/chrony/drift
logdir /var/log/chrony
allow 127.0.0.1
allow ::1
```

## Successful sync output

```
chronyc tracking:
Reference ID    : D5AC696A (ns1.blazing.de)
Stratum         : 3
Leap status     : Normal
System time     : 0.000756440 seconds fast of NTP time

chronyc sources:
^* ns1.blazing.de     2   6    17    14   +223us[  -90us] +/- 3650us
^+ time.cloudflare.com 3   6    17    15   -862us[-1170us] +/- 6905us
^+ time3.google.com    1   6    17    15   +296us[  -13us] +/- 6194us
```
