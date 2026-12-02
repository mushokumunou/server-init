# server-init

[Hermes Agent](https://hermes-agent.nousresearch.com/docs) 向けの、意図的に小さくまとめた
**サーバー初期化・チューニング**スキルです。

対象 OS アダプタは 2 つだけ:

| OS | 項目数 |
| --- | --- |
| Debian / Ubuntu | 7 |
| NixOS（channel ベース、flake 不使用） | 9 |

フローは固定で **Probe → Audit → Init**。Probe は読み取り専用、Audit は各項目を
What / How / Why / プラットフォーム付きで一覧提示して逐次 yes/skip を判断、Init は承認された
項目だけを適用し、最後に**実測値**で報告します。

[English README](README.md)

---

## なぜこれがあるのか

世の中の「サーバー堅牢化チェックリスト」は 40 項目の壁になっていて、誰も最後まで終わりません。
これはその逆です。新規サーバーで安価かつ可逆で、実際に効く 7（Debian）／9（NixOS）項目だけ。
さらに各項目の**測定方法**を併記しているので、「ファイルを書いた」を「動いている」と
誤認しません。

明示的に**対象外**（別タスクとして実施し、決してこっそり戻さない）:
ホスト名変更、SSH 認証 / ファイアウォール / NIC / ルーティング、マルウェアスキャン、
ログやユーザー痕跡の削除、swap と `vm.*` チューニング、CPU governor、`/bin/sh` の切り替え、
cloud-init の削除、qemu-guest-agent。

---

## 適用される内容

### Debian / Ubuntu

| 項目 | 値 | プラットフォーム |
| --- | --- | --- |
| system update | `apt-get update && upgrade && autoremove --purge` | KVM / LXC |
| timezone | `Etc/UTC` | KVM / LXC |
| Locale | `en_US.UTF-8` | KVM / LXC |
| NTP | `systemd-timesyncd` → cloudflare + google | KVM |
| BBR | `net.core.default_qdisc=fq`, `net.ipv4.tcp_congestion_control=bbr` | KVM |
| DefaultLimitNOFILE | `65535:524288` | KVM / LXC |
| journald | `SystemMaxUse=500M` | KVM / LXC |

### NixOS

上記 7 項目を宣言的に表現したものに、以下を追加:

| 項目 | 値 | プラットフォーム |
| --- | --- | --- |
| Nix GC | `automatic = true`, `dates = "weekly"`, `--delete-older-than 30d` | KVM / LXC |
| Nix optimisation | `nix.optimise.automatic = true` | KVM / LXC |

NixOS の `system update` は 3 つの意味を持ちます。`nixos-rebuild switch --upgrade` を 1 回、
さらに `system.autoUpgrade` を `allowReboot = false` で設定（自動更新 ON・自動再起動 OFF）。
channel 経路のみで、`flake.nix` はどこでも使いません。

**プラットフォーム**列は飾りではなく実際のゲートです。LXC コンテナ内では
`net.core.default_qdisc` が存在せず、`systemd-timesyncd` は起動できないため、該当項目は
書き込み自体をスキップします（書いても静かに失敗するだけなので）。

---

## インストール（Hermes Agent）

リポジトリのルートがそのままスキルディレクトリです — `SKILL.md` と `scripts/`、`references/`。

```bash
# 1. スキルツリーに配置
git clone https://github.com/mushokumunou/server-init.git \
  ~/.hermes/skills/infrastructure/server-init

# 2. プローブスクリプト用の依存（任意だが推奨）
pip install paramiko

# 3. Hermes が認識しているか確認
hermes skills list | grep server-init
```

タスクが一致すれば（サーバー初期化 / チューニング / 「この箱の初期化をやって」など）
Hermes が `SKILL.md` を自動で読み込みます。明示的に指定することもできます:

```text
このホストで server-init スキルを使って
```

デフォルト以外のプロファイルで Hermes を動かしている場合、パスは
`~/.hermes/profiles/<name>/skills/infrastructure/server-init` になります。

### 手動インストール（git 不使用）

```bash
mkdir -p ~/.hermes/skills/infrastructure/server-init
curl -fsSL https://raw.githubusercontent.com/mushokumunou/server-init/main/SKILL.md \
  -o ~/.hermes/skills/infrastructure/server-init/SKILL.md
```

`scripts/` と `references/` はスキルを読むだけなら不要ですが、下記の 2 つの実行ヘルパーが
あると格段に楽になります。

---

## 使い方

### 1. Probe（読み取り専用）

```bash
python3 scripts/check_init.py <host> <port> <user>              # SSH agent / デフォルト鍵
KEY=~/.ssh/id_ed25519 python3 scripts/check_init.py <host> <port> <user>
PASSWORD=...          python3 scripts/check_init.py <host> <port> <user>
```

ベースライン全項目を JSON で出力します: 仮想化種別、OS、保留パッケージ数または NixOS 世代数、
タイムゾーン、ロケール、NTP サーバー、輻輳制御、**新規ユニットの実効** nofile 上限、
journald の上限とタイマー。読み取り専用で、何も書き込みません。

### 2. 適用（Debian / Ubuntu）

```bash
scripts/apply-debian.sh                                # dry-run（変更予定を表示するだけ）
sudo scripts/apply-debian.sh --apply                   # 適用（冪等・各項目を自己検証）
sudo scripts/apply-debian.sh --apply --only tz,bbr,nofile,journald
sudo scripts/apply-debian.sh --apply --with-update     # パッケージ更新も実行
```

各項目は「書いた値」ではなく「実測値」で検証します。例えば `DefaultLimitNOFILE` は
使い捨ての `systemd-run` ユニットを起動して `/proc/<pid>/limits` を読んで確認し、
journald は自身が出力する `System Journal (...) is X, max 500.0M` の行で確認します。

### 3. 適用（NixOS）

```nix
# /etc/nixos/configuration.nix
{
  imports = [
    ./hardware-configuration.nix
    ./baseline-nixos.nix            # <- このリポジトリの scripts/baseline-nixos.nix
  ];
}
```

```bash
nixos-rebuild switch                 # または nixos-rebuild switch --upgrade
```

このモジュールにはコンテナ判定と journald API の分岐が既に入っています
（nixpkgs 26.05 以前は `services.journald.extraConfig`、27.05 以降は
`services.journald.settings.Journal.*` に改名。モジュールはバージョン文字列を比較せず
`builtins.hasAttr "settings"` で判定します）。

---

## 稼働中のサーバーの確認

```bash
echo "tz=$(timedatectl show -p Timezone --value) ntp=$(timedatectl show -p NTPSynchronized --value)"
echo "cc=$(sysctl -n net.ipv4.tcp_congestion_control) qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null)"
echo "bbr_mod=$(lsmod | grep -c tcp_bbr)"
grep -i DefaultLimitNOFILE /etc/systemd/system.conf
grep -i SystemMaxUse /etc/systemd/journald.conf
systemctl list-timers 'nix-*' 'nixos-upgrade*' --all --no-pager   # NixOS のみ
```

| 項目 | 期待値 | 注意点 |
| --- | --- | --- |
| timezone | `Etc/UTC` | 即時反映 |
| NTP 同期 | `yes` | 起動後 10〜30 秒の `no` は正常な順序 |
| charmap | `UTF-8` | 古い SSH セッションは旧値のまま。`/etc/default/locale` を見る |
| congestion / qdisc | `bbr` / `fq` | LXC 内で qdisc ノードが無いのは仕様 |
| DefaultLimitNOFILE | 新規ユニット `65535` soft / `524288` hard | `/proc/<pid>/limits` を見る。`systemctl show` は**不可** |
| journald | `SystemMaxUse=500M`、自己報告 `max 500.0M` | journald の再起動が必要 |

---

## リポジトリ構成

```text
SKILL.md                        スキル本体（Hermes が読み込む）
README.md                       英語版（これ）
README.ja.md                    日本語版
scripts/check_init.py           SSH 経由の読み取り専用プローブ（paramiko）
scripts/apply-debian.sh         Debian/Ubuntu 適用スクリプト（既定は dry-run）
scripts/baseline-nixos.nix      NixOS モジュール — import して rebuild するだけ
references/lxc-ntp-errors.md    LXC の NTP 失敗ログ原文と、実際に動く override
```

---

## 実測で分かった落とし穴

このリポジトリで最も時間を食ったのは、推測できない部分です:

- `DefaultLimitNOFILE` は `daemon-reload` だけで有効になり、再起動は不要。ただし PID 1 自身は
  影響を受けないため、`systemctl show -p DefaultLimitNOFILE` は罠。使い捨てユニットだけが
  正直な検証方法です。
- journald は `daemon-reload` を無視し、`systemctl restart systemd-journald` が必要。
- `services.timesyncd.enable` の既定値は既に `!config.boot.isContainer`。`true` をハードコード
  すると、コンテナ内で永久に起動しないユニットを作ってしまいます。
- `nix.gc.randomizedDelaySec` と `system.autoUpgrade.randomizedDelaySec` の既定値はどちらも
  `"0"`、`system.autoUpgrade.dates` は `"04:40"`。ドキュメントの例を見ると必須に見えます。
- nixpkgs 27.05 で `services.journald.extraConfig` は
  `services.journald.settings.Journal.*` に置き換わり、警告ではなく**ハードエラー**になります。

理由込みの全リストは `SKILL.md` の §7 にあります。

---

## ライセンス

MIT。自由に使って、フォークして、さらに削ってください。
