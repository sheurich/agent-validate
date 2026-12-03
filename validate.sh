#!/usr/bin/env bash
# validate.sh — Cross-agent plugin/extension/skill validation
#
# Usage:
#   ./validate.sh [--skip CHECKS] [--strict] [--changed[=REF]] [--check-deploy] [--verbose] [--quiet] [--version] [-h|--help] [TARGET_DIR]
#
# Environment variables:
#   VALIDATE_SKIP          Comma-separated checks to skip
#   JSONLINT_VERSION       jsonlint-mod version (default: 1.7.6)
#   YAMLLINT_VERSION       yamllint version (default: 1.37.0)
#   MARKDOWNLINT_VERSION   markdownlint-cli version (default: 0.47.0)
#   RUFF_VERSION           ruff version (default: 0.14.14)
#   CLAUDE_CODE_VERSION    @anthropic-ai/claude-code version (default: 2.1.76)
#   GEMINI_CLI_VERSION     @google/gemini-cli version (default: 0.33.1)
#   TYPESCRIPT_VERSION     typescript version (default: 5.8.3)
#   JS_YAML_VERSION        js-yaml version (default: 4.1.0)

set -euo pipefail

VALIDATE_VERSION="1.7.0"

# --- Usage ---
usage() {
    cat <<'EOF'
Usage: validate.sh [OPTIONS] [TARGET_DIR]

Cross-agent plugin/extension/skill validation.

Options:
  --skip CHECKS   Comma-separated checks to skip (repeatable)
  --strict        Treat SKILL.md quality warnings as errors
  --changed[=REF] Only validate files changed vs REF (default: HEAD) plus untracked files
  --verbose       Show detailed output
  --quiet         Show only errors and summary
  --check-deploy  Verify installed state matches repo manifests (Tier 3)
  --version       Show version number
  -h, --help      Show this help message

Skip values:
  json        JSON linting (jsonlint-mod)
  yaml        YAML linting (yamllint)
  markdown    Markdown linting (markdownlint-cli)
  shell       Shell linting (shellcheck)
  python      Python linting (ruff)
  claude      Claude Code plugin validation
  gemini      Gemini CLI extension validation
  pi          Pi package validation
  codex       Codex agent file detection
  opencode    OpenCode agent file detection
  crosscheck  Cross-platform metadata consistency
  skills      SKILL.md frontmatter validation
  skill-name-match  Allow SKILL.md name ≠ folder name
  skill-links       Skip broken local link check in SKILL.md body

Environment variables:
  VALIDATE_SKIP   Comma-separated checks to skip (merged with --skip)
EOF
}

# --- Pinned tool versions (auditable) ---
JSONLINT_VERSION="${JSONLINT_VERSION:-1.7.6}"
YAMLLINT_VERSION="${YAMLLINT_VERSION:-1.37.0}"
MARKDOWNLINT_VERSION="${MARKDOWNLINT_VERSION:-0.47.0}"
RUFF_VERSION="${RUFF_VERSION:-0.14.14}"
CLAUDE_CODE_VERSION="${CLAUDE_CODE_VERSION:-2.1.76}"
GEMINI_CLI_VERSION="${GEMINI_CLI_VERSION:-0.33.1}"
TYPESCRIPT_VERSION="${TYPESCRIPT_VERSION:-5.8.3}"
JS_YAML_VERSION="${JS_YAML_VERSION:-4.1.0}"

# --- Script location (for bundled defaults) ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Parse arguments ---
SKIP_CHECKS=""
TARGET_DIR=""
VERBOSE=false
QUIET=false
CHECK_DEPLOY=false
STRICT=false
CHANGED_ONLY=false
CHANGED_REF="HEAD"

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --version)
            echo "agent-validate $VALIDATE_VERSION"
            exit 0
            ;;
        --verbose)
            VERBOSE=true
            shift
            ;;
        --quiet)
            QUIET=true
            shift
            ;;
        --check-deploy)
            CHECK_DEPLOY=true
            shift
            ;;
        --strict)
            STRICT=true
            shift
            ;;
        --changed)
            CHANGED_ONLY=true
            shift
            ;;
        --changed=*)
            CHANGED_ONLY=true
            CHANGED_REF="${1#--changed=}"
            if [[ -z "$CHANGED_REF" ]]; then
                echo "Error: --changed= requires a Git ref (e.g., --changed=origin/main)" >&2
                exit 1
            fi
            shift
            ;;
        --skip)
            if [[ $# -lt 2 || "$2" == -* ]]; then
                echo "Error: --skip requires a value (e.g., --skip json,yaml)" >&2
                exit 1
            fi
            if [[ "$2" == /* || "$2" == ./* || "$2" == ../* ]]; then
                echo "Error: --skip value '$2' looks like a path, not check names" >&2
                echo "Usage: validate.sh [--skip CHECKS] [TARGET_DIR]" >&2
                exit 1
            fi
            if [[ -n "$SKIP_CHECKS" ]]; then
                SKIP_CHECKS="${SKIP_CHECKS},$2"
            else
                SKIP_CHECKS="$2"
            fi
            shift 2
            ;;
        --skip=*)
            if [[ -n "$SKIP_CHECKS" ]]; then
                SKIP_CHECKS="${SKIP_CHECKS},${1#--skip=}"
            else
                SKIP_CHECKS="${1#--skip=}"
            fi
            shift
            ;;
        -*)
            echo "Error: Unknown option: $1" >&2
            echo "Try 'validate.sh --help' for usage." >&2
            exit 1
            ;;
        *)
            if [[ -n "$TARGET_DIR" ]]; then
                echo "Error: Multiple target directories specified" >&2
                echo "Try 'validate.sh --help' for usage." >&2
                exit 1
            fi
            TARGET_DIR="$1"
            shift
            ;;
    esac
done

# Merge --skip and VALIDATE_SKIP
if [[ -n "${VALIDATE_SKIP:-}" ]]; then
    if [[ -n "$SKIP_CHECKS" ]]; then
        SKIP_CHECKS="${SKIP_CHECKS},${VALIDATE_SKIP}"
    else
        SKIP_CHECKS="$VALIDATE_SKIP"
    fi
fi

# --- Dependency checks ---
missing_deps=()
command -v jq >/dev/null 2>&1 || missing_deps+=(jq)
command -v npx >/dev/null 2>&1 || missing_deps+=(npx)
if [[ ${#missing_deps[@]} -gt 0 ]]; then
    echo "Error: Missing required dependencies: ${missing_deps[*]}" >&2
    echo "Install them and try again." >&2
    exit 2
fi

# Resolve target directory
if [[ -n "$TARGET_DIR" ]]; then
    cd "$TARGET_DIR"
fi

# --- Temp workspace & signal cleanup ---
VALIDATE_TMPDIR=$(mktemp -d)
tier1_pids=()
cleanup() {
    local pid
    for pid in ${tier1_pids[@]+"${tier1_pids[@]}"}; do
        kill "$pid" 2>/dev/null || true
    done
    rm -rf "$VALIDATE_TMPDIR"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

# --- Output helpers ---
# info: section headers and progress (suppressed by --quiet)
# detail: verbose-only output
# quality_warn: warning by default, error under --strict
info() {
    $QUIET || echo "$@"
}

detail() {
    $VERBOSE && echo "$@" || true
}

quality_warn() {
    if $STRICT; then
        echo "Error: $*" >&2
        errors=$((errors + 1))
    else
        echo "Warning: $*" >&2
    fi
}

# --- Changed-file scoping (--changed) ---
CHANGED_FILES_LIST="$VALIDATE_TMPDIR/changed_files.txt"
if $CHANGED_ONLY; then
    if [[ "$(git rev-parse --is-inside-work-tree 2>/dev/null || true)" != "true" ]]; then
        echo "Error: --changed requires a Git repository" >&2
        exit 1
    fi
    if ! git rev-parse --verify "${CHANGED_REF}^{commit}" >/dev/null 2>&1; then
        echo "Error: --changed ref '$CHANGED_REF' is not a valid commit" >&2
        exit 1
    fi
    {
        git -c core.quotepath=false diff --name-only --diff-filter=ACMR --relative "$CHANGED_REF"
        git -c core.quotepath=false ls-files --others --exclude-standard
    } | sed '/^$/d; s|^|./|' | sort -u > "$CHANGED_FILES_LIST"
    changed_count=$(wc -l < "$CHANGED_FILES_LIST" | tr -d ' ')
    detail "Changed-file mode (ref=$CHANGED_REF): $changed_count file(s)"
    if [[ "$changed_count" -eq 0 ]]; then
        info "Note: --changed found 0 changed files against '$CHANGED_REF'"
    fi
fi

is_changed_file() {
    local p="./${1#./}"
    grep -qxF "$p" "$CHANGED_FILES_LIST"
}

any_changed_prefix() {
    local prefix="./${1#./}"
    awk -v p="$prefix" 'index($0, p) == 1 { found = 1; exit } END { exit !found }' "$CHANGED_FILES_LIST"
}

# --- Skip check helper ---
should_skip() {
    local check="$1"
    [[ -n "$SKIP_CHECKS" ]] && echo ",$SKIP_CHECKS," | grep -q ",$check,"
}

# --- npx wrapper with network error handling ---
run_npx() {
    local output exit_code=0
    output=$(npx "$@" 2>&1) || exit_code=$?
    if [[ $exit_code -ne 0 ]]; then
        echo "$output"
        if echo "$output" | grep -qiE 'ENOTFOUND|ETIMEDOUT|ECONNREFUSED|network|fetch failed'; then
            echo "Hint: npx failed — check your network connection or try again" >&2
        fi
        return $exit_code
    fi
    [[ -n "$output" ]] && echo "$output"
    return 0
}

# --- Native / cached tool resolvers ---
markdownlint_cmd=()
resolve_markdownlint() {
    if [[ ${#markdownlint_cmd[@]} -gt 0 ]]; then
        return 0
    fi
    if command -v markdownlint >/dev/null 2>&1; then
        markdownlint_cmd=(markdownlint)
        if $VERBOSE; then
            detail "Using system markdownlint ($(markdownlint --version 2>&1 | head -1))"
        fi
    else
        local bin=""
        bin=$(npx --yes -p "markdownlint-cli@${MARKDOWNLINT_VERSION}" sh -c 'command -v markdownlint' 2>/dev/null) || true
        if [[ -n "$bin" && -x "$bin" ]]; then
            markdownlint_cmd=("$bin")
        else
            markdownlint_cmd=(npx --yes "markdownlint-cli@${MARKDOWNLINT_VERSION}")
        fi
    fi
}

# Single-pass SKILL.md frontmatter parser using cached js-yaml in one node process.
# Writes a JSON array of {ok, empty, data, error} entries matching input order to $1.
JS_YAML_NODE_PATH=""
resolve_js_yaml() {
    if [[ -n "$JS_YAML_NODE_PATH" ]]; then
        return 0
    fi
    local bin=""
    bin=$(npx --yes -p "js-yaml@${JS_YAML_VERSION}" sh -c 'command -v js-yaml' 2>/dev/null) || true
    if [[ -n "$bin" && -x "$bin" ]]; then
        JS_YAML_NODE_PATH="$(dirname "$(dirname "$bin")")"
        return 0
    fi
    return 1
}

parse_skill_frontmatters() {
    local out_file="$1"
    shift
    if [[ $# -eq 0 ]]; then
        echo '[]' > "$out_file"
        return 0
    fi
    if ! resolve_js_yaml; then
        return 1
    fi
    printf '%s\0' "$@" | JS_YAML_NODE_PATH="$JS_YAML_NODE_PATH" node -e '
        const fs = require("fs");
        const path = require("path");
        const yaml = require(path.join(process.env.JS_YAML_NODE_PATH, "js-yaml"));
        const files = fs.readFileSync(0, "utf8").split("\0").filter(Boolean);
        const results = files.map((file) => {
            try {
                const content = fs.readFileSync(file, "utf8");
                const lines = content.split(/\r?\n/);
                let count = 0;
                const fmLines = [];
                for (const line of lines) {
                    if (line === "---") {
                        count++;
                        if (count === 2) break;
                        continue;
                    }
                    if (count === 1) fmLines.push(line);
                }
                const raw = fmLines.join("\n").trim();
                if (!raw) {
                    return { ok: false, empty: true, data: null, error: "" };
                }
                const data = yaml.load(fmLines.join("\n"));
                if (data === undefined || data === null) {
                    return { ok: false, empty: true, data: null, error: "" };
                }
                return { ok: true, empty: false, data, error: "" };
            } catch (err) {
                return { ok: false, empty: false, data: null, error: err.message || String(err) };
            }
        });
        process.stdout.write(JSON.stringify(results));
    ' > "$out_file"
}

# --- Linter config resolution ---
# Resolve after cd so repo-local configs are detected in TARGET_DIR.
# Use repo-local config if present, otherwise fall back to bundled defaults.
yamllint_config_args=()
if [[ ! -f ".yamllint.yml" && ! -f ".yamllint.yaml" && ! -f ".yamllint" ]]; then
    yamllint_config_args=(-c "${SCRIPT_DIR}/defaults/.yamllint.yml")
fi

markdownlint_config_args=()
if [[ ! -f ".markdownlint.json" && ! -f ".markdownlint.jsonc" && ! -f ".markdownlint.yml" && ! -f ".markdownlint.yaml" ]]; then
    markdownlint_config_args=(--config "${SCRIPT_DIR}/defaults/.markdownlint.json")
fi

# --- State ---
errors=0

# --- Tier 1: Generic linting (parallelized, deterministic output order) ---

tier1_pids=()
tier1_names=()
markdown_ran=false

# Resolve markdownlint once in the parent if any markdown check will run
if ! should_skip "markdown" || { ! should_skip "codex" && [[ -f "AGENTS.md" || -f "codex.md" ]]; } || { ! should_skip "opencode" && [[ -f "AGENTS.md" ]]; }; then
    resolve_markdownlint
fi

if ! should_skip "json"; then
    (
        info "=== Validating JSON ==="
        json_files=()
        while IFS= read -r -d '' f; do
            if $CHANGED_ONLY && ! is_changed_file "$f"; then
                continue
            fi
            json_files+=("$f")
        done < <(find -P . -name "*.json" -not -path "./.git/*" -not -path "./node_modules/*" -not -path "./.venv/*" -not -path "*/site-packages/*" -not -path "*/vendor/*" -print0)
        if [[ ${#json_files[@]} -gt 0 ]]; then
            jsonlint_bin=$(npx --yes -p "jsonlint-mod@${JSONLINT_VERSION}" sh -c 'command -v jsonlint' 2>/dev/null) || true
            if [[ -n "$jsonlint_bin" && -x "$jsonlint_bin" ]]; then
                printf '%s\0' "${json_files[@]}" | xargs -0 -n1 -P 4 "$jsonlint_bin" -q
            else
                printf '%s\0' "${json_files[@]}" | xargs -0 -n1 npx --yes "jsonlint-mod@${JSONLINT_VERSION}" -q
            fi
        else
            info "No JSON files found, skipping"
        fi
    ) >"$VALIDATE_TMPDIR/tier1_json.out" 2>"$VALIDATE_TMPDIR/tier1_json.err" &
    tier1_pids+=("$!")
    tier1_names+=("json")
fi

if ! should_skip "yaml"; then
    (
        info "=== Validating YAML ==="
        yaml_files=()
        while IFS= read -r -d '' f; do
            if $CHANGED_ONLY && ! is_changed_file "$f"; then
                continue
            fi
            yaml_files+=("$f")
        done < <(find -P . \( -name "*.yml" -o -name "*.yaml" \) -not -path "./.git/*" -not -path "./node_modules/*" -not -path "./.venv/*" -not -path "*/site-packages/*" -not -path "*/vendor/*" -print0)
        if [[ ${#yaml_files[@]} -gt 0 ]]; then
            # Use system yamllint if available (e.g. pip install in CI), otherwise uvx
            yamllint_cmd=(uvx "yamllint@${YAMLLINT_VERSION}")
            if command -v yamllint >/dev/null 2>&1; then
                yamllint_cmd=(yamllint)
                if $VERBOSE; then
                    detail "Using system yamllint ($(yamllint --version 2>&1 | head -1))"
                fi
            fi
            printf '%s\0' "${yaml_files[@]}" | xargs -0 "${yamllint_cmd[@]}" ${yamllint_config_args[@]+"${yamllint_config_args[@]}"}
        else
            info "No YAML files found, skipping"
        fi
    ) >"$VALIDATE_TMPDIR/tier1_yaml.out" 2>"$VALIDATE_TMPDIR/tier1_yaml.err" &
    tier1_pids+=("$!")
    tier1_names+=("yaml")
fi

if ! should_skip "markdown"; then
    markdown_ran=true
    (
        info "=== Validating Markdown ==="
        if $CHANGED_ONLY; then
            md_files=()
            while IFS= read -r -d '' f; do
                if is_changed_file "$f"; then
                    md_files+=("$f")
                fi
            done < <(find -P . -name "*.md" -not -path "./.git/*" -not -path "./node_modules/*" -not -path "./.venv/*" -not -path "*/vendor/*" -print0)
            if [[ ${#md_files[@]} -gt 0 ]]; then
                "${markdownlint_cmd[@]}" "${md_files[@]}" \
                    ${markdownlint_config_args[@]+"${markdownlint_config_args[@]}"}
            else
                info "No changed Markdown files found, skipping"
            fi
        else
            "${markdownlint_cmd[@]}" '**/*.md' \
                --ignore node_modules --ignore '**/vendor/**' \
                ${markdownlint_config_args[@]+"${markdownlint_config_args[@]}"}
        fi
    ) >"$VALIDATE_TMPDIR/tier1_markdown.out" 2>"$VALIDATE_TMPDIR/tier1_markdown.err" &
    tier1_pids+=("$!")
    tier1_names+=("markdown")
fi

if ! should_skip "shell"; then
    (
        if ! command -v shellcheck >/dev/null 2>&1; then
            echo "Warning: shellcheck not found, skipping shell linting" >&2
        else
            info "=== Validating Shell ==="
            shell_files=()
            while IFS= read -r -d '' f; do
                if $CHANGED_ONLY && ! is_changed_file "$f"; then
                    continue
                fi
                shell_files+=("$f")
            done < <(find -P . -name "*.sh" -not -path "./.git/*" -not -path "./node_modules/*" -not -path "./.venv/*" -not -path "*/vendor/*" -print0)
            if [[ ${#shell_files[@]} -gt 0 ]]; then
                printf '%s\0' "${shell_files[@]}" | xargs -0 shellcheck
            else
                info "No shell files found, skipping"
            fi
        fi
    ) >"$VALIDATE_TMPDIR/tier1_shell.out" 2>"$VALIDATE_TMPDIR/tier1_shell.err" &
    tier1_pids+=("$!")
    tier1_names+=("shell")
fi

if ! should_skip "python"; then
    (
        info "=== Validating Python ==="
        py_files=()
        while IFS= read -r -d '' f; do
            if $CHANGED_ONLY && ! is_changed_file "$f"; then
                continue
            fi
            py_files+=("$f")
        done < <(find -P . -name "*.py" -not -path "./.git/*" -not -path "./node_modules/*" -not -path "./.venv/*" -not -path "*/site-packages/*" -not -path "*/vendor/*" -print0)
        if [[ ${#py_files[@]} -gt 0 ]]; then
            # Use system ruff if available, otherwise uvx
            ruff_cmd=(uvx "ruff@${RUFF_VERSION}")
            if command -v ruff >/dev/null 2>&1; then
                ruff_cmd=(ruff)
                if $VERBOSE; then
                    detail "Using system ruff ($(ruff --version 2>&1 | head -1))"
                fi
            fi
            printf '%s\0' "${py_files[@]}" | xargs -0 "${ruff_cmd[@]}" check
        else
            info "No Python files found, skipping"
        fi
    ) >"$VALIDATE_TMPDIR/tier1_python.out" 2>"$VALIDATE_TMPDIR/tier1_python.err" &
    tier1_pids+=("$!")
    tier1_names+=("python")
fi

# Collect Tier 1 results in deterministic order
for ((i = 0; i < ${#tier1_pids[@]}; i++)); do
    t1_rc=0
    wait "${tier1_pids[$i]}" || t1_rc=$?
    t1_name="${tier1_names[$i]}"
    [[ -s "$VALIDATE_TMPDIR/tier1_${t1_name}.out" ]] && cat "$VALIDATE_TMPDIR/tier1_${t1_name}.out"
    [[ -s "$VALIDATE_TMPDIR/tier1_${t1_name}.err" ]] && cat "$VALIDATE_TMPDIR/tier1_${t1_name}.err" >&2
    if [[ $t1_rc -ne 0 ]]; then
        errors=$((errors + 1))
    fi
done
tier1_pids=()

# --- Tier 2: Platform-specific ---

# Gemini CLI ≥0.31.0 gates on auth config before dispatching any subcommand,
# even offline ones like `extensions validate`.  A dummy GEMINI_API_KEY
# satisfies the gate without calling the API.
: "${GEMINI_API_KEY:=not-a-real-key}"
export GEMINI_API_KEY

# Claude Code
if ! should_skip "claude"; then
    claude_should_run=false
    if [[ -d ".claude-plugin" ]]; then
        if ! $CHANGED_ONLY; then
            claude_should_run=true
        elif any_changed_prefix ".claude-plugin/" || any_changed_prefix "plugins/" || any_changed_prefix "commands/" || any_changed_prefix "agents/" || any_changed_prefix "hooks/" || any_changed_prefix "skills/"; then
            claude_should_run=true
        fi
    fi
    if $claude_should_run; then
        info "=== Validating Claude Code plugin ==="
        run_npx --yes "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" plugin validate . || errors=$((errors + 1))

        # Marketplace enumeration
        if [[ -f ".claude-plugin/marketplace.json" ]]; then
            echo "=== Validating marketplace plugins ==="
            local_mp=".claude-plugin/marketplace.json"
            plugin_count=$(jq -e -r '.plugins | length' "$local_mp") || {
                echo "Error: Failed to read plugins array from $local_mp" >&2
                errors=$((errors + 1))
                plugin_count=0
            }
            for ((i = 0; i < plugin_count; i++)); do
                mp_name=$(jq -r ".plugins[$i].name" "$local_mp")
                mp_source=$(jq -r ".plugins[$i].source" "$local_mp")
                mp_strict=$(jq -r "if .plugins[$i].strict == false then \"false\" else \"true\" end" "$local_mp")

                if [[ "$mp_strict" == "false" ]]; then
                    info "Skipping $mp_name (strict: false)"
                    continue
                fi

                info "Validating plugin: $mp_name"
                run_npx --yes "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" plugin validate "$mp_source" || errors=$((errors + 1))

                # Per-plugin Gemini extension
                if ! should_skip "gemini"; then
                    sub_gemini="$mp_source/gemini-extension.json"
                    if [[ -f "$sub_gemini" ]]; then
                        echo "Validating Gemini extension in: $mp_source"
                        run_npx --yes "@google/gemini-cli@${GEMINI_CLI_VERSION}" extensions validate "$mp_source" || errors=$((errors + 1))
                    fi
                fi
            done
        fi
    fi
fi

# Gemini CLI
if ! should_skip "gemini"; then
    if [[ -f "gemini-extension.json" ]] && { ! $CHANGED_ONLY || is_changed_file "gemini-extension.json"; }; then
        info "=== Validating Gemini extension ==="
        run_npx --yes "@google/gemini-cli@${GEMINI_CLI_VERSION}" extensions validate . || errors=$((errors + 1))
    fi
fi

# Pi
if ! should_skip "pi"; then
    pi_detected=false
    if [[ -f "package.json" ]] && jq -e '.pi' "package.json" >/dev/null 2>&1; then
        pi_detected=true
    fi
    for d in extensions skills prompts themes; do
        [[ -d "$d" ]] && pi_detected=true
    done

    if $pi_detected; then
        info "=== Validating Pi package ==="

        # Verify package.json pi paths resolve
        # Ref: pi-readme.md L351-L368 (pi key in package.json: extensions, skills, prompts, themes)
        if [[ -f "package.json" ]] && jq -e '.pi' "package.json" >/dev/null 2>&1; then
            while IFS=$'\t' read -r pi_key pi_path; do
                [[ -z "$pi_path" || "$pi_path" == "null" ]] && continue
                # Skip URL values only for known gallery fields (video, image)
                if [[ "$pi_key" == "video" || "$pi_key" == "image" ]] && [[ "$pi_path" =~ ^https?:// ]]; then
                    continue
                fi
                # Skip negation/exclusion globs (Pi uses ! prefix to exclude paths)
                # Not documented in pi-readme.md; observed Pi behavior consistent
                # with standard glob negation (e.g., "!prompts/README.md").
                if [[ "$pi_path" == !* ]]; then
                    continue
                fi
                if [[ ! -e "$pi_path" ]]; then
                    echo "Error: package.json pi path does not resolve: $pi_path" >&2
                    errors=$((errors + 1))
                fi
            done < <(jq -r '.pi | to_entries[] | . as $e | ($e.value | if type == "array" then .[] else . end | strings) as $v | "\($e.key)\t\($v)"' "package.json" 2>/dev/null || true)
        fi

        # Check for pi-package keyword (discovery convention)
        # Ref: pi-readme.md L363 (keywords: ["pi-package"])
        if [[ -f "package.json" ]]; then
            has_pi_keyword=$(jq -r '.keywords // [] | map(select(. == "pi-package")) | length' "package.json")
            if [[ "$has_pi_keyword" == "0" ]]; then
                echo "Warning: package.json missing \"pi-package\" keyword (recommended for Pi package discovery)" >&2
            fi
        fi

        # TypeScript syntax check for extensions
        ts_files=()
        while IFS= read -r -d '' f; do
            ts_files+=("$f")
        done < <(find -P . -path "./extensions/*.ts" -not -path "./node_modules/*" -not -path "*/vendor/*" -print0 2>/dev/null)
        if [[ ${#ts_files[@]} -gt 0 ]]; then
            if command -v npx >/dev/null 2>&1; then
                info "Checking TypeScript syntax in extensions/"
                for ts in "${ts_files[@]}"; do
                    tsc_output=$(npx --yes -p "typescript@${TYPESCRIPT_VERSION}" tsc --noEmit --allowJs --checkJs false "$ts" 2>&1) || {
                        echo "Error: TypeScript syntax error in $ts" >&2
                        echo "$tsc_output" >&2
                        errors=$((errors + 1))
                    }
                done
            fi
        fi
    fi
fi

# Codex
if ! should_skip "codex"; then
    if [[ -f "AGENTS.md" || -f "codex.md" ]]; then
        info "=== Detecting Codex agent files ==="
        for f in AGENTS.md codex.md; do
            if [[ -f "$f" ]]; then
                info "Found: $f"
                # Lint agent instruction files when global markdown was skipped
                # (avoid redundant re-lint when global markdown already ran).
                if ! $markdown_ran; then
                    if ! $CHANGED_ONLY || is_changed_file "$f"; then
                        "${markdownlint_cmd[@]}" "$f" \
                            ${markdownlint_config_args[@]+"${markdownlint_config_args[@]}"} || errors=$((errors + 1))
                    fi
                fi
            fi
        done
    fi
fi

# OpenCode
if ! should_skip "opencode"; then
    if [[ -f "AGENTS.md" ]]; then
        info "=== Detecting OpenCode agent files ==="
        info "Found: AGENTS.md"
        # Lint agent instruction files when global markdown was skipped
        # (and not already linted by codex above).
        if ! $markdown_ran && should_skip "codex"; then
            if ! $CHANGED_ONLY || is_changed_file "AGENTS.md"; then
                "${markdownlint_cmd[@]}" "AGENTS.md" \
                    ${markdownlint_config_args[@]+"${markdownlint_config_args[@]}"} || errors=$((errors + 1))
            fi
        fi
    fi
fi

# --- Cross-platform consistency ---

if ! should_skip "crosscheck"; then
    info "=== Cross-checking metadata consistency ==="

    # Manifest paths used throughout this block
    marketplace=".claude-plugin/marketplace.json"

    # Gather metadata from each manifest
    pj_name="" pj_version="" pj_description=""
    ge_name="" ge_version="" ge_description=""
    pi_name="" pi_version="" pi_description=""

    plugin_json=".claude-plugin/plugin.json"
    gemini_json="gemini-extension.json"
    pkg_json="package.json"

    # Field allowlist for plugin.json (used by root and sub-plugin checks)
    # Ref: claude-plugins-reference.md L296-L340 (required + metadata + component path fields)
    # Metadata fields: name, description, version, author, keywords, license, repository, homepage
    # Component path fields: commands, agents, skills, hooks, mcpServers, outputStyles, lspServers
    allowed_fields='["name","description","version","author","keywords","license","repository","homepage","commands","agents","skills","hooks","mcpServers","outputStyles","lspServers"]'

    # Field allowlist for gemini-extension.json (used by root and sub-plugin checks)
    # Ref: gemini-extension-config.ts L24-L48 (ExtensionConfig interface fields)
    # Ref: gemini-extension-reference.md L140 (description field, not in interface)
    # Ref: gemini-extension-reference.md L142-L144 (migratedTo field)
    # NOTE: "description" is in the reference docs but not the TS interface.
    gemini_allowed_fields='["name","version","description","mcpServers","contextFileName","excludeTools","settings","themes","plan","migratedTo"]'

    if [[ -f "$plugin_json" ]]; then
        if ! jq empty "$plugin_json" 2>/dev/null; then
            echo "Error: $plugin_json is not valid JSON" >&2
            errors=$((errors + 1))
        else
            pj_name=$(jq -r '.name // empty' "$plugin_json")
            pj_version=$(jq -r '.version // empty' "$plugin_json")
            pj_description=$(jq -r '.description // empty' "$plugin_json")

            # Field allowlist (structural check, no CLI needed)
            # Ref: claude-plugins-reference.md L296-L340 (full allowlist)
            bad_fields=$(jq -r --argjson allowed "$allowed_fields" \
                '[keys[] | select(. as $k | $allowed | index($k) | not)] | .[]' \
                "$plugin_json")
            if [[ -n "$bad_fields" ]]; then
                echo "Error: plugin.json has unrecognized fields: $bad_fields" >&2
                errors=$((errors + 1))
            fi
        fi
    fi

    if [[ -f "$gemini_json" ]]; then
        if ! jq empty "$gemini_json" 2>/dev/null; then
            echo "Error: $gemini_json is not valid JSON" >&2
            errors=$((errors + 1))
        else
            ge_name=$(jq -r '.name // empty' "$gemini_json")
            ge_version=$(jq -r '.version // empty' "$gemini_json")
            ge_description=$(jq -r '.description // empty' "$gemini_json")

            # Gemini extension name format: lowercase alphanumeric with dashes
            # Ref: gemini-extension-reference.md L132-L138 (name constraints)
            # Ref: gemini-extension-config.ts L24-L25 (name: string, required)
            if [[ -n "$ge_name" ]] && ! echo "$ge_name" | grep -qE '^[a-z0-9]([a-z0-9-]*[a-z0-9])?$'; then
                echo "Error: gemini-extension.json name '$ge_name' must be lowercase alphanumeric with dashes" >&2
                errors=$((errors + 1))
            fi

            # Field allowlist (structural check)
            ge_bad_fields=$(jq -r --argjson allowed "$gemini_allowed_fields" \
                '[keys[] | select(. as $k | $allowed | index($k) | not)] | .[]' \
                "$gemini_json")
            if [[ -n "$ge_bad_fields" ]]; then
                echo "Error: gemini-extension.json has unrecognized fields: $ge_bad_fields" >&2
                errors=$((errors + 1))
            fi
        fi
    fi

    if [[ -f "$pkg_json" ]] && jq -e '.pi' "$pkg_json" >/dev/null 2>&1; then
        pi_name=$(jq -r '.name // empty' "$pkg_json")
        pi_version=$(jq -r '.version // empty' "$pkg_json")
        pi_description=$(jq -r '.description // empty' "$pkg_json")
    fi

    # Compare plugin.json ↔ gemini-extension.json
    # Ref: claude-plugins-reference.md L274-L276, gemini-extension-reference.md L114-L116
    if [[ -n "$pj_name" && -n "$ge_name" && "$pj_name" != "$ge_name" ]]; then
        echo "Error: Name mismatch: plugin.json='$pj_name' gemini-extension.json='$ge_name'" >&2
        errors=$((errors + 1))
    fi
    if [[ -n "$pj_version" && -n "$ge_version" && "$pj_version" != "$ge_version" ]]; then
        echo "Error: Version mismatch: plugin.json='$pj_version' gemini-extension.json='$ge_version'" >&2
        errors=$((errors + 1))
    fi
    if [[ -n "$pj_description" && -n "$ge_description" && "$pj_description" != "$ge_description" ]]; then
        echo "Error: Description mismatch: plugin.json='$pj_description' gemini-extension.json='$ge_description'" >&2
        errors=$((errors + 1))
    fi

    # Compare plugin.json ↔ package.json (pi)
    if [[ -n "$pj_name" && -n "$pi_name" && "$pj_name" != "$pi_name" ]]; then
        echo "Error: Name mismatch: plugin.json='$pj_name' package.json='$pi_name'" >&2
        errors=$((errors + 1))
    fi
    if [[ -n "$pj_version" && -n "$pi_version" && "$pj_version" != "$pi_version" ]]; then
        echo "Error: Version mismatch: plugin.json='$pj_version' package.json='$pi_version'" >&2
        errors=$((errors + 1))
    fi
    if [[ -n "$pj_description" && -n "$pi_description" && "$pj_description" != "$pi_description" ]]; then
        echo "Error: Description mismatch: plugin.json='$pj_description' package.json='$pi_description'" >&2
        errors=$((errors + 1))
    fi

    # Compare gemini-extension.json ↔ package.json (pi)
    if [[ -n "$ge_name" && -n "$pi_name" && "$ge_name" != "$pi_name" ]]; then
        echo "Error: Name mismatch: gemini-extension.json='$ge_name' package.json='$pi_name'" >&2
        errors=$((errors + 1))
    fi
    if [[ -n "$ge_version" && -n "$pi_version" && "$ge_version" != "$pi_version" ]]; then
        echo "Error: Version mismatch: gemini-extension.json='$ge_version' package.json='$pi_version'" >&2
        errors=$((errors + 1))
    fi
    if [[ -n "$ge_description" && -n "$pi_description" && "$ge_description" != "$pi_description" ]]; then
        echo "Error: Description mismatch: gemini-extension.json='$ge_description' package.json='$pi_description'" >&2
        errors=$((errors + 1))
    fi

    # Gemini contextFileName file resolution (handles string or string[])
    # Ref: gemini-extension-reference.md L153-L157 (contextFileName semantics)
    # Ref: gemini-extension-config.ts L28 (contextFileName?: string | string[])
    if [[ -f "$gemini_json" ]]; then
        info "=== Checking Gemini extension context files ==="
        ctx_type=$(jq -r '.contextFileName | type' "$gemini_json")
        if [[ "$ctx_type" == "string" ]]; then
            context_file=$(jq -r '.contextFileName' "$gemini_json")
            if [[ -n "$context_file" && "$context_file" != "null" ]]; then
                if [[ ! -f "$context_file" ]]; then
                    echo "Error: gemini-extension.json references '$context_file' but file not found" >&2
                    errors=$((errors + 1))
                fi
            else
                if [[ ! -f "GEMINI.md" ]]; then
                    info "Note: No contextFileName and no GEMINI.md (Gemini gets no root context)"
                fi
            fi
        elif [[ "$ctx_type" == "array" ]]; then
            while IFS= read -r context_file; do
                [[ -z "$context_file" || "$context_file" == "null" ]] && continue
                if [[ ! -f "$context_file" ]]; then
                    echo "Error: gemini-extension.json references '$context_file' but file not found" >&2
                    errors=$((errors + 1))
                fi
            done < <(jq -r '.contextFileName[]' "$gemini_json")
        else
            if [[ ! -f "GEMINI.md" ]]; then
                info "Note: No contextFileName and no GEMINI.md (Gemini gets no root context)"
            fi
        fi
    fi

    # Gemini extension sub-component validation (structural, no CLI needed)
    # Bundled under crosscheck so tests can skip the gemini CLI while
    # still exercising structural checks.
    # Ref: gemini-extension-reference.md L208-L218 (commands), L219-L223 (hooks),
    #      L231-L236 (agents), L238-L246 (policies)
    if [[ -f "$gemini_json" ]]; then
        if [[ -f "hooks/hooks.json" ]]; then
            detail "Checking hooks/hooks.json syntax"
            if ! jq empty "hooks/hooks.json" 2>/dev/null; then
                echo "Error: hooks/hooks.json is not valid JSON" >&2
                errors=$((errors + 1))
            fi
        fi

        if [[ -d "commands" ]]; then
            ge_toml_files=()
            while IFS= read -r -d '' f; do
                ge_toml_files+=("$f")
            done < <(find -P commands -name "*.toml" -print0 2>/dev/null)
            if [[ ${#ge_toml_files[@]} -gt 0 ]]; then
                if command -v taplo >/dev/null 2>&1; then
                    detail "Checking commands/*.toml syntax"
                    printf '%s\0' "${ge_toml_files[@]}" | xargs -0 taplo check || errors=$((errors + 1))
                else
                    detail "taplo not found, skipping commands/*.toml syntax check"
                fi
            fi
        fi

        if [[ -d "policies" ]]; then
            ge_policy_files=()
            while IFS= read -r -d '' f; do
                ge_policy_files+=("$f")
            done < <(find -P policies -name "*.toml" -print0 2>/dev/null)
            if [[ ${#ge_policy_files[@]} -gt 0 ]]; then
                if command -v taplo >/dev/null 2>&1; then
                    detail "Checking policies/*.toml syntax"
                    printf '%s\0' "${ge_policy_files[@]}" | xargs -0 taplo check || errors=$((errors + 1))
                else
                    detail "taplo not found, skipping policies/*.toml syntax check"
                fi
            fi
        fi

        if [[ -d "agents" ]]; then
            while IFS= read -r -d '' agent_md; do
                # Verify agents/*.md files have YAML frontmatter (opening + closing ---)
                fm_delimiters=$(grep -c '^---$' "$agent_md" 2>/dev/null || echo 0)
                if ! head -1 "$agent_md" | grep -q '^---$'; then
                    echo "Error: $agent_md missing YAML frontmatter (expected --- delimiter)" >&2
                    errors=$((errors + 1))
                elif [[ "$fm_delimiters" -lt 2 ]]; then
                    echo "Error: $agent_md has opening --- but no closing frontmatter delimiter" >&2
                    errors=$((errors + 1))
                fi
            done < <(find -P agents -name "*.md" -print0 2>/dev/null)
        fi
    fi

    # Marketplace top-level validation
    # Ref: claude-plugin-marketplaces.md L152-L157 (required fields: name, owner, plugins)
    if [[ -f "$marketplace" ]]; then
        info "=== Validating marketplace.json structure ==="
        # Required: name
        # Ref: claude-plugin-marketplaces.md L155 (name field)
        mp_top_name=$(jq -r '.name // empty' "$marketplace")
        if [[ -z "$mp_top_name" ]]; then
            echo "Error: marketplace.json missing required name field" >&2
            errors=$((errors + 1))
        fi
        # Required: owner.name
        # Ref: claude-plugin-marketplaces.md L156,L167 (owner.name required)
        mp_owner_name=$(jq -r '.owner.name // empty' "$marketplace")
        if [[ -z "$mp_owner_name" ]]; then
            echo "Error: marketplace.json missing required owner.name field" >&2
            errors=$((errors + 1))
        fi
        # Required: plugins array
        # Ref: claude-plugin-marketplaces.md L157 (plugins array required)
        if ! jq -e '.plugins | type == "array"' "$marketplace" >/dev/null 2>&1; then
            echo "Error: marketplace.json missing required plugins array" >&2
            errors=$((errors + 1))
        fi
        # Validate source paths resolve (relative paths only)
        # Ref: claude-plugin-marketplaces.md L109-L111 (plugins can't reference files outside dir)
        mp_src_count=$(jq -e -r '.plugins | length' "$marketplace" 2>/dev/null) || mp_src_count=0
        for ((i = 0; i < mp_src_count; i++)); do
            mp_src=$(jq -r ".plugins[$i].source" "$marketplace")
            mp_src_name=$(jq -r ".plugins[$i].name" "$marketplace")
            # Only check relative paths (not URLs, not github: refs)
            if [[ -n "$mp_src" && "$mp_src" != "null" && ! "$mp_src" =~ ^(https?://|github:|git@|npm:) ]]; then
                if [[ "$mp_src" == *..* ]]; then
                    echo "Error: marketplace.json plugin '$mp_src_name' source path contains '..': $mp_src" >&2
                    errors=$((errors + 1))
                elif [[ ! -d "$mp_src" ]]; then
                    echo "Error: marketplace.json plugin '$mp_src_name' source path does not resolve: $mp_src" >&2
                    errors=$((errors + 1))
                fi
            fi
        done
    fi

    # Marketplace cross-checks
    if [[ -f "$marketplace" ]]; then
        info "=== Cross-checking marketplace metadata ==="
        mp_count=$(jq -e -r '.plugins | length' "$marketplace" 2>/dev/null) || mp_count=0
        for ((i = 0; i < mp_count; i++)); do
            mp_name=$(jq -r ".plugins[$i].name" "$marketplace")
            mp_source=$(jq -r ".plugins[$i].source" "$marketplace")
            mp_strict=$(jq -r "if .plugins[$i].strict == false then \"false\" else \"true\" end" "$marketplace")
            mp_version=$(jq -r ".plugins[$i].version // empty" "$marketplace")
            mp_description=$(jq -r ".plugins[$i].description // empty" "$marketplace")

            [[ "$mp_strict" == "false" ]] && continue

            sub_pj="$mp_source/.claude-plugin/plugin.json"
            sub_ge="$mp_source/gemini-extension.json"

            if [[ -f "$sub_pj" ]]; then
                if ! jq empty "$sub_pj" 2>/dev/null; then
                    echo "Error: $mp_name plugin.json is not valid JSON ($sub_pj)" >&2
                    errors=$((errors + 1))
                else
                    sub_pj_name=$(jq -r '.name // empty' "$sub_pj")
                    sub_pj_version=$(jq -r '.version // empty' "$sub_pj")
                    sub_pj_description=$(jq -r '.description // empty' "$sub_pj")

                    if [[ -n "$mp_name" && -n "$sub_pj_name" && "$mp_name" != "$sub_pj_name" ]]; then
                        echo "Error: Name mismatch for $mp_name: marketplace='$mp_name' plugin.json='$sub_pj_name'" >&2
                        errors=$((errors + 1))
                    fi
                    if [[ -n "$mp_version" && -n "$sub_pj_version" && "$mp_version" != "$sub_pj_version" ]]; then
                        echo "Error: Version mismatch for $mp_name: marketplace='$mp_version' plugin.json='$sub_pj_version'" >&2
                        errors=$((errors + 1))
                    fi
                    if [[ -n "$mp_description" && -n "$sub_pj_description" && "$mp_description" != "$sub_pj_description" ]]; then
                        echo "Error: Description mismatch for $mp_name: marketplace='$mp_description' plugin.json='$sub_pj_description'" >&2
                        errors=$((errors + 1))
                    fi

                    # Per-plugin field allowlist
                    sub_bad=$(jq -r --argjson allowed "$allowed_fields" \
                        '[keys[] | select(. as $k | $allowed | index($k) | not)] | .[]' \
                        "$sub_pj")
                    if [[ -n "$sub_bad" ]]; then
                        echo "Error: $mp_name plugin.json has unrecognized fields: $sub_bad" >&2
                        errors=$((errors + 1))
                    fi
                fi
            fi

            if [[ -f "$sub_ge" ]]; then
                if ! jq empty "$sub_ge" 2>/dev/null; then
                    echo "Error: $mp_name gemini-extension.json is not valid JSON ($sub_ge)" >&2
                    errors=$((errors + 1))
                else
                    sub_ge_name=$(jq -r '.name // empty' "$sub_ge")
                    sub_ge_version=$(jq -r '.version // empty' "$sub_ge")
                    sub_ge_description=$(jq -r '.description // empty' "$sub_ge")

                    if [[ -n "$mp_name" && -n "$sub_ge_name" && "$mp_name" != "$sub_ge_name" ]]; then
                        echo "Error: Name mismatch for $mp_name: marketplace='$mp_name' gemini-extension.json='$sub_ge_name'" >&2
                        errors=$((errors + 1))
                    fi
                    if [[ -n "$mp_version" && -n "$sub_ge_version" && "$mp_version" != "$sub_ge_version" ]]; then
                        echo "Error: Version mismatch for $mp_name: marketplace='$mp_version' gemini-extension.json='$sub_ge_version'" >&2
                        errors=$((errors + 1))
                    fi
                    if [[ -n "$mp_description" && -n "$sub_ge_description" && "$mp_description" != "$sub_ge_description" ]]; then
                        echo "Error: Description mismatch for $mp_name: marketplace='$mp_description' gemini-extension.json='$sub_ge_description'" >&2
                        errors=$((errors + 1))
                    fi

                    # Per-plugin Gemini field allowlist
                    sub_ge_bad=$(jq -r --argjson allowed "$gemini_allowed_fields" \
                        '[keys[] | select(. as $k | $allowed | index($k) | not)] | .[]' \
                        "$sub_ge")
                    if [[ -n "$sub_ge_bad" ]]; then
                        echo "Error: $mp_name gemini-extension.json has unrecognized fields: $sub_ge_bad" >&2
                        errors=$((errors + 1))
                    fi
                fi
            fi
        done
    fi

    # Marketplace sub-plugin contextFileName resolution (handles string or string[])
    if [[ -f "$marketplace" ]]; then
        info "=== Checking Gemini extension context files (marketplace) ==="
        mp_ctx_count=$(jq -e -r '.plugins | length' "$marketplace" 2>/dev/null) || mp_ctx_count=0
        for ((i = 0; i < mp_ctx_count; i++)); do
            mp_source=$(jq -r ".plugins[$i].source" "$marketplace")
            mp_strict=$(jq -r "if .plugins[$i].strict == false then \"false\" else \"true\" end" "$marketplace")
            [[ "$mp_strict" == "false" ]] && continue

            sub_gemini="$mp_source/gemini-extension.json"
            [[ -f "$sub_gemini" ]] || continue

            mp_name=$(jq -r ".plugins[$i].name" "$marketplace")
            ctx_type=$(jq -r '.contextFileName | type' "$sub_gemini")
            if [[ "$ctx_type" == "string" ]]; then
                sub_ctx=$(jq -r '.contextFileName' "$sub_gemini")
                if [[ -n "$sub_ctx" && "$sub_ctx" != "null" ]]; then
                    if [[ ! -f "$mp_source/$sub_ctx" ]]; then
                        echo "Error: $mp_name gemini-extension.json references '$sub_ctx' but file not found" >&2
                        errors=$((errors + 1))
                    fi
                else
                    if [[ ! -f "$mp_source/GEMINI.md" ]]; then
                        info "Note: $mp_name has no contextFileName and no GEMINI.md (Gemini gets no root context)"
                    fi
                fi
            elif [[ "$ctx_type" == "array" ]]; then
                while IFS= read -r sub_ctx; do
                    [[ -z "$sub_ctx" || "$sub_ctx" == "null" ]] && continue
                    if [[ ! -f "$mp_source/$sub_ctx" ]]; then
                        echo "Error: $mp_name gemini-extension.json references '$sub_ctx' but file not found" >&2
                        errors=$((errors + 1))
                    fi
                done < <(jq -r '.contextFileName[]' "$sub_gemini")
            else
                if [[ ! -f "$mp_source/GEMINI.md" ]]; then
                    info "Note: $mp_name has no contextFileName and no GEMINI.md (Gemini gets no root context)"
                fi
            fi
        done
    fi
fi

# --- SKILL.md validation (Agent Skills specification) ---

if ! should_skip "skills"; then
    # Discover skill directories from all known paths
    skill_dirs=()
    for sd in skills .agents/skills .claude/skills .opencode/skills; do
        [[ -d "$sd" ]] && skill_dirs+=("$sd")
    done
    while IFS= read -r -d '' d; do
        skill_dirs+=("$d")
    done < <(find -P . -path "*/plugins/*/skills" -type d -print0 2>/dev/null)

    # Allowed frontmatter fields (Agent Skills spec)
    # Ref: agentskills-specification.mdx L49-L54 (frontmatter field table)
    allowed_fm_fields="name description license allowed-tools metadata compatibility"
    # Known agent-specific extensions (warning, not error)
    # Ref: pi-skills.md L148 (disable-model-invocation frontmatter field)
    known_extensions="user-invocable argument-hint disable-model-invocation"

    if [[ ${#skill_dirs[@]} -gt 0 ]]; then
        info "=== Checking SKILL.md (Agent Skills specification) ==="

        # Collect SKILL.md files (scoped to changed files when --changed is active)
        skill_files=()
        while IFS= read -r -d '' skill_file; do
            if $CHANGED_ONLY && ! is_changed_file "$skill_file"; then
                continue
            fi
            skill_files+=("$skill_file")
        done < <(find -P "${skill_dirs[@]}" -name "SKILL.md" -print0)

        # Parse all SKILL.md frontmatters in a single node/js-yaml pass.
        # If js-yaml is unavailable (network/registry), emit one error and skip
        # YAML parsing — avoids misleading per-file "Malformed YAML" errors.
        skills_fm_file="$VALIDATE_TMPDIR/skills_fm.json"
        js_yaml_available=true
        if [[ ${#skill_files[@]} -gt 0 ]]; then
            if ! parse_skill_frontmatters "$skills_fm_file" "${skill_files[@]}"; then
                echo "Error: js-yaml is not available (npx js-yaml@${JS_YAML_VERSION} failed). Check network/registry." >&2
                errors=$((errors + 1))
                js_yaml_available=false
            fi
        fi

        # Collect validated skill names for duplicate detection,
        # avoiding a second parse pass over every SKILL.md.
        validated_skill_names=()

        for ((skill_idx = 0; skill_idx < ${#skill_files[@]}; skill_idx++)); do
            skill_file="${skill_files[$skill_idx]}"
            skill_dir=$(dirname "$skill_file")
            folder_name=$(basename "$skill_dir")

            if ! $js_yaml_available; then
                # Tool unavailable — skip YAML parsing (already reported once above)
                detail "  Skipping YAML parsing for $skill_file (js-yaml unavailable)"
                continue
            fi

            fm_entry=$(jq -c ".[$skill_idx]" "$skills_fm_file")
            fm_ok=$(echo "$fm_entry" | jq -r '.ok')
            if [[ "$fm_ok" != "true" ]]; then
                fm_empty=$(echo "$fm_entry" | jq -r '.empty')
                if [[ "$fm_empty" == "true" ]]; then
                    echo "Error: Empty YAML frontmatter in $skill_file" >&2
                else
                    fm_stderr=$(echo "$fm_entry" | jq -r '.error // ""')
                    echo "Error: Failed to parse YAML frontmatter in $skill_file" >&2
                    [[ -n "$fm_stderr" ]] && detail "  $fm_stderr"
                fi
                errors=$((errors + 1))
                continue
            fi
            fm_json=$(echo "$fm_entry" | jq -c '.data')
            if ! echo "$fm_json" | jq -e 'type == "object"' >/dev/null 2>&1; then
                echo "Error: YAML frontmatter is not a mapping in $skill_file" >&2
                errors=$((errors + 1))
                continue
            fi

            # --- name: required ---
            # Ref: agentskills-specification.mdx L49 (name: required)
            fm_name=$(echo "$fm_json" | jq -r '.name // ""')
            if [[ -z "$fm_name" ]]; then
                echo "Error: No frontmatter 'name' in $skill_file" >&2
                errors=$((errors + 1))
                continue
            fi

            # Collect for duplicate detection (avoids re-parsing)
            validated_skill_names+=("$fm_name")

            # Name format: max 64 chars
            # Ref: agentskills-specification.mdx L49,L59 (max 64 characters)
            if [[ ${#fm_name} -gt 64 ]]; then
                echo "Error: Skill name '$fm_name' exceeds 64-char limit (${#fm_name} chars) in $skill_file" >&2
                errors=$((errors + 1))
            fi

            # Name format: lowercase alnum + hyphens only
            # Ref: agentskills-specification.mdx L49,L60 (lowercase alphanumeric + hyphens)
            if ! echo "$fm_name" | grep -qE '^[a-z0-9-]+$'; then
                echo "Error: Skill name '$fm_name' contains invalid characters (must be lowercase alphanumeric + hyphens) in $skill_file" >&2
                errors=$((errors + 1))
            fi

            # Name format: no leading/trailing hyphens
            # Ref: agentskills-specification.mdx L61 (must not start or end with -)
            if [[ "$fm_name" == -* || "$fm_name" == *- ]]; then
                echo "Error: Skill name '$fm_name' must not start or end with a hyphen in $skill_file" >&2
                errors=$((errors + 1))
            fi

            # Name format: no consecutive hyphens
            # Ref: agentskills-specification.mdx L62 (must not contain consecutive hyphens)
            if [[ "$fm_name" == *--* ]]; then
                echo "Error: Skill name '$fm_name' must not contain consecutive hyphens in $skill_file" >&2
                errors=$((errors + 1))
            fi

            # Name must match folder (configurable via skip)
            # Ref: agentskills-specification.mdx L63 (must match parent directory name)
            if ! should_skip "skill-name-match" && [[ "$fm_name" != "$folder_name" ]]; then
                # Promoted SKILL.md (sitting in a category dir) gets warning, not error
                grandparent=$(basename "$(dirname "$skill_dir")")
                if [[ "$grandparent" == "skills" || "$grandparent" == "tools" || "$grandparent" == "howto" ]]; then
                    echo "Warning: Promoted SKILL.md name doesn't match folder: frontmatter='$fm_name' folder='$folder_name' in $skill_file" >&2
                else
                    echo "Error: SKILL.md name mismatch: frontmatter='$fm_name' folder='$folder_name' in $skill_file" >&2
                    errors=$((errors + 1))
                fi
            fi

            # --- description: required, non-empty, max 1024 chars ---
            # Ref: agentskills-specification.mdx L50 (max 1024 chars, non-empty)
            fm_desc=$(echo "$fm_json" | jq -r '.description // ""')
            if [[ -z "$fm_desc" ]]; then
                echo "Error: No frontmatter 'description' (or empty value) in $skill_file" >&2
                errors=$((errors + 1))
            elif [[ ${#fm_desc} -gt 1024 ]]; then
                echo "Error: Description exceeds 1024-char limit (${#fm_desc} chars) in $skill_file" >&2
                errors=$((errors + 1))
            fi

            # --- compatibility: max 500 chars if present ---
            # Ref: agentskills-specification.mdx L52 (max 500 characters)
            fm_compat=$(echo "$fm_json" | jq -r '.compatibility // ""')
            if [[ -n "$fm_compat" && ${#fm_compat} -gt 500 ]]; then
                echo "Error: Compatibility exceeds 500-char limit (${#fm_compat} chars) in $skill_file" >&2
                errors=$((errors + 1))
            fi

            # --- Frontmatter field allowlist ---
            # Ref: agentskills-specification.mdx L49-L54 (only specified fields permitted)
            while IFS= read -r field_name; do
                [[ -z "$field_name" ]] && continue
                # Check against spec allowlist
                if ! echo " $allowed_fm_fields " | grep -q " $field_name "; then
                    if echo " $known_extensions " | grep -q " $field_name "; then
                        detail "Warning: '$field_name' is not part of the Agent Skills specification; may not be portable across agents ($skill_file)"
                    else
                        echo "Error: Unexpected frontmatter field '$field_name' in $skill_file (allowed: $allowed_fm_fields)" >&2
                        errors=$((errors + 1))
                    fi
                fi
            done < <(echo "$fm_json" | jq -r 'keys[]')

            # --- Quality: description too short ---
            if [[ -n "$fm_desc" && ${#fm_desc} -lt 20 ]]; then
                quality_warn "Description is only ${#fm_desc} chars (consider ≥20 for agent matching) in $skill_file"
            fi

            # --- Quality: description missing trigger language ---
            if [[ -n "$fm_desc" ]] && ! echo "$fm_desc" | grep -qiE '(^|[^[:alnum:]])(use (when|whenever|for|if|this|to|before|after)|when (you|asked|working|a user|investigating|building|debugging|reviewing|creating|editing|running|deploying)|invoke (when|for)|triggers?( on| when| phrases|:)|triggered (by|when)|designed for|call when|run when)'; then
                quality_warn "Description lacks trigger language (e.g. 'use when ...') in $skill_file"
            fi

            # --- Quality: body checks (empty, too long, broken links) ---
            skill_body=$(awk '{ sub(/\r$/, "") } /^---$/{if(++c==2){body=1; next}} body{print}' "$skill_file")
            skill_body_stripped=$(echo "$skill_body" | sed '/^[[:space:]]*$/d')

            if [[ -z "$skill_body_stripped" ]]; then
                quality_warn "SKILL.md body is empty (no instructions after frontmatter) in $skill_file"
            else
                body_lines=$(echo "$skill_body" | wc -l | tr -d ' ')
                if [[ "$body_lines" -gt 500 ]]; then
                    quality_warn "SKILL.md body is $body_lines lines (recommended <500) in $skill_file"
                fi

                # Check for broken local links in body (errors by default; skippable via --skip skill-links).
                # Track opening fence char + length (CommonMark) and strip inline code spans
                # (``...`` then `...`) before extracting links, strip optional link titles,
                # and skip URI schemes (https:, mailto:, ftp:, tel:, etc.) and pure anchors.
                # shellcheck disable=SC2016  # backtick patterns are literal sed/awk matches
                if ! should_skip "skill-links"; then
                    while IFS= read -r link_target; do
                        [[ -z "$link_target" ]] && continue
                        if [[ ! -e "$skill_dir/$link_target" ]]; then
                            echo "Error: Broken link target '$link_target' in $skill_file" >&2
                            errors=$((errors + 1))
                        fi
                    done < <(echo "$skill_body" \
                        | awk '
                            {
                                line = $0
                                sub(/^[[:space:]]*/, "", line)
                                if (!in_fence) {
                                    if (match(line, /^(```+|~~~+)/)) {
                                        fence_char = substr(line, 1, 1)
                                        fence_len = RLENGTH
                                        in_fence = 1
                                        next
                                    }
                                    print
                                } else {
                                    if (substr(line, 1, 1) == fence_char && match(line, /^(```+|~~~+)[[:space:]]*$/)) {
                                        # Trim trailing whitespace to verify exact fence run length
                                        trimmed = line
                                        sub(/[[:space:]]*$/, "", trimmed)
                                        if (length(trimmed) >= fence_len) {
                                            in_fence = 0
                                        }
                                    }
                                }
                            }
                        ' \
                        | sed 's/``[^`]*``//g' | sed 's/`[^`]*`//g' \
                        | grep -oE '\]\(([^)]+)\)' | sed 's/\](//' | sed 's/)//' \
                        | sed -E "s/[[:space:]]+[\"'\\(].*$//; s/^<//; s/>$//" \
                        | grep -vE '^([a-zA-Z][a-zA-Z0-9+.-]*:|#)' | sed 's/#.*//' | grep -v '^$')
                fi
            fi

        done

        if $CHANGED_ONLY; then
            detail "Skipping duplicate skill name check in --changed mode"
        elif [[ ${#validated_skill_names[@]} -gt 0 ]]; then
            info "=== Checking for duplicate skill names ==="
            dupes=$(printf '%s\n' "${validated_skill_names[@]}" | sort | uniq -d)
            if [[ -n "$dupes" ]]; then
                echo "Error: Duplicate skill names found:" >&2
                echo "$dupes" >&2
                errors=$((errors + 1))
            fi
        fi
    fi
fi

# --- Tier 3: Deployment verification ---

if $CHECK_DEPLOY; then

    # Claude Code deployment check
    if command -v claude >/dev/null 2>&1; then
        info "=== Checking deployment (Claude Code) ==="

        # Check marketplace registration
        if [[ -f ".claude-plugin/marketplace.json" ]]; then
            mp_name_expected=$(jq -r '.name // empty' \
                ".claude-plugin/marketplace.json")
            if [[ -n "$mp_name_expected" ]]; then
                if mp_list=$(claude plugin marketplace list --json 2>&1); then
                    if echo "$mp_list" | jq -e \
                        --arg n "$mp_name_expected" \
                        '[.[] | select(.name == $n)] | length > 0' \
                        >/dev/null 2>&1; then
                        info "  ✓ marketplace ${mp_name_expected}: registered"
                    else
                        echo "Error: marketplace ${mp_name_expected}: not registered" >&2
                        errors=$((errors + 1))
                    fi
                else
                    echo "Error: claude plugin marketplace list failed" >&2
                    detail "  $mp_list"
                    errors=$((errors + 1))
                fi
            fi
        fi

        # Check plugin installation and enabled state
        plugin_list=""
        if [[ -f ".claude-plugin/plugin.json" ]] || [[ -f ".claude-plugin/marketplace.json" ]]; then
            if ! plugin_list=$(claude plugin list --json 2>&1); then
                echo "Error: claude plugin list failed" >&2
                detail "  $plugin_list"
                errors=$((errors + 1))
                plugin_list=""
            fi
        fi

        # Root plugin
        if [[ -n "$plugin_list" && -f ".claude-plugin/plugin.json" ]]; then
            root_pj_name=$(jq -r '.name // empty' \
                ".claude-plugin/plugin.json")
            if [[ -n "$root_pj_name" ]]; then
                plugin_match=$(echo "$plugin_list" | jq -r \
                    --arg n "$root_pj_name" \
                    '[.[] | select(.id | startswith($n + "@"))] | .[0]')
                if [[ "$plugin_match" != "null" && -n "$plugin_match" ]]; then
                    is_enabled=$(echo "$plugin_match" | jq -r '.enabled')
                    if [[ "$is_enabled" == "true" ]]; then
                        info "  ✓ plugin ${root_pj_name}: installed and enabled"
                    else
                        echo "Error: plugin ${root_pj_name}: installed but not enabled" >&2
                        errors=$((errors + 1))
                    fi
                else
                    echo "Error: plugin ${root_pj_name}: not installed" >&2
                    errors=$((errors + 1))
                fi
            fi
        fi

        # Marketplace sub-plugins
        if [[ -n "$plugin_list" && -f ".claude-plugin/marketplace.json" ]]; then
            if ! mp_deploy_count=$(jq -e -r '.plugins | length' \
                ".claude-plugin/marketplace.json" 2>/dev/null); then
                echo "Error: failed to parse .claude-plugin/marketplace.json (.plugins)" >&2
                errors=$((errors + 1))
                mp_deploy_count=0
            fi
            for ((i = 0; i < mp_deploy_count; i++)); do
                sub_name=$(jq -r ".plugins[$i].name" \
                    ".claude-plugin/marketplace.json")
                # Skip if already checked as root plugin
                [[ "$sub_name" == "${root_pj_name:-}" ]] && continue
                plugin_match=$(echo "$plugin_list" | jq -r \
                    --arg n "$sub_name" \
                    '[.[] | select(.id | startswith($n + "@"))] | .[0]')
                if [[ "$plugin_match" != "null" && -n "$plugin_match" ]]; then
                    is_enabled=$(echo "$plugin_match" | jq -r '.enabled')
                    if [[ "$is_enabled" == "true" ]]; then
                        info "  ✓ plugin ${sub_name}: installed and enabled"
                    else
                        echo "Error: plugin ${sub_name}: installed but not enabled" >&2
                        errors=$((errors + 1))
                    fi
                else
                    echo "Error: plugin ${sub_name}: not installed" >&2
                    errors=$((errors + 1))
                fi
            done
        fi
    else
        detail "Claude CLI not found, skipping deployment check"
    fi

    # Gemini CLI deployment check
    if command -v gemini >/dev/null 2>&1; then
        if [[ -f "gemini-extension.json" ]]; then
            info "=== Checking deployment (Gemini CLI) ==="
            ge_deploy_name=$(jq -r '.name // empty' "gemini-extension.json")
            if [[ -n "$ge_deploy_name" ]]; then
                if ext_list=$(gemini extensions list -o json 2>&1); then
                    ext_match=$(echo "$ext_list" | jq -r \
                        --arg n "$ge_deploy_name" \
                        '[.[] | select(.name == $n)] | .[0]')
                    if [[ "$ext_match" != "null" && -n "$ext_match" ]]; then
                        is_active=$(echo "$ext_match" | jq -r '.isActive')
                        if [[ "$is_active" == "true" ]]; then
                            info "  ✓ extension ${ge_deploy_name}: installed and enabled"
                        else
                            echo "Error: extension ${ge_deploy_name}: installed but disabled" >&2
                            errors=$((errors + 1))
                        fi
                    else
                        echo "Error: extension ${ge_deploy_name}: not installed" >&2
                        errors=$((errors + 1))
                    fi
                else
                    echo "Error: gemini extensions list failed" >&2
                    detail "  $ext_list"
                    errors=$((errors + 1))
                fi
            fi
        fi

        # Gemini skills deployment check (gemini skills list)
        # Verifies repo skills are installed via Gemini's first-class skill management.
        # Only runs when gemini-extension.json is present (Gemini extension context).
        if [[ -f "gemini-extension.json" ]]; then
            deploy_ge_skill_files=()
            for sd in skills .agents/skills .claude/skills .opencode/skills; do
                [[ -d "$sd" ]] || continue
                while IFS= read -r -d '' skill_file; do
                    deploy_ge_skill_files+=("$skill_file")
                done < <(find -P "$sd" -name "SKILL.md" -print0)
            done
            deploy_ge_skill_names=()
            if [[ ${#deploy_ge_skill_files[@]} -gt 0 ]]; then
                deploy_ge_fm="$VALIDATE_TMPDIR/deploy_ge_fm.json"
                if parse_skill_frontmatters "$deploy_ge_fm" "${deploy_ge_skill_files[@]}"; then
                    for ((d_idx = 0; d_idx < ${#deploy_ge_skill_files[@]}; d_idx++)); do
                        fm_name=$(jq -r ".[$d_idx].data.name // empty" "$deploy_ge_fm" 2>/dev/null) || fm_name=""
                        if [[ -n "$fm_name" ]]; then
                            deploy_ge_skill_names+=("$fm_name")
                        else
                            echo "Warning: Could not extract skill name from ${deploy_ge_skill_files[$d_idx]}" >&2
                            fm_err=$(jq -r ".[$d_idx].error // empty" "$deploy_ge_fm" 2>/dev/null) || fm_err=""
                            [[ -n "$fm_err" ]] && detail "  $fm_err"
                        fi
                    done
                else
                    echo "Warning: js-yaml unavailable; skipping Gemini skills name extraction" >&2
                fi
            fi
            if [[ ${#deploy_ge_skill_names[@]} -gt 0 ]]; then
                info "=== Checking deployment (Gemini skills) ==="
                if ge_skills_list=$(gemini skills list 2>&1); then
                    for skill_name in "${deploy_ge_skill_names[@]}"; do
                        if echo "$ge_skills_list" | grep -qE "(^|[[:space:]])${skill_name}([[:space:]]|$)"; then
                            info "  ✓ skill ${skill_name}: registered"
                        else
                            echo "Error: skill ${skill_name}: not found in gemini skills list" >&2
                            errors=$((errors + 1))
                        fi
                    done
                else
                    echo "Error: gemini skills list failed" >&2
                    detail "  $ge_skills_list"
                    errors=$((errors + 1))
                fi
            fi
        fi
    else
        detail "Gemini CLI not found, skipping deployment check"
    fi

    # Shared skills hub deployment check
    # Checks ~/.agents/skills/ for expected skill directories.
    # Override with AGENTS_SKILLS_DIR env var.
    agents_skills_dir="${AGENTS_SKILLS_DIR:-${HOME}/.agents/skills}"

    # Collect expected skill names from SKILL.md discovery
    deploy_skill_files=()
    for sd in skills .agents/skills .claude/skills .opencode/skills; do
        [[ -d "$sd" ]] || continue
        while IFS= read -r -d '' skill_file; do
            deploy_skill_files+=("$skill_file")
        done < <(find -P "$sd" -name "SKILL.md" -print0)
    done
    deploy_skill_names=()
    if [[ ${#deploy_skill_files[@]} -gt 0 ]]; then
        deploy_hub_fm="$VALIDATE_TMPDIR/deploy_hub_fm.json"
        if parse_skill_frontmatters "$deploy_hub_fm" "${deploy_skill_files[@]}"; then
            for ((d_idx = 0; d_idx < ${#deploy_skill_files[@]}; d_idx++)); do
                fm_name=$(jq -r ".[$d_idx].data.name // empty" "$deploy_hub_fm" 2>/dev/null) || fm_name=""
                if [[ -n "$fm_name" ]]; then
                    deploy_skill_names+=("$fm_name")
                else
                    echo "Warning: Could not extract skill name from ${deploy_skill_files[$d_idx]}" >&2
                    fm_err=$(jq -r ".[$d_idx].error // empty" "$deploy_hub_fm" 2>/dev/null) || fm_err=""
                    [[ -n "$fm_err" ]] && detail "  $fm_err"
                fi
            done
        else
            echo "Warning: js-yaml unavailable; skipping shared skills hub name extraction" >&2
        fi
    fi

    if [[ ${#deploy_skill_names[@]} -gt 0 ]]; then
        info "=== Checking deployment (~/.agents/skills/) ==="
        if [[ ! -d "$agents_skills_dir" ]]; then
            echo "Error: shared skills hub directory ${agents_skills_dir}/ not found; expected skills: ${deploy_skill_names[*]}" >&2
            errors=$((errors + 1))
        else
            for skill_name in "${deploy_skill_names[@]}"; do
                if [[ -d "$agents_skills_dir/$skill_name" ]]; then
                    info "  ✓ skill ${skill_name}: found"
                else
                    echo "Error: skill ${skill_name}: not found in ${agents_skills_dir}/" >&2
                    errors=$((errors + 1))
                fi
            done
        fi
    fi

fi  # CHECK_DEPLOY

# --- Extra validation hook ---
if [[ -f "scripts/validate-extra.sh" ]]; then
    info "=== Running extra validation ==="
    bash scripts/validate-extra.sh || errors=$((errors + 1))
fi

# --- Summary ---

# Write structured outputs for GitHub Actions
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    if [[ $errors -gt 0 ]]; then
        echo "result=fail" >> "$GITHUB_OUTPUT"
    else
        echo "result=pass" >> "$GITHUB_OUTPUT"
    fi
    echo "error-count=$errors" >> "$GITHUB_OUTPUT"
fi

if [[ $errors -gt 0 ]]; then
    echo "Error: Validation failed ($errors error(s); see above)" >&2
    exit 1
fi

info "=== All validations passed ==="
