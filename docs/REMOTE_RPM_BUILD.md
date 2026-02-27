# リモートRPMビルド手順書

このドキュメントは、bootcのソースコードをリモートサーバーでRPMとしてビルドする手順を説明します。

## 前提条件

### ローカル環境
- macOS または Linux
- Rust/Cargo がインストール済み
- rsync, gzip, tar がインストール済み

### リモート環境
- RHEL10 または CentOS Stream 10
- Podman がインストール済み
- SSHアクセスが可能
- `bootc-fedora-builder:fedora` コンテナイメージがビルド済み

## クイックスタート

### SSH config の設定

まず、SSH config でリモートホストを設定してください (~/.ssh/config):

```
Host bootc-builder
    HostName 192.168.1.100
    User builder
    IdentityFile ~/.ssh/id_rsa
```

### 自動スクリプトを使用する場合

```bash
# SSH config で設定したホストを使用
./scripts/remote_rpm_build.sh --host bootc-builder

# RHEL用にrhsm機能を有効にしてビルド (bootc internals publish-rhsm-facts)
./scripts/remote_rpm_build.sh --host bootc-builder --rhsm

# 環境変数で設定
export BOOTC_BUILD_HOST=bootc-builder
./scripts/remote_rpm_build.sh

# vendor tarballの再生成をスキップ（既にリモートにある場合）
./scripts/remote_rpm_build.sh --host bootc-builder --skip-vendor

# クリーンビルド
./scripts/remote_rpm_build.sh --host bootc-builder --clean
```

### オプション一覧

| オプション | 説明 |
|-----------|------|
| `-h, --host HOST` | リモートホスト (必須) |
| `-s, --skip-vendor` | vendor tarball再生成をスキップ |
| `-c, --clean` | クリーンビルド |
| `--rhsm` | rhsm機能を有効化 (RHEL用) |
| `--skip-test` | シェル補完テストをスキップ |

## 手動手順

### Step 1: ソースtarballの作成

```bash
# macOSメタデータを除外してtarball作成
cd /path/to/bootc
mkdir -p /tmp/bootc-rpm-build
rsync -a \
    --exclude='.git' \
    --exclude='vendor' \
    --exclude='target' \
    --exclude='.DS_Store' \
    --exclude='._*' \
    . /tmp/bootc-rpm-build/bootc-1.11.0/

# tarball作成（macOSリソースフォーク無効）
cd /tmp/bootc-rpm-build
COPYFILE_DISABLE=1 tar -czf bootc-1.11.0.tar.gz bootc-1.11.0
```

### Step 2: Vendor tarballの作成

```bash
cd /path/to/bootc

# 依存パッケージをvendorディレクトリにダウンロード
cargo vendor --versioned-dirs

# tarball作成
COPYFILE_DISABLE=1 tar -czf /tmp/bootc-rpm-build/bootc-1.11.0-vendor.tar.gz vendor
```

### Step 3: .cargo/vendor-config.toml の確認

ソースディレクトリに `.cargo/vendor-config.toml` が必要です:

```toml
[source.crates-io]
replace-with = "vendored-sources"

[source."git+https://github.com/containers/composefs-rs?rev=0f636031a1ec81cdd9e7f674909ef6b75c2642cb"]
git = "https://github.com/containers/composefs-rs"
rev = "0f636031a1ec81cdd9e7f674909ef6b75c2642cb"
replace-with = "vendored-sources"

[source.vendored-sources]
directory = "vendor"
```

### Step 4: specファイルの準備

```bash
# specファイルをコピー
cp bootc.spec /tmp/bootc-rpm-build/

# tar.gz形式に変更
sed -i 's/bootc-%{version}.tar.zstd/bootc-%{version}.tar.gz/g' /tmp/bootc-rpm-build/bootc.spec
sed -i 's/bootc-%{version}-vendor.tar.zstd/bootc-%{version}-vendor.tar.gz/g' /tmp/bootc-rpm-build/bootc.spec

# パッチを無効化（既に適用済みの場合）
sed -i 's/^Patch0:/#Patch0:/' /tmp/bootc-rpm-build/bootc.spec
```

### Step 5: リモートにファイルを転送

```bash
# SSH config で設定したホスト名を使用
REMOTE=bootc-builder
REMOTE_DIR=bootc-srpm-work

# ディレクトリ準備
ssh $REMOTE "mkdir -p ~/$REMOTE_DIR/rpmbuild/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS}"

# ファイル転送
scp /tmp/bootc-rpm-build/bootc-1.11.0.tar.gz $REMOTE:~/$REMOTE_DIR/rpmbuild/SOURCES/
scp /tmp/bootc-rpm-build/bootc-1.11.0-vendor.tar.gz $REMOTE:~/$REMOTE_DIR/rpmbuild/SOURCES/
scp /tmp/bootc-rpm-build/bootc.spec $REMOTE:~/$REMOTE_DIR/rpmbuild/SPECS/

# 権限設定
ssh $REMOTE "chmod -R 777 ~/$REMOTE_DIR/rpmbuild"
```

### Step 6: RPMビルド実行

```bash
ssh $REMOTE "
    podman run --rm --user 0 --entrypoint /bin/bash \
        --security-opt label=disable \
        -v ~/$REMOTE_DIR/rpmbuild:/tmp/rpmbuild \
        localhost/bootc-fedora-builder:fedora \
        -c 'rpmbuild -ba --define \"_topdir /tmp/rpmbuild\" /tmp/rpmbuild/SPECS/bootc.spec'
"
```

### Step 7: 成果物の確認

```bash
ssh $REMOTE "ls -la ~/$REMOTE_DIR/rpmbuild/RPMS/x86_64/"
```

## トラブルシューティング

### パッチ適用エラー

```
1 out of 1 hunk FAILED -- saving rejects to file ...
```

**原因**: パッチが既にソースに適用されている  
**解決策**: specファイルの `Patch0:` 行をコメントアウト

```bash
sed -i 's/^Patch0:/#Patch0:/' bootc.spec
```

### SELinux権限エラー

```
Permission denied
```

**解決策**: `--security-opt label=disable` オプションを使用

### macOSメタデータエラー

```
stream did not contain valid UTF-8
```

**原因**: macOSのリソースフォーク（`._*` ファイル）が含まれている  
**解決策**: 以下の3段階で完全に除去する

```bash
# 1. macOS拡張属性を事前に除去
xattr -rc vendor 2>/dev/null || true
xattr -rc bootc-$VERSION 2>/dev/null || true

# 2. COPYFILE_DISABLE=1 でリソースフォーク生成を抑止
# 3. --no-xattrs で拡張属性ヘッダーの書き込みを防止
COPYFILE_DISABLE=1 tar --no-xattrs -czf archive.tar.gz directory/
```

`COPYFILE_DISABLE=1` だけでは既存の拡張属性が残る場合があり、
Linux側で "unknown extended header keyword" 警告が出ることがある。
`xattr -rc` と `--no-xattrs` を併用することで完全に抑止できる。

### コンテナのENTRYPOINT問題

**原因**: Containerfileに `ENTRYPOINT ["/bin/bash", "-lc"]` が設定されている  
**解決策**: `--entrypoint /bin/bash` で上書き

### RHSM機能の有効化 (%bcond の注意点)

specファイルで RHSM機能 (`bootc internals publish-rhsm-facts`) を
有効化するには、`%bcond_with rhsm` を `%bcond_without rhsm` に書き換える。

```bash
sed -i 's/%bcond_with rhsm/%bcond_without rhsm/' bootc.spec
```

**注意**: RPM specの `%bcond` マクロは直感に反する命名規則を持つ:
- `%bcond_with foo` = foo は**デフォルト無効**（`--with foo` で有効化）
- `%bcond_without foo` = foo は**デフォルト有効**（`--without foo` で無効化）

つまり「rhsmを有効にしたい」場合は `_without` に変更する。

### RPMビルド用コンテナの依存パッケージ

`bootc-fedora-builder:fedora` イメージには以下の特殊な依存が必要:

| パッケージ | 用途 |
|-----------|------|
| `cargo-rpm-macros` | Rust RPMビルドマクロ (`%cargo_prep`, `%cargo_build` 等) |
| `golang-github-cpuguy83-md2man` | manページ生成 (markdown → roff 変換) |

これらが不足すると `rpmbuild` 時にマクロ展開エラーや
manページ生成エラーが発生する。

### コンテナイメージの更新検知

リモートのコンテナイメージが最新かどうかを判定するには、
Containerfile のチェックサムを比較する:

```bash
# ローカルのチェックサム
LOCAL_SUM=$(md5 -q Containerfile.fedora-builder)

# リモートのチェックサム
REMOTE_SUM=$(ssh $REMOTE "md5sum ~/Containerfile.fedora-builder | cut -d' ' -f1")

if [[ "$LOCAL_SUM" != "$REMOTE_SUM" ]]; then
    echo "Containerfile が更新されています。イメージを再ビルドします。"
fi
```

イメージの存在確認 (`podman images | grep ...`) だけでは、
Containerfile 更新後も古いイメージを使い続ける問題がある。

## コンテナイメージのビルド

`bootc-fedora-builder:fedora` イメージがない場合:

```bash
# Containerfile.fedora-builder をリモートに転送
scp Containerfile.fedora-builder $REMOTE:~/$REMOTE_DIR/

# リモートでビルド
ssh $REMOTE "cd ~/$REMOTE_DIR && podman build -f Containerfile.fedora-builder -t bootc-fedora-builder:fedora ."
```

## ビルド成果物

成功すると以下のRPMが生成されます:

| ファイル | 説明 |
|---------|------|
| `bootc-1.11.0-1.fc43.x86_64.rpm` | メインパッケージ |
| `bootc-debuginfo-1.11.0-1.fc43.x86_64.rpm` | デバッグ情報 |
| `bootc-debugsource-1.11.0-1.fc43.x86_64.rpm` | デバッグソース |
| `system-reinstall-bootc-1.11.0-1.fc43.x86_64.rpm` | システム再インストール用 |

## 動作確認

### 自動テスト

`remote_rpm_build.sh` のStep 9で自動的に以下のテストが実行されます:

1. RPMのインストール
2. `bootc --version` でバージョン確認
3. `bootc completion bash` が動作するか確認

テストをスキップするには `--skip-test` オプションを使用します。

### 手動テスト

```bash
# コンテナ内でRPMをインストールしてテスト
ssh $REMOTE "
    podman run --rm --entrypoint /bin/bash \
        --security-opt label=disable \
        -v ~/bootc-srpm-work/rpmbuild/RPMS/x86_64:/rpms:ro \
        registry.redhat.io/rhel10/rhel-bootc:latest \
        -c '
            rpm -Uvh --force /rpms/bootc-*.x86_64.rpm
            bootc --version
            
            # 補完スクリプト生成テスト
            bootc completion bash > /tmp/bootc.bash
            bootc completion zsh > /tmp/_bootc
            bootc completion fish > /tmp/bootc.fish
        '
"
```

