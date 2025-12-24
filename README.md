# bootc Development Workspace

このワークスペースは bootc の開発・テスト用環境です。

## ディレクトリ構成

```
bootc-workspace/
├── bootc/                  # bootc リポジトリ (サブモジュール)
├── scripts/                # ビルド・テスト自動化スクリプト
├── docs/                   # ドキュメント
├── containerfiles/         # コンテナ定義ファイル
└── README.md               # このファイル
```

## bootc リポジトリ (PR用)

`bootc/` ディレクトリは upstream の bootc リポジトリのクローンです。

### 現在の変更内容 (PR対象)

```bash
cd bootc && git status
# M Cargo.lock
# M crates/lib/Cargo.toml      # clap_complete をdev-dependenciesに追加
# M crates/lib/src/cli.rs      # completion サブコマンドを追加
```

### PR の目的

`bootc completion {bash|zsh|fish}` サブコマンドを追加し、シェル補完スクリプトを生成可能にする。

## SSH config の設定

リモートビルドを使用するには、SSH config でホストを設定してください (~/.ssh/config):

```
Host bootc-builder
    HostName 192.168.1.100
    User builder
    IdentityFile ~/.ssh/id_rsa
```

## 自動化スクリプト

### Fedora でのビルド・テスト

```bash
# リモートホストでビルド + シェル補完テスト
./scripts/build_in_fedora.sh --remote bootc-builder --completion-test

# Rustユニットテストを実行 (cargo test)
./scripts/build_in_fedora.sh --remote bootc-builder --test

# リリースビルド + 全テスト
./scripts/build_in_fedora.sh --remote bootc-builder --release --test --completion-test
```

| オプション | 実行内容 |
|------------|---------|
| (なし) | `cargo build` のみ |
| `--test` | `cargo build` + `cargo test` (Rustユニットテスト) |
| `--completion-test` | `cargo build` + シェル補完テスト |
| `--release` | リリースビルド (最適化あり) |
| `--clean` | クリーンビルド (target削除) |

### RPM ビルド (RHEL 10用)

```bash
# リモートでRPMビルド
./scripts/remote_rpm_build.sh --host bootc-builder

# RHSM機能有効でビルド (publish-rhsm-facts サブコマンド)
./scripts/remote_rpm_build.sh --host bootc-builder --rhsm
```

### インタラクティブ実行

ビルド結果をコンテナ内でインタラクティブに確認する場合：

**Fedora (Cargoビルド):**
```bash
ssh -t bootc-builder 'podman run -it --rm \
    --security-opt label=disable \
    -v ~/bootc-dev/src:/work:ro \
    -w /work \
    registry.fedoraproject.org/fedora:latest \
    /bin/bash'

# コンテナ内で:
./target/debug/bootc --version
source <(./target/debug/bootc completion bash)
bootc <TAB><TAB>
```

**RHEL (RPMビルド):**
```bash
ssh -t bootc-builder 'podman run -it --rm \
    --security-opt label=disable \
    -v ~/bootc-srpm-work/rpmbuild/RPMS/x86_64:/rpms:ro \
    registry.redhat.io/rhel10/rhel-bootc:latest \
    /bin/bash'

# コンテナ内で:
rpm -Uvh --force /rpms/bootc-*.x86_64.rpm
bootc --version
source <(bootc completion bash)
bootc <TAB><TAB>
```

## ドキュメント

- `docs/FEDORA_BUILD.md` - Fedoraでのビルド手順
- `docs/REMOTE_RPM_BUILD.md` - リモートRPMビルド手順

## コンテナファイル

- `containerfiles/Containerfile.fedora-builder` - Fedoraベースのビルド環境 (RPMビルド用)

## 前提条件

- SSH config で設定されたリモート Linux ホスト (Podman インストール済み)
- macOS / Linux 開発環境
- Rust/Cargo (vendor tarball 作成用)

