# agent-validate

Cross-agent plugin/extension/skill validation. Works with Claude Code, Gemini CLI, Pi, Codex, and OpenCode.

## What it checks

**Tier 1 — Generic linting** (runs on any repo):

- JSON (`jsonlint-mod`)
- YAML (`yamllint`)
- Markdown (`markdownlint-cli`)
- Shell (`shellcheck`)
- Python (`ruff`)

**Tier 2 — Platform-specific** (auto-detected by file presence):

- `.claude-plugin/` → `claude plugin validate`, plugin.json field allowlist, marketplace.json structure (rejects `..` in source paths)
- `gemini-extension.json` → `gemini extensions validate`, name format, contextFileName resolution
- `package.json` with `.pi` key → path resolution, keyword check, TypeScript syntax
- `AGENTS.md` / `codex.md` → Codex/OpenCode detection

**Cross-platform** — metadata consistency across manifests (name, version, description), SKILL.md validation per the [Agent Skills specification](https://agentskills.io/docs/specification) (name format, description, frontmatter allowlist, discovery paths), duplicate skill detection, broken local link errors, and quality warnings (short/missing-trigger descriptions, empty/oversized body — promoted to errors with `--strict`).

**Tier 3 — Deployment verification** (opt-in via `--check-deploy`):

- Claude Code: plugin installed and enabled (`claude plugin list --json`)
- Gemini CLI: extension installed and active (`gemini extensions list -o json`)
- Shared skills hub: skill directories present in `~/.agents/skills/`

## Usage

### Script

```sh
./validate.sh [--skip CHECKS] [--strict] [--changed[=REF]] [--check-deploy] [--verbose] [--quiet] [--version] [-h|--help] [TARGET_DIR]
```

Skip individual checks with a comma-separated list:

```sh
./validate.sh --skip json,yaml,claude /path/to/plugin
```

Multiple `--skip` flags are concatenated:

```sh
./validate.sh --skip json,yaml --skip claude /path/to/plugin
```

Available skip values: `json`, `yaml`, `markdown`, `shell`, `python`, `claude`, `gemini`, `pi`, `codex`, `opencode`, `crosscheck`, `skills`, `skill-name-match`, `skill-links`.

The `VALIDATE_SKIP` environment variable works the same way and merges with `--skip`.

The `AGENTS_SKILLS_DIR` environment variable overrides the default skills hub
path (`~/.agents/skills/`) for Tier 3 deployment checks.

`--strict` treats SKILL.md quality warnings (short description, missing trigger language, empty body, body >500 lines) as errors. `--changed` scopes Tier 1 linters, `SKILL.md` validation, and Tier 2 Claude/Gemini manifest checks to files changed vs `HEAD` plus untracked files (use `--changed=origin/main` to diff against another Git ref; `crosscheck`, `pi`, and `scripts/validate-extra.sh` still run, and duplicate skill-name detection is skipped). In GitHub Actions, pass a base ref (e.g. `changed: origin/main`) with `fetch-depth: 0` on `actions/checkout` — `changed: true` diffs uncommitted changes against `HEAD`, which is empty on a clean checkout. `--verbose` shows additional detail like system tool versions. `--quiet` suppresses section headers and informational output (only errors and summary). `--check-deploy` runs Tier 3 deployment verification (off by default). `--version` prints the version number and exits.

### GitHub Action

```yaml
- uses: sheurich/agent-validate@v1
  with:
    path: "."           # default: repo root
    skip: ""            # default: none
    strict: false       # default: false (promote SKILL.md quality warnings to errors)
    changed: ""         # default: "" (in CI use a ref like 'origin/main' with fetch-depth: 0)
    check-deploy: false # default: false (Tier 3)
```

All tool versions are pinnable via inputs (`jsonlint-version`, `yamllint-version`, `markdownlint-version`, `ruff-version`, `claude-code-version`, `gemini-cli-version`).

The action exposes two outputs: `result` (`pass` or `fail`) and `error-count` (integer). Use them in downstream steps:

```yaml
- uses: sheurich/agent-validate@v1
  id: validate
  with:
    path: "."
- run: echo "Errors found: ${{ steps.validate.outputs.error-count }}"
  if: steps.validate.outputs.result == 'fail'
```

### Extra validation hook

If `scripts/validate-extra.sh` exists in the target directory, it runs after
all built-in checks. A nonzero exit code fails the overall validation.

The hook runs via `bash scripts/validate-extra.sh` in the target directory.
It inherits the environment but receives no arguments. Use it for
project-specific checks that don't belong in the shared validator.

## Configuration

Linter configs are auto-discovered from the target repo. If none exist, bundled defaults from `defaults/` are used:

- `.yamllint.yml` / `.yamllint.yaml` / `.yamllint`
- `.markdownlint.json` / `.markdownlint.jsonc` / `.markdownlint.yml` / `.markdownlint.yaml`

## Design

- **Zero-config**: runs with no setup against any agent plugin/extension/skill repo
- **Auto-detect**: platforms detected by file presence, not flags
- **Auditable**: all tool versions pinned and overridable; GitHub Actions use full SHA pins
- **System-first**: prefers system-installed `markdownlint`, `yamllint`, and `ruff` before falling back to `npx`/`uvx`

## Supply chain

All npm packages are invoked via `npx --yes` with pinned versions. GitHub
Actions in `action.yml` and CI workflows use full SHA pins. Tool versions
default to audited values and are overridable via environment variables or
action inputs.

The `validate-extra.sh` hook executes arbitrary shell code from the target
repo. Treat it the same as any other script in a repository you've chosen
to validate — review it before running against untrusted repos.

## Automated updates

The `auto-update` workflow runs weekly (Monday 10 AM UTC) and can be
triggered manually via `workflow_dispatch`. It runs `update-versions.sh`,
which:

1. Checks npm for new CLI versions (`claude-code`, `gemini-cli`, `skills-ref`)
2. Fetches upstream specs from `pi-mono`, `gemini-cli`, `agentskills`, and `code.claude.com`
3. Extracts the Gemini extension field allowlist from the upstream TypeScript interface
4. Runs the test suite if changes are found
5. Opens or updates a PR on the `auto-update/weekly` branch

Run `./update-versions.sh --dry-run` locally to preview what would change.

## Troubleshooting

**`npx` fails with network errors**
Check connectivity. Tier 2 checks (`claude`, `gemini`) download large
packages on first run. Use `--skip claude,gemini` to run structural checks
offline.

**`jq` or `npx` not found**
validate.sh requires `jq` and `npx` (Node.js). Install them:

```sh
# macOS
brew install jq node

# Ubuntu/Debian
sudo apt-get install jq nodejs npm
```

**SKILL.md name mismatch on promoted skills**
Skills whose grandparent directory is `skills`, `tools`, or `howto` get a
warning instead of an error. Use `--skip skill-name-match` to suppress the
name-folder check entirely.

**shellcheck / ruff not found**
Shell and Python linting require `shellcheck` and `ruff` respectively. If
neither the system binary nor `uvx` is available, the check fails.

## Spec conformance

Vendored platform specs live in `skills/spec-conformance/`. The SKILL.md there documents what validate.sh checks against each upstream spec, tracks drift, and tells agents how to verify changes. See that file when modifying validation logic.
