#!/usr/bin/env bash
# =============================================================================
# remote_rpm_build.sh - リモートでbootc RPMをビルドする自動化スクリプト
# =============================================================================
#
# 使用方法:
#   ./scripts/remote_rpm_build.sh [OPTIONS]
#
# オプション:
#   -h, --host HOST       リモートホスト (必須、または環境変数 BOOTC_BUILD_HOST で設定)
#   -s, --skip-vendor     vendor tarballの再生成をスキップ
#   -c, --clean           リモートのビルドディレクトリをクリーンアップ
#   --rhsm                rhsm機能を有効化 (bootc internals publish-rhsm-facts)
#   --help                このヘルプを表示
#
# 前提条件:
#   - ローカルにRust/Cargoがインストールされていること
#   - SSH config でリモートホストが設定されていること (例: ~/.ssh/config)
#   - リモートにPodmanがインストールされていること
#   - リモートにbootc-fedora-builder:fedoraイメージがあること
#
# =============================================================================

set -euo pipefail

# デフォルト設定
# SSH config で設定したホスト名を使用 (例: ~/.ssh/config に Host bootc-builder として定義)
REMOTE_HOST="${BOOTC_BUILD_HOST:-}"
SKIP_VENDOR=false
CLEAN_BUILD=false
SKIP_TEST=false
ENABLE_RHSM=false
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# bootcソースコードはworkspace/bootc/に配置されている
PROJECT_ROOT="$WORKSPACE_ROOT/bootc"
WORK_DIR="/tmp/bootc-rpm-build-$$"
REMOTE_WORK_DIR="bootc-srpm-work"
VERSION="1.11.0"

# カラー出力
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

log_info() { echo -e "${BLUE}[INFO]${NC} $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }

# ヘルプ表示
show_help() {
    cat << 'HELP'
使用方法:
  ./scripts/remote_rpm_build.sh [OPTIONS]

オプション:
  -h, --host HOST       リモートホスト (必須、または環境変数 BOOTC_BUILD_HOST で設定)
  -s, --skip-vendor     vendor tarballの再生成をスキップ
  -c, --clean           リモートのビルドディレクトリをクリーンアップ
  --rhsm                rhsm機能を有効化 (bootc internals publish-rhsm-facts)
  --skip-test           シェル補完テストをスキップ
  --help                このヘルプを表示

例:
  # SSH config で設定したホスト名を使用
  ./scripts/remote_rpm_build.sh --host bootc-builder

  # RHEL用にrhsm機能を有効にしてビルド
  ./scripts/remote_rpm_build.sh --host bootc-builder --rhsm

  # vendor tarballの再生成をスキップ
  ./scripts/remote_rpm_build.sh --host bootc-builder --skip-vendor

  # クリーンビルド
  ./scripts/remote_rpm_build.sh --host bootc-builder --clean

前提条件:
  - ローカルにRust/Cargoがインストールされていること
  - SSH config でリモートホストが設定されていること
  - リモートにPodmanがインストールされていること
  - リモートにbootc-fedora-builder:fedoraイメージがあること

SSH config の設定例 (~/.ssh/config):
  Host bootc-builder
      HostName 192.168.1.100
      User builder
      IdentityFile ~/.ssh/id_rsa

詳細は docs/REMOTE_RPM_BUILD.md を参照してください。
HELP
    exit 0
}

# 引数パース
while [[ $# -gt 0 ]]; do
    case $1 in
        -h|--host)
            REMOTE_HOST="$2"
            shift 2
            ;;
        -s|--skip-vendor)
            SKIP_VENDOR=true
            shift
            ;;
        -c|--clean)
            CLEAN_BUILD=true
            shift
            ;;
        -t|--skip-test)
            SKIP_TEST=true
            shift
            ;;
        --rhsm)
            ENABLE_RHSM=true
            shift
            ;;
        --help)
            show_help
            ;;
        *)
            log_error "Unknown option: $1"
            exit 1
            ;;
    esac
done

# ホストが指定されているかチェック
if [[ -z "$REMOTE_HOST" ]]; then
    log_error "リモートホストが指定されていません"
    echo ""
    echo "以下のいずれかの方法でホストを指定してください:"
    echo "  1. コマンドライン引数: --host bootc-builder"
    echo "  2. 環境変数: export BOOTC_BUILD_HOST=bootc-builder"
    echo ""
    echo "SSH config の設定例 (~/.ssh/config):"
    echo "  Host bootc-builder"
    echo "      HostName 192.168.1.100"
    echo "      User builder"
    echo ""
    exit 1
fi

# SSH config で設定されたホストを使用するため、厳格なホストキーチェックは不要
SSH_OPTS=(-o LogLevel=ERROR)

cleanup() {
    log_info "Cleaning up temporary files..."
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

# =============================================================================
# Step 0: 事前確認 (リモート接続、レジストリログイン)
# =============================================================================
step0_precheck() {
    echo ""
    echo "=============================================="
    echo " 事前確認"
    echo "=============================================="
    
    # リモート接続確認
    echo -n "リモートホスト $REMOTE_HOST への接続... "
    if ! ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "echo 'OK'" > /dev/null 2>&1; then
        echo "NG"
        log_error "リモートホスト $REMOTE_HOST に接続できません"
        exit 1
    fi
    echo "OK"
    
    # registry.redhat.io ログイン確認 (テストを実行する場合のみ)
    if [[ "$SKIP_TEST" == "false" ]]; then
        echo -n "registry.redhat.io へのログイン状態... "
        local registry_ok=false
        
        # podman login --get-login で確認 (最も確実な方法)
        if ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "podman login --get-login registry.redhat.io >/dev/null 2>&1"; then
            registry_ok=true
        # イメージが既にある場合もOK
        elif ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "podman images 2>/dev/null | grep -q 'registry.redhat.io/rhel10/rhel-bootc'"; then
            registry_ok=true
        fi
        
        if [[ "$registry_ok" == "false" ]]; then
            echo "未ログイン"
            echo ""
            log_warn "registry.redhat.io にログインが必要です (補完テスト用)"
            echo ""
            echo "以下のいずれかを実行してください:"
            echo "  1. ログイン: ssh $REMOTE_HOST 'podman login registry.redhat.io'"
            echo "  2. テストをスキップ: --skip-test オプションを使用"
            echo ""
            exit 1
        else
            echo "OK"
        fi
    else
        echo "registry.redhat.io へのログイン状態... SKIP (--skip-test)"
    fi
    
    echo ""
}

# =============================================================================
# Step 1: 作業ディレクトリの準備
# =============================================================================
step1_prepare_workdir() {
    log_info "Step 1: 作業ディレクトリを準備中..."
    mkdir -p "$WORK_DIR"
    log_success "作業ディレクトリ: $WORK_DIR"
}

# =============================================================================
# Step 2: ソースディレクトリの準備
# =============================================================================
step2_prepare_source_dir() {
    log_info "Step 2: ソースディレクトリを準備中..."
    
    local src_dir="$WORK_DIR/bootc-$VERSION"
    mkdir -p "$src_dir"
    
    # macOSメタデータを除外してコピー
    rsync -a \
        --exclude='.git' \
        --exclude='vendor' \
        --exclude='target' \
        --exclude='.DS_Store' \
        --exclude='._*' \
        --exclude='.AppleDouble' \
        --exclude='remote_rpmbuild_artifacts' \
        --exclude='bootc-srpm-work' \
        --exclude='bootc-centos-stream' \
        --exclude='completions_simulation' \
        --exclude='HANDOFF.md' \
        --exclude='Containerfile.*' \
        --exclude='patches' \
        "$PROJECT_ROOT/" "$src_dir/"
    
    # .cargo ディレクトリ作成 (vendor-config.toml は Step 3 で生成)
    mkdir -p "$src_dir/.cargo"
    
    log_success "ソースディレクトリ準備完了: $src_dir"
}

# =============================================================================
# Step 3: Vendor tarball と ソースtarball の作成
# =============================================================================
step3_create_tarballs() {
    log_info "Step 3: Vendor tarball を作成中 (数分かかる場合があります)..."
    
    local src_dir="$WORK_DIR/bootc-$VERSION"
    local vendor_config="$src_dir/.cargo/vendor-config.toml"
    
    if [[ "$SKIP_VENDOR" == "true" ]]; then
        log_warn "Vendor tarball作成をスキップ"
    else
        cd "$PROJECT_ROOT"
        
        # cargo vendorを実行し、設定をvendor-config.tomlに保存
        cargo vendor --versioned-dirs > "$vendor_config" 2>/dev/null || {
            log_error "cargo vendor failed"
            exit 1
        }
        
        # vendor tarball作成
        COPYFILE_DISABLE=1 tar -cf "$WORK_DIR/bootc-$VERSION-vendor.tar" vendor
        gzip -f "$WORK_DIR/bootc-$VERSION-vendor.tar"
        
        log_success "Vendor tarball: $WORK_DIR/bootc-$VERSION-vendor.tar.gz ($(du -h "$WORK_DIR/bootc-$VERSION-vendor.tar.gz" | cut -f1))"
    fi
    
    # ソースtarball作成 (vendor-config.toml が含まれる)
    log_info "ソースtarball を作成中..."
    cd "$WORK_DIR"
    COPYFILE_DISABLE=1 tar -cf "bootc-$VERSION.tar" "bootc-$VERSION"
    gzip -f "bootc-$VERSION.tar"
    
    log_success "ソースtarball: $WORK_DIR/bootc-$VERSION.tar.gz ($(du -h "bootc-$VERSION.tar.gz" | cut -f1))"
}

# =============================================================================
# Step 4: ビルダーイメージの確認・ビルド
# =============================================================================
step4_check_remote() {
    log_info "Step 4: bootc-fedora-builder イメージを確認中..."
    
    local local_containerfile="$WORKSPACE_ROOT/containerfiles/Containerfile.fedora-builder"
    local need_build=false
    
    # ローカルContainerfileのチェックサム
    local local_checksum
    local_checksum=$(md5 -q "$local_containerfile" 2>/dev/null || md5sum "$local_containerfile" 2>/dev/null | cut -d' ' -f1)
    
    # リモートにイメージが存在するか確認
    if ! ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "podman images --format '{{.Repository}}:{{.Tag}}' | grep -q 'bootc-fedora-builder:fedora'"; then
        log_info "bootc-fedora-builder:fedora イメージが存在しません"
        need_build=true
    else
        # リモートのContainerfileチェックサムと比較
        local remote_checksum
        remote_checksum=$(ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "md5sum ~/Containerfile.fedora-builder 2>/dev/null | cut -d' ' -f1" || echo "")
        
        if [[ "$local_checksum" != "$remote_checksum" ]]; then
            log_info "Containerfileが更新されています (ローカル: ${local_checksum:0:8}, リモート: ${remote_checksum:0:8})"
            need_build=true
        fi
    fi
    
    if [[ "$need_build" == "true" ]]; then
        log_info "コンテナイメージをビルドします..."
        
        # Containerfileを転送
        scp "${SSH_OPTS[@]}" "$local_containerfile" "$REMOTE_HOST:~/"
        
        # ビルド実行
        log_info "コンテナイメージをビルド中 (数分かかります)..."
        if ! ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "cd ~ && podman build -f Containerfile.fedora-builder -t bootc-fedora-builder:fedora . 2>&1 | tail -20"; then
            log_error "コンテナイメージのビルドに失敗しました"
            exit 1
        fi
        log_success "bootc-fedora-builder:fedora イメージをビルドしました"
    else
        log_success "bootc-fedora-builder:fedora イメージ確認OK (最新)"
    fi
}

# =============================================================================
# Step 5: specファイルの準備
# =============================================================================
step5_prepare_spec() {
    log_info "Step 5: specファイルを準備中..."
    
    local spec_file="$WORK_DIR/bootc.spec"
    
    # リモートから既存のspecを取得するか、ローカルから取得
    if ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "test -f ~/$REMOTE_WORK_DIR/bootc.spec"; then
        scp "${SSH_OPTS[@]}" "$REMOTE_HOST:~/$REMOTE_WORK_DIR/bootc.spec" "$spec_file"
    elif [[ -f "$PROJECT_ROOT/contrib/packaging/bootc.spec" ]]; then
        cp "$PROJECT_ROOT/contrib/packaging/bootc.spec" "$spec_file"
    elif [[ -f "$PROJECT_ROOT/bootc.spec" ]]; then
        cp "$PROJECT_ROOT/bootc.spec" "$spec_file"
    else
        log_error "bootc.spec が見つかりません"
        exit 1
    fi
    
    # tar.gz形式に変更
    sed -i.bak "s/bootc-%{version}.tar.zstd/bootc-%{version}.tar.gz/g" "$spec_file"
    sed -i.bak "s/bootc-%{version}-vendor.tar.zstd/bootc-%{version}-vendor.tar.gz/g" "$spec_file"
    
    # パッチを無効化 (既に適用済みの場合)
    sed -i.bak "s/^Patch0:/#Patch0:/" "$spec_file"
    
    # rhsm機能を有効化 (--rhsm オプション指定時)
    if [[ "$ENABLE_RHSM" == "true" ]]; then
        log_info "rhsm機能を有効化中..."
        # %bcond_with rhsm → %bcond_without rhsm に変更して強制的に有効化
        sed -i.bak "s/%bcond_with rhsm/%bcond_without rhsm  # Force enabled for RHEL/" "$spec_file"
        log_success "rhsm機能が有効化されました (bootc internals publish-rhsm-facts)"
    fi
    
    rm -f "$spec_file.bak"
    
    log_success "specファイル準備完了"
}

# =============================================================================
# Step 6: リモートにファイルを転送
# =============================================================================
step6_transfer_files() {
    log_info "Step 6: リモートにファイルを転送中..."
    
    # リモートディレクトリの準備
    ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "mkdir -p ~/$REMOTE_WORK_DIR/rpmbuild/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS}"
    
    if [[ "$CLEAN_BUILD" == "true" ]]; then
        log_info "リモートのビルドディレクトリをクリーンアップ中..."
        ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "rm -rf ~/$REMOTE_WORK_DIR/rpmbuild/BUILD ~/$REMOTE_WORK_DIR/rpmbuild/BUILDROOT"
    fi
    
    # ファイル転送
    scp "${SSH_OPTS[@]}" "$WORK_DIR/bootc-$VERSION.tar.gz" "$REMOTE_HOST:~/$REMOTE_WORK_DIR/rpmbuild/SOURCES/"
    
    if [[ -f "$WORK_DIR/bootc-$VERSION-vendor.tar.gz" ]]; then
        scp "${SSH_OPTS[@]}" "$WORK_DIR/bootc-$VERSION-vendor.tar.gz" "$REMOTE_HOST:~/$REMOTE_WORK_DIR/rpmbuild/SOURCES/"
    fi
    
    scp "${SSH_OPTS[@]}" "$WORK_DIR/bootc.spec" "$REMOTE_HOST:~/$REMOTE_WORK_DIR/rpmbuild/SPECS/"
    
    # パッチファイルが必要な場合
    if [[ -f "$PROJECT_ROOT/0000-test-soft-reboot-selinux-policy.patch" ]]; then
        scp "${SSH_OPTS[@]}" "$PROJECT_ROOT/0000-test-soft-reboot-selinux-policy.patch" "$REMOTE_HOST:~/$REMOTE_WORK_DIR/rpmbuild/SOURCES/"
    fi
    
    # 権限設定
    ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "chmod -R 777 ~/$REMOTE_WORK_DIR/rpmbuild"
    
    log_success "ファイル転送完了"
}

# =============================================================================
# Step 7: RPMビルド実行
# =============================================================================
step7_run_build() {
    log_info "Step 7: RPMビルドを実行中 (5-10分かかります)..."
    
    local build_cmd="podman run --rm --user 0 --entrypoint /bin/bash \
        --security-opt label=disable \
        -v ~/\$REMOTE_WORK_DIR/rpmbuild:/tmp/rpmbuild \
        localhost/bootc-fedora-builder:fedora \
        -c 'rpmbuild -ba --define \"_topdir /tmp/rpmbuild\" /tmp/rpmbuild/SPECS/bootc.spec'"
    
    # ビルド実行
    ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "
        export REMOTE_WORK_DIR='$REMOTE_WORK_DIR'
        rm -rf ~/$REMOTE_WORK_DIR/rpmbuild/BUILD ~/$REMOTE_WORK_DIR/rpmbuild/BUILDROOT
        $build_cmd > /tmp/rpm-build.log 2>&1
        EXIT_CODE=\$?
        if [ \$EXIT_CODE -ne 0 ]; then
            echo 'BUILD_FAILED'
            tail -50 /tmp/rpm-build.log
        else
            echo 'BUILD_SUCCESS'
        fi
        exit \$EXIT_CODE
    " 2>&1 | tee "$WORK_DIR/build.log"
    
    if grep -q "BUILD_FAILED" "$WORK_DIR/build.log"; then
        log_error "RPMビルドに失敗しました"
        log_info "詳細ログ: $WORK_DIR/build.log"
        exit 1
    fi
    
    log_success "RPMビルド完了"
}

# =============================================================================
# Step 8: 成果物の取得
# =============================================================================
step8_fetch_artifacts() {
    log_info "Step 8: ビルド成果物を取得中..."
    
    local artifacts_dir="$PROJECT_ROOT/remote_rpmbuild_artifacts/$(date +%Y%m%d_%H%M%S)"
    mkdir -p "$artifacts_dir"
    
    scp -r "${SSH_OPTS[@]}" "$REMOTE_HOST:~/$REMOTE_WORK_DIR/rpmbuild/RPMS" "$artifacts_dir/" || true
    scp -r "${SSH_OPTS[@]}" "$REMOTE_HOST:~/$REMOTE_WORK_DIR/rpmbuild/SRPMS" "$artifacts_dir/" || true
    
    log_success "成果物を取得しました: $artifacts_dir"
    
    echo ""
    echo "=============================================="
    echo "ビルド成果物:"
    echo "=============================================="
    find "$artifacts_dir" -name "*.rpm" -exec ls -lh {} \;
}

# =============================================================================
# Step 9: シェル補完テスト (bash, zsh, fish) + rhsm機能確認
# =============================================================================
step9_test_completion() {
    if [[ "$SKIP_TEST" == "true" ]]; then
        log_warn "Step 9: テストをスキップ (--skip-test)"
        return 0
    fi
    
    log_info "Step 9: シェル補完テストを実行中 (bash, zsh, fish)..."
    
    # テストスクリプトを呼び出す
    if [[ -f "$SCRIPT_DIR/test_completion_remote.sh" ]]; then
        "$SCRIPT_DIR/test_completion_remote.sh" \
            --host "$REMOTE_HOST" \
            --rpm-dir "\$HOME/$REMOTE_WORK_DIR/rpmbuild/RPMS/x86_64"
    else
        log_warn "test_completion_remote.sh が見つかりません。簡易テストを実行..."
        
        # 簡易テスト
        local test_result
        test_result=$(ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "
            podman run --rm --entrypoint /bin/bash \
                --security-opt label=disable \
                -v \$HOME/$REMOTE_WORK_DIR/rpmbuild/RPMS/x86_64:/rpms:ro \
                registry.redhat.io/rhel10/rhel-bootc:latest \
                -c '
                    rpm -Uvh --force /rpms/bootc-*.x86_64.rpm 2>/dev/null
                    echo \"VERSION: \$(/usr/bin/bootc --version)\"
                    if /usr/bin/bootc completion bash > /dev/null 2>&1; then
                        echo \"COMPLETION: OK\"
                    else
                        echo \"COMPLETION: MISSING\"
                    fi
                '
        " 2>&1)
        
        echo "$test_result"
        
        if echo "$test_result" | grep -q "COMPLETION: OK"; then
            log_success "bootc completion: 動作OK"
        else
            log_warn "bootc completion: 問題あり"
        fi
    fi
    
    # rhsm機能の確認 (--rhsm オプション指定時)
    if [[ "$ENABLE_RHSM" == "true" ]]; then
        log_info "rhsm機能 (publish-rhsm-facts) を確認中..."
        
        local rhsm_result
        rhsm_result=$(ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "
            podman run --rm --entrypoint /bin/bash \
                --security-opt label=disable \
                -v \$HOME/$REMOTE_WORK_DIR/rpmbuild/RPMS/x86_64:/rpms:ro \
                registry.redhat.io/rhel10/rhel-bootc:latest \
                -c '
                    rpm -Uvh --force /rpms/bootc-*.x86_64.rpm 2>/dev/null
                    if /usr/bin/bootc internals --help 2>&1 | grep -q publish-rhsm-facts; then
                        echo \"RHSM: OK\"
                        /usr/bin/bootc internals --help | grep publish-rhsm-facts
                    else
                        echo \"RHSM: MISSING\"
                    fi
                '
        " 2>&1)
        
        echo "$rhsm_result"
        
        if echo "$rhsm_result" | grep -q "RHSM: OK"; then
            log_success "publish-rhsm-facts: 有効"
        else
            log_error "publish-rhsm-facts: 無効 (--rhsm オプションが正しく適用されていません)"
            return 1
        fi
    fi
}

# =============================================================================
# メイン処理
# =============================================================================
main() {
    echo ""
    echo "=============================================="
    echo " bootc Remote RPM Build"
    echo "=============================================="
    echo "Remote Host: $REMOTE_HOST"
    echo "Version: $VERSION"
    echo "Skip Vendor: $SKIP_VENDOR"
    echo "Clean Build: $CLEAN_BUILD"
    echo "Skip Test: $SKIP_TEST"
    echo "Enable RHSM: $ENABLE_RHSM"
    echo "=============================================="
    
    # 事前確認 (接続、レジストリログイン)
    step0_precheck
    
    step1_prepare_workdir
    step2_prepare_source_dir
    step3_create_tarballs
    step4_check_remote
    step5_prepare_spec
    step6_transfer_files
    step7_run_build
    step8_fetch_artifacts
    step9_test_completion
    
    echo ""
    log_success "すべてのステップが正常に完了しました！"
    echo ""
}

main "$@"

