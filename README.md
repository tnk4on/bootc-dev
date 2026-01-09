# bootc Development Workspace

このワークスペースは bootc の開発・テスト用環境です。

## ディレクトリ構成

```
bootc-dev/
├── bootc/                  # bootc リポジトリ (サブモジュール)
├── scripts/                # ビルド・テスト自動化スクリプト
├── docs/                   # ドキュメント
├── containerfiles/         # コンテナ定義ファイル
├── AGENTS.md               # AI エージェント用の指示
└── README.md               # このファイル
```

## bootc リポジトリ

`bootc/` ディレクトリは bootc リポジトリのサブモジュールです。

```bash
# サブモジュールの初期化
git submodule update --init --recursive

# bootc ディレクトリで作業
cd bootc
git status
```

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
# ローカルでvalidate (フォーマット、clippy、docチェック)
./scripts/build_in_fedora.sh --validate

# リモートホストでビルド
./scripts/build_in_fedora.sh --remote bootc-builder

# リモートでvalidate
./scripts/build_in_fedora.sh --remote bootc-builder --validate

# Rustユニットテストを実行 (cargo test)
./scripts/build_in_fedora.sh --remote bootc-builder --test

# リリースビルド + テスト
./scripts/build_in_fedora.sh --remote bootc-builder --release --test
```

| オプション | 実行内容 |
|------------|---------|
| (なし) | `cargo build` のみ |
| `--validate` | `make validate` (フォーマット、clippy、docチェック) |
| `--test` | `cargo build` + `cargo test` (Rustユニットテスト) |
| `--completion-test` | `cargo build` + シェル補完テスト |
| `--release` | リリースビルド (最適化あり) |
| `--clean` | クリーンビルド (target削除) |

### RPM ビルド

```bash
# リモートでRPMビルド
./scripts/remote_rpm_build.sh --host bootc-builder

# RHSM機能有効でビルド (RHEL用)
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
