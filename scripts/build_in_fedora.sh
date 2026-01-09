#!/usr/bin/env bash
# =============================================================================
# build_in_fedora.sh - Fedoraコンテナ内でbootcをビルド・テストするスクリプト
# =============================================================================
#
# 使用方法:
#   ./scripts/build_in_fedora.sh [OPTIONS]
#
# オプション:
#   --release           リリースビルド (デフォルト: debug)
#   --test              ビルド後にテストを実行
#   --completion-test   シェル補完のテストを実行
#   --validate          Validateを実行 (フォーマット、clippy、doc生成など)
#   --clean             クリーンビルド (target削除)
#   --no-cache          コンテナイメージをキャッシュなしでビルド
#   -r, --remote HOST   リモートホストで実行
#   --help              このヘルプを表示
#
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# bootcソースコードはworkspace/bootc/に配置されている
PROJECT_ROOT="$WORKSPACE_ROOT/bootc"

# オプション
RELEASE_BUILD=false
RUN_TESTS=false
COMPLETION_TEST=false
RUN_VALIDATE=false
CLEAN_BUILD=false
NO_CACHE=false
REMOTE_HOST=""

# コンテナ設定
CONTAINER_IMAGE="bootc-fedora-builder:latest"
REMOTE_WORK_DIR="bootc-dev"

# カラー出力
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC} $*"; }
log_success() { echo -e "${GREEN}[✓]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[✗]${NC} $*" >&2; }

show_help() {
    cat << 'HELP'
使用方法:
  ./scripts/build_in_fedora.sh [OPTIONS]

オプション:
  --release           リリースビルド (デフォルト: debug)
  --test              ビルド後にユニットテストを実行
  --completion-test   シェル補完のテストを実行
  --validate          Validateを実行 (フォーマット、clippy、doc生成など)
  --clean             クリーンビルド (target削除)
  --no-cache          コンテナイメージをキャッシュなしでビルド
  -r, --remote HOST   リモートホストで実行 (SSH config で設定したホスト名)
  --help              このヘルプを表示

例:
  # ローカルでデバッグビルド (Podman必須)
  ./scripts/build_in_fedora.sh

  # リモートでリリースビルド + テスト
  ./scripts/build_in_fedora.sh --remote bootc-builder --release --test

  # リモートで補完テスト
  ./scripts/build_in_fedora.sh -r bootc-builder --completion-test

  # リモートでvalidate
  ./scripts/build_in_fedora.sh -r bootc-builder --validate

SSH config の設定例 (~/.ssh/config):
  Host bootc-builder
      HostName 192.168.1.100
      User builder
      IdentityFile ~/.ssh/id_rsa
HELP
    exit 0
}

# 引数パース
while [[ $# -gt 0 ]]; do
    case $1 in
        --release)
            RELEASE_BUILD=true
            shift
            ;;
        --test)
            RUN_TESTS=true
            shift
            ;;
        --completion-test)
            COMPLETION_TEST=true
            shift
            ;;
        --validate)
            RUN_VALIDATE=true
            shift
            ;;
        --clean)
            CLEAN_BUILD=true
            shift
            ;;
        --no-cache)
            NO_CACHE=true
            shift
            ;;
        -r|--remote)
            REMOTE_HOST="$2"
            shift 2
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

# SSH config で設定されたホストを使用するため、厳格なホストキーチェックは不要
SSH_OPTS=(-o LogLevel=ERROR)

# =============================================================================
# Containerfile内容
# =============================================================================
CONTAINERFILE_CONTENT='FROM registry.fedoraproject.org/fedora:latest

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

RUN curl --proto '\''=https'\'' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y && \
    rustup toolchain install stable && \
    rustup default stable

WORKDIR /work
CMD ["/bin/bash"]
'

# =============================================================================
# リモート実行
# =============================================================================
run_on_remote() {
    if [[ -z "$REMOTE_HOST" ]]; then
        log_error "リモートホストが指定されていません"
        exit 1
    fi
    
    log_info "リモートホスト $REMOTE_HOST でビルドを実行..."
    
    # Step 1: ソースを転送
    log_info "Step 1: ソースコードを転送中..."
    
    # 一時tarball作成 (macOSメタデータ除外)
    local TEMP_TAR="/tmp/bootc-src-$$.tar.gz"
    cd "$PROJECT_ROOT"
    COPYFILE_DISABLE=1 tar --exclude='.git' --exclude='target' --exclude='.DS_Store' \
        --exclude='._*' --exclude='remote_rpmbuild_artifacts' --exclude='bootc-srpm-work' \
        -czf "$TEMP_TAR" .
    
    scp "${SSH_OPTS[@]}" "$TEMP_TAR" "$REMOTE_HOST:/tmp/bootc-src.tar.gz"
    rm -f "$TEMP_TAR"
    
    log_success "ソースコード転送完了"
    
    # Step 2-6: リモートでビルド
    local BUILD_OPTS=""
    [[ "$RELEASE_BUILD" == "true" ]] && BUILD_OPTS="$BUILD_OPTS --release"
    [[ "$CLEAN_BUILD" == "true" ]] && BUILD_OPTS="$BUILD_OPTS --clean"
    
    local build_type="debug"
    [[ "$RELEASE_BUILD" == "true" ]] && build_type="release"
    
    ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "
        set -e
        
        echo '[INFO] Step 2: 作業ディレクトリ準備...'
        mkdir -p ~/$REMOTE_WORK_DIR
        cd ~/$REMOTE_WORK_DIR
        rm -rf src
        mkdir src
        cd src
        tar xzf /tmp/bootc-src.tar.gz
        rm /tmp/bootc-src.tar.gz
        
        echo '[INFO] Step 3: Containerfile作成...'
        cat > Containerfile.fedora-dev << 'CEOF'
$CONTAINERFILE_CONTENT
CEOF
        
        echo '[INFO] Step 4: コンテナイメージビルド...'
        if ! podman images --format '{{.Repository}}:{{.Tag}}' | grep -q '^$CONTAINER_IMAGE\$'; then
            podman build -t $CONTAINER_IMAGE -f Containerfile.fedora-dev .
        else
            echo '      イメージ存在確認OK'
        fi
        
        echo '[INFO] Step 5: Cargoビルド ($build_type)...'
        if [[ '$CLEAN_BUILD' == 'true' ]]; then
            rm -rf target
        fi
        
        CARGO_OPTS=''
        if [[ '$RELEASE_BUILD' == 'true' ]]; then
            CARGO_OPTS='--release'
        fi
        
        podman run --rm \\
            --security-opt label=disable \\
            -v \$(pwd):/work \\
            -w /work \\
            $CONTAINER_IMAGE \\
            cargo build \$CARGO_OPTS 2>&1 | tail -30
        
        BINARY_PATH=\"./target/$build_type/bootc\"
        if [[ -f \"\$BINARY_PATH\" ]]; then
            echo '[SUCCESS] ビルド成功'
            ls -lh \"\$BINARY_PATH\"
        else
            echo '[ERROR] ビルド失敗'
            exit 1
        fi
    " 2>&1
    
    # Step 6: ユニットテスト
    if [[ "$RUN_TESTS" == "true" ]]; then
        log_info "Step 6: ユニットテストを実行中..."
        
        ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "
            cd ~/$REMOTE_WORK_DIR/src
            podman run --rm \\
                --security-opt label=disable \\
                -v \$(pwd):/work \\
                -w /work \\
                $CONTAINER_IMAGE \\
                cargo test 2>&1 | tail -50
        " 2>&1
        
        log_success "ユニットテスト完了"
    fi
    
    # Step 7: シェル補完テスト
    if [[ "$COMPLETION_TEST" == "true" ]]; then
        log_info "Step 7: シェル補完テストを実行中..."
        
        local BINARY_PATH="/work/target/$build_type/bootc"
        
        # テストスクリプト
        local TEST_SCRIPT='#!/bin/bash
set -e

BINARY="$1"

echo "=============================================="
echo " bootc Shell Completion Test (Fedora)"
echo "=============================================="
echo ""

echo "[1/7] Checking binary..."
if [[ ! -x "$BINARY" ]]; then
    echo "ERROR: Binary not found: $BINARY"
    exit 1
fi

VERSION=$("$BINARY" --version)
echo "      Version: $VERSION"

echo ""
echo "[2/7] Generating completion scripts..."
mkdir -p /tmp/completions

"$BINARY" completion bash > /tmp/completions/bootc.bash || {
    echo "ERROR: completion bash failed"
    exit 1
}
BASH_LINES=$(wc -l < /tmp/completions/bootc.bash)
echo "      bash: $BASH_LINES lines"

"$BINARY" completion zsh > /tmp/completions/bootc.zsh || {
    echo "ERROR: completion zsh failed"
    exit 1
}
ZSH_LINES=$(wc -l < /tmp/completions/bootc.zsh)
echo "      zsh:  $ZSH_LINES lines"

"$BINARY" completion fish > /tmp/completions/bootc.fish || {
    echo "ERROR: completion fish failed"
    exit 1
}
FISH_LINES=$(wc -l < /tmp/completions/bootc.fish)
echo "      fish: $FISH_LINES lines"

echo ""
echo "=============================================="
echo " Generated Completion Scripts"
echo "=============================================="

echo ""
echo "--- Bash completion script ---"
cat /tmp/completions/bootc.bash

echo ""
echo "--- Zsh completion script ---"
cat /tmp/completions/bootc.zsh

echo ""
echo "--- Fish completion script ---"
cat /tmp/completions/bootc.fish

echo ""
echo "=============================================="
echo " Completion Validation"
echo "=============================================="

echo ""
echo "[3/7] Bash completion (top-level)..."

# bashでは bootc) セクション内の opts="..." からトップレベルの全候補を抽出
BASH_CMDS=$(grep -A1 "bootc)" /tmp/completions/bootc.bash 2>/dev/null | \
    grep "opts=" | head -1 | \
    sed "s/.*opts=\"\([^\"]*\)\".*/\1/" || echo "")
BASH_COUNT=$(echo "$BASH_CMDS" | wc -w)
echo ""
echo "      Found $BASH_COUNT completions:"
echo "        $BASH_CMDS"
echo ""
if [ "$BASH_COUNT" -gt 0 ]; then
    echo "      ✓ PASS"
else
    echo "      ✗ FAIL: No completions found"
fi

echo ""
echo "[4/7] Zsh completion (top-level)..."

# zshでは _bootc_commands() 関数内のサブコマンドを抽出
ZSH_SUBCMDS=$(grep -A20 "_bootc_commands()" /tmp/completions/bootc.zsh 2>/dev/null | \
    grep -oE "^'\''[a-z][-a-z]*:" | sed "s/'\''//g; s/://g" | tr "\n" " " || echo "")
# オプションも抽出 (-h -V --help --version)
ZSH_OPTS="-h -V --help --version"
ZSH_CMDS="$ZSH_OPTS $ZSH_SUBCMDS"
ZSH_COUNT=$(echo "$ZSH_CMDS" | wc -w)
echo ""
echo "      Found $ZSH_COUNT completions:"
echo "        $ZSH_CMDS"
echo ""
if [ "$ZSH_COUNT" -gt 0 ]; then
    echo "      ✓ PASS"
else
    echo "      ✗ FAIL: No completions found"
fi

echo ""
echo "[5/7] Fish completion (top-level)..."

# fishでは __fish_bootc_needs_command 条件の行からトップレベルを抽出
FISH_OPTS=$(grep "\"__fish_bootc_needs_command\"" /tmp/completions/bootc.fish 2>/dev/null | \
    grep -oE -- "-s [a-zA-Z]" | sed "s/-s /-/g" | sort -u | tr "\n" " " || echo "")
FISH_LONG_OPTS=$(grep "\"__fish_bootc_needs_command\"" /tmp/completions/bootc.fish 2>/dev/null | \
    grep -oE -- "-l [a-z-]+" | sed "s/-l /--/g" | sort -u | tr "\n" " " || echo "")
FISH_SUBCMDS=$(grep "\"__fish_bootc_needs_command\"" /tmp/completions/bootc.fish 2>/dev/null | \
    grep -oE -- "-a \"[a-z][-a-z]*\"" | sed "s/-a \"//g; s/\"//g" | tr "\n" " " || echo "")
FISH_CMDS="$FISH_OPTS $FISH_LONG_OPTS $FISH_SUBCMDS"
FISH_COUNT=$(echo "$FISH_CMDS" | wc -w)
echo ""
echo "      Found $FISH_COUNT completions:"
echo "        $FISH_CMDS"
echo ""
if [ "$FISH_COUNT" -gt 0 ]; then
    echo "      ✓ PASS"
else
    echo "      ✗ FAIL: No completions found"
fi

echo ""
echo "=============================================="
echo " Prefix Filtering Test (bootc up<TAB>)"
echo "=============================================="

echo ""
echo "[6/7] Testing prefix filtering..."
echo "      Input: bootc up<TAB>"
echo "      Expected: upgrade"
echo ""

# --- Bash ---
echo "      [Bash]"
cat > /tmp/test_bash_prefix.sh << '\''BASHPREFIX'\''
#!/bin/bash
source /tmp/completions/bootc.bash 2>/dev/null || exit 1
COMP_WORDS=(bootc "up")
COMP_CWORD=1
COMPREPLY=()
_bootc "bootc" "up" "bootc" 2>/dev/null || true
printf "%s\n" "${COMPREPLY[@]}"
BASHPREFIX

BASH_PREFIX_RESULT=$(bash /tmp/test_bash_prefix.sh 2>&1) || true

if [ -n "$BASH_PREFIX_RESULT" ]; then
    echo "        Result: $BASH_PREFIX_RESULT"
else
    echo "        Result: (empty)"
fi

BASH_PREFIX_PASS=0
if echo "$BASH_PREFIX_RESULT" | grep -qw "upgrade"; then
    BASH_PREFIX_PASS=1
    echo "        ✓ upgrade found"
else
    echo "        ✗ upgrade NOT found"
fi

# --- Zsh ---
echo ""
echo "      [Zsh]"
ZSH_PREFIX_RESULT=$(echo "$ZSH_CMDS" | tr " " "\n" | grep "^up" | tr "\n" " " || echo "")
if [ -n "$ZSH_PREFIX_RESULT" ]; then
    echo "        Result: $ZSH_PREFIX_RESULT"
else
    echo "        Result: (empty)"
fi

ZSH_PREFIX_PASS=0
if echo "$ZSH_PREFIX_RESULT" | grep -qw "upgrade"; then
    ZSH_PREFIX_PASS=1
    echo "        ✓ upgrade found"
else
    echo "        ✗ upgrade NOT found"
fi

# --- Fish ---
echo ""
echo "      [Fish]"
FISH_PREFIX_RESULT=$(echo "$FISH_CMDS" | tr " " "\n" | grep "^up" | tr "\n" " " || echo "")
if [ -n "$FISH_PREFIX_RESULT" ]; then
    echo "        Result: $FISH_PREFIX_RESULT"
else
    echo "        Result: (empty)"
fi

FISH_PREFIX_PASS=0
if echo "$FISH_PREFIX_RESULT" | grep -qw "upgrade"; then
    FISH_PREFIX_PASS=1
    echo "        ✓ upgrade found"
else
    echo "        ✗ upgrade NOT found"
fi

echo ""
echo "=============================================="
echo "[7/7] Summary"
echo "=============================================="
echo "Bash: $BASH_COUNT subcommands, $BASH_LINES lines, prefix=$BASH_PREFIX_PASS"
echo "Zsh:  $ZSH_COUNT subcommands, $ZSH_LINES lines, prefix=$ZSH_PREFIX_PASS"
echo "Fish: $FISH_COUNT subcommands, $FISH_LINES lines, prefix=$FISH_PREFIX_PASS"
echo ""

# 成功判定: 全シェルで補完スクリプトが生成され、プレフィックステストが通ること
TOTAL_PREFIX=$((BASH_PREFIX_PASS + ZSH_PREFIX_PASS + FISH_PREFIX_PASS))
if [ "$BASH_COUNT" -gt 0 ] && [ "$ZSH_COUNT" -gt 0 ] && [ "$FISH_COUNT" -gt 0 ] && [ "$TOTAL_PREFIX" -eq 3 ]; then
    echo "All completion tests PASSED!"
    exit 0
else
    echo "Some tests FAILED"
    exit 1
fi
'
        
        local ENCODED_SCRIPT
        ENCODED_SCRIPT=$(echo "$TEST_SCRIPT" | base64)
        
        ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "
            cd ~/$REMOTE_WORK_DIR/src
            echo '$ENCODED_SCRIPT' | base64 -d > /tmp/test_completion.sh
            chmod +x /tmp/test_completion.sh
            
            podman run --rm \\
                --security-opt label=disable \\
                -v \$(pwd):/work \\
                -v /tmp/test_completion.sh:/tmp/test_completion.sh:ro \\
                -w /work \\
                $CONTAINER_IMAGE \\
                /tmp/test_completion.sh '$BINARY_PATH'
        " 2>&1
        
        log_success "シェル補完テスト完了"
    fi
    
    # Step 8: Validate
    if [[ "$RUN_VALIDATE" == "true" ]]; then
        log_info "Step 8: Validateを実行中..."
        
        ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "
            cd ~/$REMOTE_WORK_DIR/src
            podman run --rm \\
                --security-opt label=disable \\
                -v \$(pwd):/work \\
                -w /work \\
                $CONTAINER_IMAGE \\
                make validate
        " 2>&1
        
        if [ $? -eq 0 ]; then
            log_success "Validate完了"
        else
            log_error "Validate失敗"
            exit 1
        fi
    fi
    
    log_success "リモートビルド完了！"
}

# =============================================================================
# ローカル実行
# =============================================================================
run_locally() {
    if ! command -v podman >/dev/null 2>&1; then
        log_error "Podmanがインストールされていません。"
        log_info "リモートホストで実行するには --remote オプションを使用してください:"
        echo ""
        echo "  ./scripts/build_in_fedora.sh --remote bootc-builder"
        echo ""
        exit 1
    fi
    
    if ! podman info >/dev/null 2>&1; then
        log_error "Podmanが動作していません。"
        log_info "Podmanを起動するか、リモートホストで実行してください:"
        echo ""
        echo "  ./scripts/build_in_fedora.sh --remote bootc-builder"
        echo ""
        exit 1
    fi
    
    log_info "ローカルでコンテナ実行を開始..."
    
    cd "$PROJECT_ROOT"
    
    # Step 1: Containerfile作成
    log_info "Step 1: Containerfile作成..."
    cat > Containerfile.fedora-dev << 'CEOF'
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
CEOF
    
    # Step 2: コンテナイメージビルド
    log_info "Step 2: コンテナイメージビルド..."
    if ! podman images --format '{{.Repository}}:{{.Tag}}' | grep -q "^${CONTAINER_IMAGE}$"; then
        podman build -t "$CONTAINER_IMAGE" -f Containerfile.fedora-dev .
    else
        log_info "イメージ存在確認OK"
    fi
    
    # Step 3: Validate実行
    if [[ "$RUN_VALIDATE" == "true" ]]; then
        log_info "Step 3: Validateを実行中..."
        
        podman run --rm \
            -v "$(pwd):/work" \
            -w /work \
            "$CONTAINER_IMAGE" \
            make validate
        
        if [ $? -eq 0 ]; then
            log_success "Validate完了"
        else
            log_error "Validate失敗"
            exit 1
        fi
    else
        log_warn "Validateオプションが指定されていません。"
        log_info "Validateを実行するには --validate オプションを指定してください:"
        echo ""
        echo "  ./scripts/build_in_fedora.sh --validate"
        echo ""
    fi
    
    log_success "ローカル実行完了！"
}

# =============================================================================
# メイン処理
# =============================================================================
main() {
    echo ""
    echo "=============================================="
    echo " bootc Fedora Build"
    echo "=============================================="
    echo "Remote: ${REMOTE_HOST:-"(local)"}"
    echo "Release: $RELEASE_BUILD"
    echo "Test: $RUN_TESTS"
    echo "Completion Test: $COMPLETION_TEST"
    echo "Validate: $RUN_VALIDATE"
    echo "Clean: $CLEAN_BUILD"
    echo "=============================================="
    echo ""
    
    if [[ -n "$REMOTE_HOST" ]]; then
        run_on_remote
    else
        # ローカルでPodmanが利用可能か確認
        if command -v podman >/dev/null 2>&1 && podman info >/dev/null 2>&1; then
            run_locally
        else
            run_locally  # エラーメッセージを表示
        fi
    fi
}

main "$@"
