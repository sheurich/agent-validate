# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/),
and this project adheres to [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.7.0] - 2026-12-03

### Added

- `--strict` flag (and `strict` action input) to treat SKILL.md quality
  warnings (short description, missing trigger language, empty body,
  body >500 lines) as errors
- `--changed[=REF]` flag (and `changed` action input) to scope Tier 1
  linters, `SKILL.md` validation, and Tier 2 Claude/Gemini manifest
  checks to files changed against `REF` (default: `HEAD`) plus untracked
  files (`crosscheck`, `pi`, and `validate-extra.sh` still run;
  duplicate skill-name detection is skipped)
- `--skip skill-links` option to opt out of `SKILL.md` broken local link
  errors without skipping all `SKILL.md` validation
- System-first `markdownlint` resolution: prefers native `markdownlint`
  on `PATH` before falling back to `npx markdownlint-cli` (matching
  `yamllint` and `ruff`)

### Changed

- **Breaking:** Broken relative links in `SKILL.md` bodies now emit
  `Error` and fail validation by default (previously `Warning`, exit 0)
- Tier 1 linters (`json`, `yaml`, `markdown`, `shell`, `python`) now run
  in parallel with deterministic per-section output ordering
- `SKILL.md` frontmatter parsing now parses all skills in a single
  `node`/`js-yaml` invocation instead of spawning `npx js-yaml` once per
  file; `jsonlint-mod` resolves once and runs in parallel via `xargs -P`;
  `codex`/`opencode` skip redundant `AGENTS.md` re-linting when global
  markdown already ran

### Fixed

- Trigger-language detection regex now recognizes `Triggers on:`,
  `Triggers:`, `Trigger phrases:`, `Use whenever`, `Use to`,
  `Use before/after`, and `When asked/working/...`
- `SKILL.md` broken-link checker now strips fenced code blocks
  (```` ``` ```` / `~~~`) and optional markdown link titles before
  validating local paths, preventing false positives on code examples

## [1.6.1] - 2026-03-31

### Fixed

- TypeScript syntax checking: use `npx --yes -p "typescript@VERSION" tsc`
  instead of `npx --yes "typescript@VERSION" tsc`. The TypeScript package
  exports two binaries (tsc, tsserver), so npx cannot determine which to
  run without the `-p` flag to separate the package specifier from the
  command.

## [1.6.0] - 2026-03-16

### Added

- `update-versions.sh` script: checks npm for CLI updates, fetches
  upstream specs, extracts Gemini field allowlist from TS interface,
  and applies updates in-place. Idempotent (exit 0=changes, 1=current,
  2=error). Supports `--dry-run` and `--help`.
- `.github/workflows/auto-update.yml`: scheduled weekly (Monday 10 AM
  UTC) workflow that runs tests and opens/updates a PR on the
  `auto-update/weekly` branch
- `migratedTo` added to the Gemini extension field allowlist (new
  upstream field for repository migration)
- `gemini-migrated-to` test fixture (120 tests total)

### Changed

- Bumped `@anthropic-ai/claude-code` from 2.1.69 to 2.1.76
- Bumped `@google/gemini-cli` from 0.32.1 to 0.33.1
- Re-vendored upstream specs for pi-mono, gemini-cli, agentskills,
  and Claude plugin-marketplaces docs
- SKILL.md updated: removed resolved `plan` drift note, added
  `migratedTo` field documentation, updated "Last verified" dates
- `self-validate.yml` updated to include `auto-update.yml` in yamllint
  targets

## [1.5.0] - 2026-03-16

### Changed

- SKILL.md frontmatter parsing now uses `js-yaml` + `jq` instead of `awk`
  for field extraction, correctly handling YAML multi-line scalars (`>`
  folded and `|` literal) that previously caused false "description too
  short" warnings
- Frontmatter is converted to JSON once per file (`npx js-yaml`), then
  all field access and key enumeration use `jq` — no new binary
  dependencies; uses the same npm supply chain as every other tool
- `JS_YAML_VERSION` added to pinned tool versions (default: 4.1.0)

### Fixed

- Broken link checker no longer false-positives on inline code spans
  containing link-like syntax (e.g. `` `](path)` ``)
- Malformed YAML frontmatter in SKILL.md now reports a per-file error
  and continues instead of aborting the validator under `set -euo pipefail`
- Marketplace test fixture `example-skill` description now includes
  trigger language, eliminating a quality warning on self-validation
- 4 new test fixtures: `skill-multiline-folded`, `skill-multiline-literal`,
  `skill-link-in-code`, `skill-malformed-yaml` (119 total)

## [1.4.0] - 2026-03-16

### Added

- SKILL.md quality warnings (all non-blocking):
  - Description too short (<20 chars)
  - Description missing trigger language ("use when", "use for", etc.)
  - Empty body after frontmatter
  - Body exceeds 500 lines
  - Broken local link targets in body
- 5 new test fixtures and assertions (113 total)

## [1.3.1] - 2026-03-16

### Fixed

- Pi negation globs (e.g. `!prompts/README.md`) no longer cause false
  path-resolution errors; values starting with `!` are skipped (#8)

### Changed

- Bump `actions/setup-node` from 6.2.0 → 6.3.0 (#6)
- 1 new test fixture (109 total)

## [1.3.0] - 2026-03-05

### Added

- Bump `CLAUDE_CODE_VERSION` from 2.1.22 → 2.1.69
- Bump `GEMINI_CLI_VERSION` from 0.26.0 → 0.32.1
- Re-vendored all 6 reference specs against latest upstream commits
- Vendored Pi `docs/skills.md` as `references/pi-skills.md` with spec-freshness entry
- `disable-model-invocation` SKILL.md frontmatter field accepted with portability
  warning (Pi 0.56.0 extension)
- Gemini extension sub-component validation: `hooks/hooks.json` (JSON syntax),
  `commands/*.toml` and `policies/*.toml` (TOML via taplo), `agents/*.md` (YAML
  frontmatter). Bundled under existing `crosscheck` skip.
- Gemini skills deployment check: `gemini skills list` in Tier 3 (0.32.1
  first-class skill management)
- Documented Gemini `plan` field drift (main-branch vs. 0.32.1 stable) and
  `description` gap (docs vs. TS interface) in spec-conformance SKILL.md
- Pi `video`/`image` URL fields no longer cause false path-resolution errors
- 10 new tests (108 total)

### Fixed

- Pi URL bypass is now key-aware: only `video` and `image` fields skip URL
  values; a URL in `pi.extensions` or `pi.skills` is correctly rejected
- Gemini skills deploy check uses word-boundary matching instead of substring
  (`grep -qF`), preventing `foo` from falsely matching `foo-bar`
- Gemini agent frontmatter check verifies both opening and closing `---`
  delimiters, catching files with unclosed frontmatter
- CLI versions in `cli-regression.yml` updated to match validate.sh pins

### Changed

- spec-freshness.yml SHA pins updated to latest upstream commits
- spec-conformance/SKILL.md: updated all "Last verified" dates, added Known Drift
  section, expanded Previously Fixed Drift, documented Pi Skills and Gemini
  sub-components

## [1.2.0] - 2026-03-04

### Added

- `--check-deploy` flag for opt-in Tier 3 deployment verification
- Claude Code probe: verifies marketplace registration and plugin install/enabled
  state via `claude plugin list --json` and `claude plugin marketplace list --json`
- Gemini CLI probe: verifies extension install/active state via
  `gemini extensions list -o json`
- Shared skills hub probe: verifies `~/.agents/skills/` directories match repo
  SKILL.md names (overridable via `AGENTS_SKILLS_DIR`)
- `check-deploy` input for GitHub Action (`action.yml`)
- 9 new tests (98 total)

### Fixed

- CLI probe errors (auth failures, config issues) now report the underlying error
  instead of silently treating failures as empty results
- Malformed `.plugins` in marketplace.json now reports a parse error instead of
  silently skipping sub-plugin verification
- Missing skills hub directory now errors when skills are expected (instead of
  silently passing)
- `action.yml` run step uses args array instead of unquoted variable expansion

## [1.1.0] - 2026-03-04

### Added

- `SECURITY.md` with vulnerability reporting and trust model documentation
- Test harness `--filter` pattern argument for running a subset of tests
- Pinned shellcheck v0.11.0 in CI via `ludeeus/action-shellcheck` (SHA-pinned)
- `argument-hint` frontmatter field accepted with portability warning (Pi extension)

### Fixed

- `action.yml`: use `env:` for all user-controlled inputs (prevents shell injection)
- `--skip` without a value or with a path-like value now errors instead of silently
  consuming the next argument
- JSON and YAML linters now exclude `.venv/` and `site-packages/` (consistent with
  shell and Python linters)
- TypeScript checker shows diagnostics instead of suppressing stderr with `2>/dev/null`
- TypeScript pinned to `5.8.3` instead of `@latest` for reproducible results
- shellcheck availability checked before use; missing shellcheck produces a clear
  warning instead of a confusing xargs error
- Sub-plugin JSON files validated with `jq empty` before field extraction; malformed
  sub-plugin JSON now reports an error instead of aborting the script
- `SCRIPT_DIR` with spaces no longer breaks config resolution (array-based config
  args replace word-splitting functions)

### Changed

- Codex/OpenCode sections say "Detecting" instead of "Validating" (no validation
  is performed; the old banner was misleading)
- CHANGELOG: folded `[Unreleased]` content into `[1.0.0]` versioned heading

## [1.0.0] - 2026-02-26

### Added

- `--help` / `-h` flag with usage and available skip values
- Dependency checks at startup (jq, npx required; exit 2 if missing)
- SKILL.md validation aligned with [Agent Skills specification](https://agentskills.io/docs/specification):
  name format (max 64 chars, lowercase alnum + hyphens, no leading/trailing/consecutive hyphens),
  description non-empty and max 1024 chars, compatibility max 500 chars, frontmatter field allowlist
- `user-invocable` frontmatter field accepted with portability warning
- `skill-name-match` skip value for consumers with promoted skills
- Additional skill discovery paths: `.agents/skills/`, `.claude/skills/`, `.opencode/skills/`
- Vendored canonical Agent Skills specification (`agentskills-specification.mdx`)
- `--verbose` and `--quiet` flags
- macOS CI matrix row
- ruff installed via pip in action.yml (no uvx dependency)
- `result` and `error-count` action outputs
- `CONTRIBUTING.md`
- `--version` flag
- broken-shell and broken-python test fixtures
- Tests for unknown flags, `--skip=value` form, multiple positional args, dependency checks
- Reject `..` in marketplace source paths
- Action outputs (`result`, `error-count`) written directly via `GITHUB_OUTPUT` in validate.sh
- Failing-fixture CI job verifies action outputs on validation failure

### Fixed

- `find -P` used on all find invocations to avoid symlink loops
- `--skip a --skip b` now concatenates instead of overwriting first value
- Action output parsing no longer relies on scraping stderr (moved to validate.sh)
- Malformed JSON in crosscheck increments errors instead of crashing
- Pi path regex no longer matches non-path strings (e.g. metadata values)
- Multiple positional directory arguments rejected with error

## [v1] - 2026-02-26

Initial release. 38 tests passing.

- Tier 1 linting: JSON, YAML, Markdown, Shell, Python
- Tier 2 platform validation: Claude Code, Gemini CLI, Pi, Codex, OpenCode
- Cross-platform metadata consistency checks
- SKILL.md frontmatter validation and duplicate detection
- marketplace.json structure and cross-checks
- Gemini contextFileName resolution (string and array)
- Pi path resolution and keyword check
- Extra validation hook (`scripts/validate-extra.sh`)
- GitHub composite action with pinned tool versions
