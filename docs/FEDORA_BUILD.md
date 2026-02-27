# Fedoraコンテナでのビルド・テスト手順

このドキュメントは、bootcのソースコードをFedoraコンテナ内でビルド・テストする手順を説明します。

## 概要

- **目的**: PRのためのコード変更をFedora環境で検証
- **RPMビルド不要**: 純粋なCargoビルドとテスト
- **コンテナ利用**: ローカル環境を汚さずにビルド
- **リモート実行対応**: Podmanが動作するリモートホストで実行可能

## 前提条件

- **リモート実行**: SSHアクセス可能なLinuxホスト（Podman必須）
- **ローカル実行**: Podman がインストールされていること

## クイックスタート

### SSH config の設定

まず、SSH config でリモートホストを設定してください (~/.ssh/config):

```
Host bootc-builder
    HostName 192.168.1.100
    User builder
    IdentityFile ~/.ssh/id_rsa
```

### リモートホストでビルド（推奨）

```bash
# デバッグビルド + 補完テスト
./scripts/build_in_fedora.sh --remote bootc-builder --completion-test

# リリースビルド + 補完テスト
./scripts/build_in_fedora.sh --remote bootc-builder --release --completion-test

# フルテスト
./scripts/build_in_fedora.sh -r bootc-builder --release --test --completion-test

# Validate (PRプッシュ前に推奨)
./scripts/build_in_fedora.sh -r bootc-builder --validate
```

### ローカルでビルド（Podman必須）

```bash
# デバッグビルド
./scripts/build_in_fedora.sh

# リリースビルド
./scripts/build_in_fedora.sh --release

# ビルド + シェル補完テスト
./scripts/build_in_fedora.sh --completion-test

# Validate (フォーマット、clippy、doc生成)
./scripts/build_in_fedora.sh --validate
```

### オプション一覧

| オプション | 説明 |
|-----------|------|
| `-r, --remote HOST` | リモートホストで実行 (SSH config で設定したホスト名) |
| `--release` | リリースビルド (最適化あり) |
| `--test` | ユニットテストを実行 |
| `--completion-test` | シェル補完テストを実行 |
| `--validate` | Validateを実行 (フォーマット、clippy、doc生成など) |
| `--clean` | target ディレクトリを削除してからビルド |
| `--no-cache` | コンテナイメージをキャッシュなしでビルド |

## 手動手順

### Step 1: Containerfile の作成

```bash
cat > Containerfile.fedora-dev << 'EOF'
FROM registry.fedoraproject.org/fedora:latest

ENV HOME=/root \
    CARGO_HOME=/root/.cargo \
    RUSTUP_HOME=/root/.rustup \
    PATH=/root/.cargo/bin:$PATH

RUN dnf -y update && \
    dnf -y install \
        gcc gcc-c++ make cmake pkgconfig \
        ostree-devel glib2-devel openssl-devel libcurl-devel \
        zlib-devel libzstd-devel libffi-devel \
        bash-completion zsh fish \
        git curl jq ca-certificates which \
        && \
    dnf clean all

RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y && \
    rustup toolchain install stable && \
    rustup default stable

WORKDIR /work
CMD ["/bin/bash"]
EOF
```

### Step 2: コンテナイメージのビルド

```bash
podman build -t bootc-fedora-builder:latest -f Containerfile.fedora-dev .
```

### Step 3: Cargoビルド

```bash
# デバッグビルド
podman run --rm -v $(pwd):/work:Z -w /work bootc-fedora-builder:latest \
    cargo build

# リリースビルド
podman run --rm -v $(pwd):/work:Z -w /work bootc-fedora-builder:latest \
    cargo build --release
```

### Step 4: テスト実行

```bash
# ユニットテスト
podman run --rm -v $(pwd):/work:Z -w /work bootc-fedora-builder:latest \
    cargo test

# 特定のテストのみ
podman run --rm -v $(pwd):/work:Z -w /work bootc-fedora-builder:latest \
    cargo test test_generate_completion
```

### Step 5: シェル補完テスト

```bash
# コンテナ内でインタラクティブにテスト
podman run --rm -it -v $(pwd):/work:Z -w /work bootc-fedora-builder:latest bash

# コンテナ内で:
./target/debug/bootc --version
./target/debug/bootc completion bash
./target/debug/bootc completion zsh
./target/debug/bootc completion fish
```

## ビルド成果物

| パス | 説明 |
|-----|------|
| `target/debug/bootc` | デバッグビルド |
| `target/release/bootc` | リリースビルド |

## シェル補完テストの詳細

スクリプトは以下を検証します:

1. **Bash**: `_bootc` 関数が定義され、補完候補が正しく返される
2. **Zsh**: 補完ファイルに `commands=(...)` 形式でサブコマンドが定義されている
3. **Fish**: `complete -c bootc -a '...'` 形式でサブコマンドが定義されている

### 期待されるサブコマンド

- `install`, `upgrade`, `status`, `switch`, `rollback`
- `container`, `edit`, `usr-overlay`

## トラブルシューティング

### SELinux エラー (Fedora/RHEL ホストの場合)

```
Permission denied
```

SELinux対応には2つのアプローチがある:

**方法1: `:Z` ボリュームマウントオプション**

```bash
podman run -v $(pwd):/work:Z ...
```

`:Z` はマウント先のSELinuxラベルを `container_file_t` に再設定する。
ホスト側のファイルラベルが変更される点に注意。

**方法2: `--security-opt label=disable`**

```bash
podman run --security-opt label=disable -v $(pwd):/work ...
```

SELinuxチェック自体を無効化する。ホスト側のファイルラベルは変更されない。

**使い分け**:
- `:Z` は開発用コンテナ（ホストのソースをマウントしてビルドする場合）向き
- `--security-opt label=disable` はRPMビルド等、ホストファイルの
  ラベル変更を避けたい場合に適する
- スクリプト `build_in_fedora.sh` と `remote_rpm_build.sh` では後者を使用

### Rust バージョンエラー

```
error: package `xxx` requires rustc 1.84.0
```

**解決策**: コンテナを再ビルド

```bash
podman build --no-cache -t bootc-fedora-builder:latest -f Containerfile.fedora-dev .
```

### 依存関係のコンパイルエラー

```
error: could not compile `ostree`
```

**解決策**: 必要なシステムライブラリを確認

```bash
podman run --rm bootc-fedora-builder:latest rpm -qa | grep -E "ostree|glib2|openssl"
```

## CI/CD での使用

```yaml
# GitHub Actions example
jobs:
  build:
    runs-on: ubuntu-latest
    container:
      image: registry.fedoraproject.org/fedora:latest
    steps:
      - uses: actions/checkout@v4
      - name: Install dependencies
        run: |
          dnf -y install gcc gcc-c++ make pkgconfig \
            ostree-devel glib2-devel openssl-devel \
            zlib-devel libzstd-devel curl
          curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
          source $HOME/.cargo/env
      - name: Build
        run: cargo build --release
      - name: Test
        run: cargo test
```

