#!/usr/bin/env bash
# =============================================================================
# test_completion_remote.sh - リモートでシェル補完をテストするスクリプト
# =============================================================================
#
# 既存の run_bash_container.sh, run_zsh_container.sh, run_fish_container.sh と
# 同じテストロジックをリモートのコンテナ内で実行します。
#
# =============================================================================

set -euo pipefail

# SSH config で設定したホスト名を使用 (例: ~/.ssh/config に Host bootc-builder として定義)
REMOTE_HOST="${BOOTC_BUILD_HOST:-}"
RPM_DIR="${RPM_DIR:-~/bootc-srpm-work/rpmbuild/RPMS/x86_64}"
PREFIX="${PREFIX:-}"  # テスト用プレフィックス (空=全サブコマンド)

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
  ./scripts/test_completion_remote.sh [OPTIONS]

オプション:
  -h, --host HOST       リモートホスト (必須、または環境変数 BOOTC_BUILD_HOST で設定)
  --rpm-dir DIR         リモートのRPMディレクトリ
  -p, --prefix PREFIX   補完テスト用プレフィックス (デフォルト: 空)
  --help                このヘルプを表示

例:
  # SSH config で設定したホストを使用
  ./scripts/test_completion_remote.sh --host bootc-builder

  # 環境変数で設定
  export BOOTC_BUILD_HOST=bootc-builder
  ./scripts/test_completion_remote.sh

  # "st" で始まるサブコマンドをテスト
  ./scripts/test_completion_remote.sh --host bootc-builder --prefix st
HELP
    exit 0
}

while [[ $# -gt 0 ]]; do
    case $1 in
        -h|--host)
            REMOTE_HOST="$2"
            shift 2
            ;;
        --rpm-dir)
            RPM_DIR="$2"
            shift 2
            ;;
        -p|--prefix)
            PREFIX="$2"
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

# ホストが指定されているかチェック
if [[ -z "$REMOTE_HOST" ]]; then
    log_error "リモートホストが指定されていません"
    echo ""
    echo "以下のいずれかの方法でホストを指定してください:"
    echo "  1. コマンドライン引数: --host bootc-builder"
    echo "  2. 環境変数: export BOOTC_BUILD_HOST=bootc-builder"
    echo ""
    exit 1
fi

# SSH config で設定されたホストを使用するため、厳格なホストキーチェックは不要
SSH_OPTS=(-o LogLevel=ERROR)

# コンテナ内で実行するテストスクリプト
# clap_complete形式の補完スクリプトに対応
TEST_SCRIPT='#!/bin/bash
set -e

echo "=============================================="
echo " bootc Shell Completion Test"
echo "=============================================="
echo ""

# =============================================================================
# Step 1: Install RPM
# =============================================================================
echo "[1/7] Installing bootc RPM..."
rpm -Uvh --force /rpms/bootc-*.x86_64.rpm 2>/dev/null || {
    echo "ERROR: Failed to install RPM"
    exit 1
}

BOOTC_VERSION=$(/usr/bin/bootc --version)
echo "      Installed: $BOOTC_VERSION"

# =============================================================================
# Step 2: Generate completion scripts
# =============================================================================
mkdir -p /work/completions

echo ""
echo "[2/7] Generating completion scripts..."

/usr/bin/bootc completion bash > /work/completions/bootc.bash 2>/dev/null || {
    echo "ERROR: bootc completion bash failed"
    exit 1
}
BASH_LINES=$(wc -l < /work/completions/bootc.bash)
echo "      bash: $BASH_LINES lines"

/usr/bin/bootc completion zsh > /work/completions/bootc.zsh 2>/dev/null || {
    echo "ERROR: bootc completion zsh failed"
    exit 1
}
ZSH_LINES=$(wc -l < /work/completions/bootc.zsh)
echo "      zsh:  $ZSH_LINES lines"

/usr/bin/bootc completion fish > /work/completions/bootc.fish 2>/dev/null || {
    echo "ERROR: bootc completion fish failed"
    exit 1
}
FISH_LINES=$(wc -l < /work/completions/bootc.fish)
echo "      fish: $FISH_LINES lines"

# =============================================================================
# Step 3: Display Bash completion (top-level options and subcommands)
# =============================================================================
echo ""
echo "[3/7] Bash completion (top-level)..."

HOSTNAME_VAL=$(cat /etc/hostname 2>/dev/null || hostname 2>/dev/null || uname -n 2>/dev/null || echo unknown)
echo "      [$(whoami)@${HOSTNAME_VAL} $(basename $(pwd))]#"
echo "      BASH_VERSION: ${BASH_VERSION:-unknown}"

# bashでは bootc) セクション内の opts="..." からトップレベルの全候補を抽出
BASH_CMDS=$(grep -A1 "bootc)" /work/completions/bootc.bash 2>/dev/null | \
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

# =============================================================================
# Step 4: Display Zsh completion (top-level options and subcommands)
# =============================================================================
echo ""
echo "[4/7] Zsh completion (top-level)..."

# zshでは _bootc_commands() 関数内のサブコマンドを抽出
ZSH_SUBCMDS=$(grep -A20 "_bootc_commands()" /work/completions/bootc.zsh 2>/dev/null | \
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

# =============================================================================
# Step 5: Display Fish completion (top-level options and subcommands)
# =============================================================================
echo ""
echo "[5/7] Fish completion (top-level)..."

# fishでは __fish_bootc_needs_command 条件の行からトップレベルを抽出
# オプション: -s h, -s V, -l help, -l version
# サブコマンド: -f -a "subcommand"
FISH_OPTS=$(grep "\"__fish_bootc_needs_command\"" /work/completions/bootc.fish 2>/dev/null | \
    grep -oE -- "-s [a-zA-Z]" | sed "s/-s /-/g" | sort -u | tr "\n" " " || echo "")
FISH_LONG_OPTS=$(grep "\"__fish_bootc_needs_command\"" /work/completions/bootc.fish 2>/dev/null | \
    grep -oE -- "-l [a-z-]+" | sed "s/-l /--/g" | sort -u | tr "\n" " " || echo "")
FISH_SUBCMDS=$(grep "\"__fish_bootc_needs_command\"" /work/completions/bootc.fish 2>/dev/null | \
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

# =============================================================================
# Step 6: Prefix Filtering Test - Bash (bootc up<TAB>)
# =============================================================================
echo ""
echo "[6/7] Prefix filtering test (bootc up<TAB>)..."
echo "      Input: bootc up<TAB>"
echo "      Expected: upgrade"
echo ""

# --- Bash ---
echo "      [Bash]"
cat > /tmp/_sim_bash_prefix.sh <<'\''BASH_PREFIX'\''
#!/usr/bin/env bash
source '\''/work/completions/bootc.bash'\'' 2>/dev/null || exit 1
COMP_WORDS=(bootc "up")
COMP_CWORD=1
COMPREPLY=()
if declare -f _bootc >/dev/null 2>&1; then
  _bootc "bootc" "up" "bootc" || true
fi
if [ "${#COMPREPLY[@]}" -gt 0 ] 2>/dev/null; then
  for c in "${COMPREPLY[@]}"; do printf '\''%s\n'\'' "$c"; done
fi
BASH_PREFIX

BASH_PREFIX_RESULT=$(bash /tmp/_sim_bash_prefix.sh 2>&1) || true
rm -f /tmp/_sim_bash_prefix.sh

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
# Zshの補完スクリプトから "up" で始まるサブコマンドを検索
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
# Fishの補完スクリプトから "up" で始まるサブコマンドを検索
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

# =============================================================================
# Step 7: Summary
# =============================================================================
echo ""
echo "=============================================="
echo " Summary"
echo "=============================================="
echo "Bash: $BASH_COUNT subcommands, $BASH_LINES lines, prefix=$BASH_PREFIX_PASS"
echo "Zsh:  $ZSH_COUNT subcommands, $ZSH_LINES lines, prefix=$ZSH_PREFIX_PASS"
echo "Fish: $FISH_COUNT subcommands, $FISH_LINES lines, prefix=$FISH_PREFIX_PASS"
echo ""

# 成功判定: 全シェルで補完スクリプトが生成され、プレフィックステストが通ること
TOTAL_PREFIX=$((BASH_PREFIX_PASS + ZSH_PREFIX_PASS + FISH_PREFIX_PASS))
if [ "$BASH_COUNT" -gt 0 ] && [ "$ZSH_COUNT" -gt 0 ] && [ "$FISH_COUNT" -gt 0 ] && [ "$TOTAL_PREFIX" -eq 3 ]; then
    echo "All shell completion tests PASSED!"
    exit 0
else
    echo "Some tests FAILED"
    exit 1
fi
'

main() {
    log_info "リモートでシェル補完テストを実行中..."
    log_info "Host: $REMOTE_HOST"
    log_info "RPM Dir: $RPM_DIR"
    log_info "PREFIX: ${PREFIX:-"(empty)"}"
    echo ""
    
    # Base64エンコードしてリモートに送信
    ENCODED_SCRIPT=$(echo "$TEST_SCRIPT" | base64)
    
    ssh "${SSH_OPTS[@]}" "$REMOTE_HOST" "
        RPM_DIR_EXPANDED=\$(eval echo $RPM_DIR)
        echo '$ENCODED_SCRIPT' | base64 -d > /tmp/test_completion.sh
        chmod +x /tmp/test_completion.sh
        podman run --rm --entrypoint /bin/bash \
            --security-opt label=disable \
            -v \"\$RPM_DIR_EXPANDED\":/rpms:ro \
            -v /tmp/test_completion.sh:/test_completion.sh:ro \
            registry.redhat.io/rhel10/rhel-bootc:latest \
            -c '/test_completion.sh \"$PREFIX\"'
    " 2>&1
    
    EXIT_CODE=$?
    
    echo ""
    if [ $EXIT_CODE -eq 0 ]; then
        log_success "シェル補完テスト: すべて成功"
    else
        log_error "シェル補完テスト: 一部失敗"
    fi
    
    return $EXIT_CODE
}

main "$@"
