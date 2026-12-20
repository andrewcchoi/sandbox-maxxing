# Changelog

All notable changes to this project will be documented in this file.

> **Note:** For versions prior to v4.0.0, see [CHANGELOG-ARCHIVE.md](docs/archive/CHANGELOG-ARCHIVE.md).
> For migration guides between major versions, see [MIGRATION.md](docs/MIGRATION.md).

## [Unreleased]

## [4.13.13] - 2026-12-20

### Security
- **Strict firewall: SSH only to git hosts, and no `gist.github.com` (#379)**: `init-firewall.sh` accepted outbound port 22 to *any* host, so code in the container could send data anywhere over SSH, bypassing the domain allowlist. `gist.github.com` was also allowlisted, a one-command paste-out channel.
  - Port 22 now goes only to a new `git-ssh-hosts` ipset: GitHub's published `git` ranges plus the resolved IPs of `GIT_SSH_HOSTS` (default `github.com`, `gitlab.com`, `bitbucket.org`). All other port-22 traffic is rejected before the allowlist rule, which accepts any port, so SSH to other allowlisted domains (PyPI, npm, ...) is blocked too. Add self-hosted git servers to `GIT_SSH_HOSTS`.
  - Removed `gist.github.com` from the template and `data/allowable-domains.json`. Add it under `project_specific` if you need it.
  - **Existing projects with the strict firewall**: copy the new `skills/_shared/templates/init-firewall.sh` over `.devcontainer/init-firewall.sh` (keep your `project_specific` domains) and rebuild, or regenerate `.devcontainer/`.
  - New `tests/unit/test_firewall_ssh_egress.bats` runs the real script against stubbed `iptables`/`ipset`/`dig`/`curl` and checks the resulting rule order and ipset contents.
- **docker-safety-hook: a command substitution hid every later `docker run` option (#398)**: the command was split at `$(`, backticks and parentheses, so in `docker run --user $(id -u) -v /:/host img` the `-v /:/host` landed in a piece with no `docker` and was never checked. `--privileged`, root mounts and the docker socket passed without a prompt after `$(...)`, backticks or `"$(date)"`.
  - A new POSIX awk tokenizer reads each docker command as a whole. A `$(...)`, backtick span, `<(...)` or `${...}` with an operator becomes an opaque placeholder, and its contents are still checked as their own commands, so `$(docker rm x)` keeps prompting. Quoted strings stay one argument, and the code inside them (`sh -c "..."`) is still checked.
  - These now prompt too, where the old hook missed them: an unresolvable expansion used as an option name (`docker run --$X img`); unresolvable `--network`/`--pid`/`--cap-add`/`--security-opt`/`--device` values; brace expansion in options (`--{privileged,rm}`); redirections in the option area (`docker run 2>/dev/null --privileged`); `$X run ...` where `$X` is or may be docker; `--use-api-socket`; `docker.exe`; relative sources under `sudo -i`, `sudo -D`, `find -execdir`, `docker compose run`, and in code handed to `ssh`, `su` or `docker exec`.
  - An unresolvable expansion where the image, container, service, subcommand or command name goes (`docker exec $c ls`, `docker run --rm "$IMAGE"`, `echo "docker exit=$?"`) doesn't prompt by itself. It may be empty or an option, so the options after it are still read, and it asks only on evidence: a dangerous option or unresolvable mount after it (`docker run $IMG -v /:/h img`, `docker $(echo run) --privileged img`), a variable last assigned a literal option (`F="-v /:/h"; docker run $F img`), or substitution text that names a dangerous option (`docker run $(echo --privileged) img`). Accepted limit: `docker run $FLAGS img` with an unknown `$FLAGS` passes, as before.

### Fixed
- **docker-safety-hook asked about ordinary mounts after `cd` or `VAR=` (#398)**: any earlier `cd`, `export` or `VAR=...` made every relative or variable mount source "unresolvable", and the prompt said "Privileged container or dangerous flag detected". In bypass-permissions mode one unattended session waited over 7 hours on such a prompt.
  - Literal values are now followed in order: `NAME=value` and `export NAME=value` (case sensitive, `$A` of a known `A` expands), and `cd /absolute/path`. A `cd` that may fail keeps the old directory as a candidate, and every candidate is checked, including symlink-resolved paths. So `cd /home/user/project; docker run -v ./src:/src img` and `S=/tmp/scratch; docker run -v $S/a.py:/a.py img` pass, while `S=/; docker run -v $S:/h img` still asks.
  - It keeps asking when a value isn't certain: values from `$(...)`, backticks or `read`; assignments or `cd` in loops, conditionals, functions, subshells, pipelines, the background or after `&&`/`||`; relative or failed `cd`, `cd -`, `pushd`; `eval`, `source`, `IFS`, arithmetic, `${S:=x}`; globs and braces; prefix assignments (`S=/ docker ...`); and variables the shell changes itself (`RANDOM`, `_`).
  - A mount the hook asks about only because its source can't be resolved gets its own message, which names the source as written: ``Can't tell which host path `$S/a.py` mounts. Use a literal absolute path to avoid this prompt.`` A truly dangerous flag or path keeps the "Privileged" message, which wins when both apply.
  - Comments are skipped, so an apostrophe in `# don't` no longer swallows the rest of the line, and heredoc bodies fed to a shell are read as nested code, not as statements of the current shell.
  - New tests in `tests/unit/hooks/docker-safety-hook.bats`: the issue's table, the keep-asking cases, every gap found while attacking the change, and real-world commands with an expansion as image, container, subcommand or command name that must not prompt.
- **Setup wrote to the parent folder instead of the project (default layout)**: generated projects mount `..:/workspace`, so the project is at `/workspace/<name>`. Nothing set `WORKSPACE_DIR`, so `setup-claude-credentials.sh` and `fix-worktree-paths.sh` fell back to `/workspace`, the *parent* folder. As a result:
  - The worktree path fix never ran.
  - `devcontainer-ssh.pub` landed in the parent's `.devcontainer/`.
  - Step 11 couldn't find `sync-knowledge.sh`.
  - The SSH-key `.gitignore` entry went into the parent folder.
  - Portless projects (project at `/workspace`) were unaffected.
  - Both scripts now default `WORKSPACE_DIR` to the project root, derived from their own location in `<project>/.devcontainer/`. An explicit `WORKSPACE_DIR` still wins, and `setup-claude-credentials.sh` exports it so the two agree.
  - `fix-worktree-paths.sh` looked for the main repo *inside* the project (`$WORKSPACE_DIR/<repo>`) but wrote `gitdir: ../<repo>/...`. It now checks the same sibling path it writes, so the Windows-worktree fix (#314) works in the standard sibling layout. Its tests had encoded the nested layout and were corrected.
  - **Existing projects**: copy both scripts from `skills/_shared/templates/` into `.devcontainer/` and rebuild. Check the parent folder for a stray `.gitignore` or `.devcontainer/devcontainer-ssh.pub` written by earlier setups.
  - New `tests/unit/test_workspace_dir_default.bats` and three new `fix-worktree-paths.bats` cases.
- **MCP template and docs didn't match how Claude Code loads MCP servers (#386)**: `docs/features/MCP.md` told users to edit `.devcontainer/mcp.json`, which nothing reads, and the template used VS Code's `servers` key instead of Claude Code's `mcpServers`. Servers configured as documented never loaded.
  - MCP stays opt-in: nothing is installed. `MCP.md` now shows `.mcp.json` at the project root (or `claude mcp add --scope project`), credentials as `${VAR}` forwarded through `remoteEnv`, and firewall/proxy notes.
  - `skills/_shared/templates/mcp.json` is now a valid `.mcp.json` starter (`filesystem` scoped to the project root, `memory`).
  - `data/mcp-servers.json` lists only maintained servers in `.mcp.json` format: `filesystem`, `memory`, `fetch` (`uvx mcp-server-fetch`), `github` (GitHub's hosted server), `brave-search` (`@brave/brave-search-mcp-server`), `playwright` (`@playwright/mcp`). Removed `@modelcontextprotocol/server-{sqlite,fetch}` (never on npm), `server-{postgres,github,puppeteer}` (archived), `server-{brave-search,slack,gdrive}` (deprecated) and `mcp/docker`.
  - Setup step 6 no longer copies the host's `~/.claude/.mcp.json` and `~/.claude/mcp/`, which Claude Code doesn't read (user-scope servers live in `.claude.json`). It now checks the project's `.mcp.json`: it reports the server count and warns on invalid JSON, a missing `mcpServers` key (pointing out VS Code's `servers` key) and a leftover `.devcontainer/mcp.json`. The empty `~/.claude/mcp/` directory is no longer created.
  - **Existing projects**: if you added servers to `.devcontainer/mcp.json`, move them to `.mcp.json` at the project root and rename `servers` to `mcpServers`.
  - New `tests/unit/test_mcp_config.bats` checks the format, keeps the `MCP.md` starter in sync with the template, and rejects the dead packages.
- **SessionEnd hook touched every sandbox on the host (#369)**: `session-end-hook.sh` re-ran the full `sync-knowledge.sh` scan, copying every `claude`/`agent` volume into `~/.claude`. On hosts running several sandboxes, one session's exit could overwrite another's in-flight state. It also never flushed anything, and its inner `timeout 30` exceeded the 15 s harness timeout, so a slow scan was killed mid-copy.
  - SessionEnd now acts on the current session only. By default it writes a clean-shutdown manifest to `${CLAUDE_CONFIG_DIR:-~/.claude}/state/session-end/<session_id>.json` (session id, UTC end time, reason, hook version) and runs `sync`. Inside a sandboxxer container that directory is the Claude data volume. No Docker needed.
  - If Claude runs on the host against one sandbox volume, set `SANDBOXXER_SESSION_VOLUME=<volume>`: the hook writes the manifest into that volume, syncs, and copies only that volume to `~/.claude`.
  - A session with no manifest ended dirty (crash, kill, timeout), so a later SessionStart can tell the two apart.
  - The host-wide recovery scan stays on SessionStart. `sync-knowledge.sh` gains `SANDBOXXER_SYNC_VOLUMES` to sync a named list instead of scanning.
  - Each step now has its own `timeout`, and the budgets (2 + 4 + 8 s) fit inside the 15 s harness timeout.
  - New `tests/unit/hooks/session-end-hook.bats`, including a check that session A's SessionEnd never reads or copies concurrent session B's volume.
- **"setlocale: LC_ALL: cannot change locale" in every shell (#364)**: hosts that set `LC_ALL=en_US.UTF-8` (common on WSL2) forward it into the container, but `node:20-bookworm-slim` ships no locales, so every bash/zsh start printed the warning. `base.dockerfile` and this repo's `.devcontainer/Dockerfile` now install `locales`, generate `en_US.UTF-8`, and set `LANG`/`LC_ALL`. Existing projects: rebuild after copying the new Dockerfile lines in, or regenerate `.devcontainer/`. Test in `tests/unit/validation/template-validation.bats`.
- **One source for `sync-knowledge.sh` (#368)**: `.devcontainer/sync-knowledge.sh` and `skills/_shared/templates/sync-knowledge.sh` had drifted from the hardened `hooks/sync-knowledge.sh`. The template copies lacked the `HOME` guard, volume-name validation, pinned `alpine:3.19`, `--user` isolation, `0700` dirs, a correct synced-count and per-volume error handling.
  - Deleted both template copies. `yolo-docker-maxxing` and `quickstart` now copy `hooks/sync-knowledge.sh` into the project's `.devcontainer/` at scaffold time, so projects always get the hook's exact bytes.
  - This also fixes setup step 11 ("Install Knowledge Sync Script"). Neither scaffolder copied the script before, so step 11 always printed "template not found" and never installed anything. It now installs the hardened script to the host's `~/.claude/scripts/` (only if none is there yet).
  - This repo's own dev container installs `hooks/sync-knowledge.sh` directly.
  - New `tests/unit/test_sync_knowledge_single_source.bats` (no Docker needed): fails if a second `sync-knowledge.sh` is added, and checks that yolo (both modes) scaffolds the hook's exact bytes as an executable file.
- **Test runner skipped most of the suite (#380)**: `npm run test:all` ran `bats tests/`, which only picks up `*.bats` files in that one directory. The 16 test files named `*.test.sh` (316 of 337 tests, including all 128 docker-safety-hook tests) never ran, locally or in CI, and `test:all` reported `1..0` and passed.
  - Renamed `tests/**/*.test.sh` → `*.bats`. All npm test scripts and both CI jobs now use `bats -r`.
  - New guard, `tests/unit/test_runner_coverage.bats`: fails if a file defines `@test` but isn't `.bats`, if npm or CI calls bats without `-r`, or if `bats -r --count tests/` is lower than the number of `@test` cases.
  - Fixed the 34 tests that had drifted while not running. None were product bugs:
    - Frontmatter extraction (`sed -n '/^---$/,/^---$/p'`) also read later `---` horizontal rules as YAML. New `extract_frontmatter` helper reads only the first block. yq-based tests skip (instead of failing) when yq is missing.
    - devcontainer JSONC checks stripped `//` with sed, cutting `https://` URLs, and didn't fill `{{PLACEHOLDERS}}`. New `render_jsonc_template` helper does both properly.
    - Data-file tests updated to the categorized layout, and now check content (hostnames, region codes, MCP server commands, extension IDs).
    - Partials are fragments appended to `base.dockerfile`: the test now requires *no* `FROM`, and checks every `COPY --from=` names a stage defined in `base.dockerfile`.
    - Placeholder check runs the real `scripts/yolo-docker-maxxing.sh` in both modes instead of grepping the command markdown.
    - TODO-marker check no longer matches the "TODO Highlight" extension name.
    - `((x++))` under `set -e` (fails when x is 0) → `x=$((x + 1))`.
    - Removed obsolete tests: `DIAGRAM_STATUS.md` was deleted on purpose in 924e04b, and a `wget` test that fetched `http://test.txt` over the network.
    - sudo-check tests: updated to the popup flow (never calls `sudo -v`, so it can't hang); mock `sudo` so they don't depend on the machine (GitHub runners have passwordless sudo, which skipped past the paths under test); removed a test for a non-interactive warning that no longer exists.
  - `scripts/*.sh` are now executable in git (`./scripts/doc-health-check.sh` failed with Permission denied).
  - This repo's dev container now has `bats`, `file`, and `yq` (copied from `mikefarah/yq:4.44.3`), so the full suite runs inside it.

## [4.13.12] - 2026-11-10

### Fixed
- **Azure CLI partial: builds failed at Bicep, and Bicep/extensions were root-only (#383)**: Bicep v0.49.2 is a .NET app and aborted with "Couldn't find a valid ICU package", failing every `yolo-docker-maxxing` build (and quickstart with Azure). Bicep and the `containerapp` extension were also installed under `/root/.azure`, so the `node` user saw "Bicep CLI not found" and no extension.
  - Installs `libicu72` before Bicep.
  - Moves the Bicep binary to `/usr/local/bin/bicep` and sets `AZURE_BICEP_USE_BINARY_FROM_PATH=true` after the install (set earlier, `az bicep install` refuses to run).
  - Installs extensions into `AZURE_EXTENSION_DIR=/opt/az/cliextensions`, owned by `node`, so `node` can use and add extensions.
  - Tests in `tests/unit/test_enhanced_partials.bats`.
- **Container user now matches the host user outside VS Code (#377)**: generated containers always used UID/GID 1000. Compose templates read `CONTAINER_UID`/`CONTAINER_GID`, but nothing set them, and the image's `node` user was always `1000:1000`. On hosts where your UID isn't 1000 (macOS `501:20`, many enterprise Linux hosts), plain `docker compose up` wrote files with the wrong owner and git reported "dubious ownership". Setting the variables by hand made it worse: the process ran as a UID with no passwd entry ("I have no name!", broken `HOME`).
  - `base.dockerfile` takes `USER_UID`/`USER_GID` build args (default `1000`) and remaps the existing `node` user to them before any `chown`. If the GID already exists in the image (macOS GID 20 is Debian's `dialout`), `node` uses that group. UID/GID `0`, a UID owned by another account, or a non-numeric value fails the build with a message saying to set `1000`.
  - The four compose templates that build the image pass `USER_UID=${CONTAINER_UID:-1000}` / `USER_GID=${CONTAINER_GID:-1000}`, so the image and the `user:` line always agree. `docker-compose.prebuilt.yml` can't build, so prebuilt mode is unchanged (#378).
  - `quickstart` and `yolo-docker-maxxing` write the host's `id -u`/`id -g` to `.env` with a new `write_host_ids` helper. Existing values are kept (new `set_env_if_missing` helper). Git Bash/MSYS/Cygwin and root keep the defaults.
  - `chown -R node:node` in `base.dockerfile` and the language partials is now `chown -R node:`, so files get `node`'s actual primary group after a remap.
  - No change on hosts where your UID is 1000. **Existing projects:** add `CONTAINER_UID`/`CONTAINER_GID` to `.env` and the two build args to `docker-compose.yml` (or regenerate), then rebuild. See `docs/features/troubleshooting/permissions.md`.
  - Tests: `tests/unit/test_user_remap.bats` (template wiring and `.env` helpers) and `tests/integration/test_user_remap_build.bats`, which builds the remap step for `1000:1000`, `1234:1234`, `501:20`, `0`, `33` (`www-data`) and a non-numeric value (skipped without Docker).

## [4.13.11] - 2026-11-09

### Fixed
- **docker-safety-hook never ran on fresh installs (#365)**: `hooks/docker-safety-hook.sh` was stored without the execute bit, and `run-hook.cmd` executed hook scripts directly. Each `PreToolUse:Bash` call failed with `Permission denied` as a non-blocking error, so the docker safety checks were silently skipped.
  - `run-hook.cmd` now runs hook scripts with `bash`, so a missing execute bit can no longer disable a hook.
  - `docker-safety-hook.sh` and `langsmith-hook.sh` are marked executable in git.
  - New tests: the wrapper runs a script without `+x`, and every script referenced in `hooks.json` exists and is `100755` in git.

## [4.13.10] - 2026-11-08

### Added
- **Hooks**: `sync-knowledge` SessionStart hook now also mirrors `projects/` (session transcripts) from Docker volumes onto the host, alongside the existing `plans/`, `state/`, and `projects.json` syncs.
  - Uses `cp -au` (BusyBox archive + update-only) so subsequent runs only copy new/changed transcripts and original timestamps are preserved. The first pass over a large volume can take a while; later runs are incremental.
  - `~/.claude/projects` is reset to `0700` after each copy, because `cp -a` would otherwise apply the container directory's mode (typically `755`) to it.
  - Extends the skip-gate: a volume is now considered claude-like if it contains any of `plans/`, `state/`, or `projects/`. Volumes missing all three still print `- Skipping (no plans/, state/, or projects/ directory)`.
  - Enables host-scoped analytics (like the `/insights` slash command) to see the full history of DevContainer work, not just native host sessions.
  - Applied consistently to the active hook (`hooks/sync-knowledge.sh`) and the two template variants (`.devcontainer/sync-knowledge.sh`, `skills/_shared/templates/sync-knowledge.sh`) that ship into new devcontainer projects.
  - Adds `tests/unit/hooks/sync-knowledge.test.sh` covering the skip-gate, transcript copy, incremental update, and `0700` permissions.
  - Complements the forward-looking bind-mount approach discussed in issue #366 — sync-knowledge is the retroactive fix for pre-existing and legacy Docker volumes.

### Fixed
- **docker-safety-hook false positives**: `docker run --rm ...` prompted as "Destructive Docker command" because `\brm\b` matched the `rm` in `--rm`. Any compound command with `rm`/`kill`/`stop` anywhere after the word docker (`docker logs x | tail; rm -f out`, `docker run --stop-timeout 30`, `docker run --restart ...`) prompted too. A long evaluation run hit ~40 spurious prompts, and hook asks are not skipped by `bypassPermissions`.
  - Matching is now token-based: split into simple commands, strip quotes, skip docker global options and management groups, and classify only the actual subcommand.
  - `-v $DIR/:/out` no longer counts as a host-root mount.
- **docker-safety-hook: fewer prompts on data, and fast again**
  - Heredoc bodies are treated as data and skipped, so writing a file or a Python script that mentions `docker rm` no longer prompts. A heredoc that feeds a shell (`bash <<EOF`, `cat <<EOF | sh`, `ssh host <<EOF`) is still checked, and so is any `$(...)` or backtick line inside an unquoted heredoc.
  - The quoted code passed to a non-shell interpreter (`python -c "..."`, `node -e`, `perl -e`, `ruby -e`, `php -r`) is skipped. `sh -c "..."` and `bash -c` strings are still checked.
  - `run`/`create`/`exec` flags are read only up to the image, container or service name. `docker exec app pytest -v` and `docker run --rm img ls -lv` no longer count `-v` as a volume mount.
  - Names are lowercased once per command instead of once per word. A 400-line heredoc that mentions docker took ~18 s to check; it now takes ~20 ms.
  - Replaying the Bash commands from two real sessions: prompts went from 35 (v4.13.0) to 15 of 114 docker-related commands, and total hook time dropped from ~57 s (earlier in this PR) to ~3 s.

### Security
- **docker-safety-hook gaps closed**: these now prompt, where the old regex missed them: `docker --context foo rm x`, `docker -H unix:///x kill y`, `--mount type=bind,src=/,...`, `-v '/:/host'`, space-separated `--network host` / `--pid host` / `--cap-add SYS_ADMIN`, `docker-compose down`, `xargs docker rm`, `sh -c 'docker rm x'`.
- **docker-safety-hook hardening** (from review): these are caught as well.
  - attached and bundled `-v` values (`-v/:/h`, `-itv /:/h`)
  - mount sources that aren't written in canonical form (`//`, `/x/..`, `source=/.`)
  - `--privileged=<anything but false/0>`
  - the `remove` alias (`docker image remove`)
  - backslash-newline continuations, backslash escapes, and quoted binary names (`d\\ocker`, `d"o"cker`)
- **docker-safety-hook, second hardening round** (from review):
  - short-flag bundles are parsed getopt-style (`-itv/:/h`)
  - bind sources are checked in both written and symlink-resolved form
  - root aliases (`/proc/<pid>/root`) and system dirs (`/etc`, `/root`, `/proc`, `/sys`, `/dev`, `/boot`, `/run`, `/var/run`, the `/home` parent) now prompt
  - path values keep their case (only names are lowercased)
  - no bash-4-only syntax, so it still runs on macOS bash 3.2
- **docker-safety-hook, third hardening round** (from review):
  - mount sources expand `~`, `$HOME` and `$PWD`, and relative paths resolve against the command's cwd
  - sources that can't be resolved statically prompt: any other `$VAR`, `$(...)`, or backticks. So `-v $SP/x:/w` now asks, while `-v $PWD:/w` doesn't.
  - the docker socket is matched case-insensitively and after symlink resolution
  - `-itv=/:/h` is handled
- **docker-safety-hook, fourth hardening round** (from review): these sources now prompt.
  - names that only start like a known variable (`$HOMEX`), and `~user`
  - glob or brace characters
  - paths cut by a `$(...)` or a backtick in the middle
  - relative or variable sources after a `cd`, `export`, `VAR=` or similar earlier in the same command line, or as an inline prefix
- **docker-safety-hook**: globs after a `${HOME}`/`${PWD}` prefix now prompt, and full-path `*/env`/`*/cd`, plus `unset`/`printf`/`read`/`local`/`let`/`mapfile`/`readarray`/`getopts`/`builtin`/`command`/`for`/`select`/`coproc`/`case`/`trap`/`alias`/`function`/`shopt`/`exec`, taint relative sources.
- **docker-safety-hook**: the check for cwd and environment changes is now a pre-pass over the whole command line (plus `while`/`until`), so a `cd` written after a docker call inside a loop still counts. Docker's own arguments (`-e A=1`) no longer count.
- 104 regression tests added in `tests/unit/hooks/docker-safety-hook.test.sh` (128 total).

## [4.13.9] - 2026-03-11

### Fixed
- **Hook permissions**: Fixed missing executable permissions on `session-end-hook.sh` and `sync-knowledge.sh`
- **Broken link**: Fixed broken anchor link to SSL/proxy troubleshooting in README.md
- **Diagram accuracy**: Updated `plugin-architecture.mmd` to show all 3 hook types (was showing 1)

### Changed
- **Documentation maintenance**: Removed stale v4.3.0 version reference from README.md
- **Repository hygiene**: Comprehensive audit of documentation, scripts, and plugin components

## [4.13.8] - 2026-03-10

### Fixed
- **AWS CLI broken in container**: Fixed PyInstaller bundle path resolution error
  - `libpython3.13.so.1.0` not found because symlinks confuse PyInstaller's path detection
  - Now uses wrapper script that runs `aws` from its native directory
- **Bicep CLI missing after build**: Added retry logic to `az bicep install`
  - 3 retries with 10s delay for flaky network during Docker builds
  - Verification step ensures installation succeeded
- **Python .venv empty on fresh containers**: Removed premature `.venv` deletion
  - `onCreateCommand` was deleting the pre-built venv before first use
  - Cleanup now only runs in `updateContentCommand` (rebuild scenarios)

## [4.13.7] - 2026-03-10

### Fixed
- **Command execution**: Fixed heredoc quoting conflicts in bash -c execution
  - Changed `<< 'EOF'` to `<< ENDOFFILE` (unquoted) in yolo-docker-maxxing and quickstart commands
  - Resolves "unexpected EOF while looking for matching `''" errors on Windows
  - Added regression tests to prevent reversion to broken pattern

## [4.13.6] - 2026-03-10

### Fixed
- **yolo-docker-maxxing**: Fixed grep pattern quotes in placeholder validation
  - Changed single quotes to double quotes for consistent shell quoting

## [4.13.5] - 2026-02-18

### Added
- **yolo-docker-maxxing enhancements** (#324):
  - Go 1.22 language support via official golang Docker image
  - Azure CLI (az) and Azure Developer CLI (azd) for cloud deployments
  - Terraform for Infrastructure as Code
  - Tailscale for secure remote access
  - Complete PDF/OCR toolkit (poppler, ghostscript, qpdf, tesseract, ocrmypdf, pdftk)
  - Automatic AWS credentials mounting from host ~/.aws directory
  - Three new Dockerfile partials: terraform, tailscale, pdf-tools

### Changed
- **Replaced git-delta with bat** (#324):
  - Switched from GitHub-downloaded git-delta to apt-installed bat
  - Improves proxy-friendliness (99% of tools now from Docker images or apt)
  - bat provides similar syntax highlighting for git diffs
- **Updated yolo-docker-maxxing** to concatenate 5 partials (go, azure-cli, terraform, tailscale, pdf-tools)
- Enhanced success messages with complete tool listing and setup instructions
- Updated command description to reflect expanded feature set

### Fixed
- Proxy-friendliness improved from ~95% to 99% (only fzf integration and Powerlevel10k from GitHub)
- **Templates**: Fixed `fix-worktree-paths.sh` hardcoded path bug (#314)
  - Changed `/workspace` hardcode to use `$WORKSPACE_DIR` variable for testability
  - Added comprehensive test suite (7 tests) for git worktree path translation

## [4.13.5] - 2026-02-18

### Added
- **Documentation**: New `CLAUDE.md` file (210 lines) for Claude Code session context
  - Commands table with all 8 user-facing commands
  - Template system documentation (copy + sed, tier markers explained)
  - Design decisions: multi-stage Docker builds for proxy support, no sudo in container
  - Common errors reference from 50+ closed GitHub issues
  - Mandatory regression testing requirements
  - Test suite evolution guidelines

### Fixed
- **Templates**: Git worktree support for Windows hosts (#314)
  - New `fix-worktree-paths.sh` for runtime Windows path translation
  - Automatically converts Windows paths in `.git` files to relative Unix paths
  - Runs early in `postCreateCommand` before git operations
  - Added Section 0 to `setup-claude-credentials.sh` (now 14 steps)

## [4.13.4] - 2026-02-11

### Fixed
- **Docker Compose**: Added `user` directive to fix permission mismatch in standalone docker-compose usage (#306)
  - Containers now run as `user: "${CONTAINER_UID:-1000}:${CONTAINER_GID:-1000}"` instead of defaulting to root
  - Fixes Claude credentials copy failures from host to container
  - Fixes permission errors on volume mounts
  - Fixes terminal showing `root@` instead of `node@`

### Added
- **Configuration**: New environment variables `CONTAINER_UID` and `CONTAINER_GID` for container user override
  - Default to 1000:1000 (standard `node` user on Linux)
  - macOS users: set `CONTAINER_UID=501` and `CONTAINER_GID=20`

## [4.13.3] - 2026-02-10

### Added
- **Commands**: Popup sudo authentication for `/sandboxxer:yolo-linux-maxxing`
  - Opens a terminal window for password entry when running via Claude Code
  - Eliminates need for manual pre-authentication (`sudo -v`)
  - Supports WSL2 (Windows Terminal, cmd.exe) and native Linux (gnome-terminal, xterm, konsole)
  - Graceful fallback to manual instructions when popup unavailable

### Fixed
- **Commands**: Implemented `--skip-validation` flag for `/sandboxxer:yolo-linux-maxxing`
  - Flag was documented in argument-hint but never parsed
  - Now correctly bypasses sudo check for CI/automation scenarios
- **Commands**: Added Windows shell detection for `/sandboxxer:yolo-linux-maxxing`
  - Detects Git Bash/MSYS/Cygwin and shows helpful error with WSL2 instructions
  - Prevents confusing errors when running from wrong environment

## [4.13.2] - 2026-02-09

### Changed
- **Commands**: Major refactor of `/sandboxxer:quickstart` command (Issue #271)
  - Reduced from 1,467 lines to 759 lines (48% reduction)
  - Consolidated 11 AskUserQuestion calls to maximum 4 questions
  - Implemented 4-phase architecture: Settings → Discovery → Configuration → Generation → Report
  - Added preset profiles (Minimal, Backend, Full Stack, Custom) to stay within 4-option limit
  - Added `--yes` flag for zero-question setup using settings file defaults
  - Added `--profile=NAME` and `--tools=LIST` CLI flags for automation
  - Settings file integration via `.claude/sandboxxer.local.md`
  - Replaced decimal step numbering (0.5, 0.8, 1.75, etc.) with clear phase structure
- **Utilities**: Extended `scripts/common.sh` to v1.2.0
  - Added `read_setting_list()` for comma-separated settings (arrays)
  - Added `get_profile_tools()` for profile-to-tools mapping
  - Added `get_firewall_categories()` for firewall preset mapping

### Added
- **Templates**: New `sandboxxer-settings.example.md` settings template
  - Documents all available quickstart settings
  - Provides examples for zero-question setup, secure corporate, and full stack configurations

### Fixed
- **Documentation**: Synchronized docs with quickstart v2 refactor
  - Updated `quickstart-flow.mmd` diagram to show 5-phase architecture with profile selection
  - Updated `docs/diagrams/README.md` quickstart description
  - Updated `commands/README.md` quickstart documentation and usage examples
  - Fixed broken link to non-existent `docs/LOW_PRIORITY_FIXES_v2.2.1.md` (referenced in v2.2.0 changelog but file never created)

## [4.13.1] - 2026-02-07

### Fixed
- **Docker Compose**: Fixed parent directory mount path in docker-compose template
- **Hooks**: Corrected matcher field format in hooks.json configuration

### Added
- **Documentation**: Added hooks.json matcher format troubleshooting guide

## [4.13.0] - 2026-02-07

### Added
- **Agents**: New `interactive-troubleshooter` agent for active diagnostics
  - Provides interactive, step-by-step guidance for troubleshooting
  - Complements `/sandboxxer:troubleshoot` skill with active diagnostic approach
  - Agent focuses on guided problem-solving vs skill's reference-based troubleshooting
- **Commands**: Added `SETTINGS.md` documentation for plugin configuration
  - Documents `.claude/sandboxxer.local.md` pattern for per-project settings
  - Explains YAML frontmatter configuration options
  - Provides examples for common customization scenarios
- **Commands**: Enhanced `/sandboxxer:health` command features
  - Added `--include-network` flag for network diagnostics
  - Improved actionable fix suggestions across all check categories

### Changed
- **Agents**: Enhanced `devcontainer-validator` with 6-phase validation
  - Added JSON/YAML syntax validation (Phase 1: Syntax Check)
  - Added content validation for devcontainer.json structure (Phase 2-6)
  - Improved error reporting with specific line numbers and fix suggestions
  - Validates docker-compose.yml structure and service configuration

## [4.12.1] - 2026-02-07

### Added
- **Testing**: Comprehensive BATS test suite with 86 test cases
  - `docker-safety-hook.test.sh`: 24 tests for Docker safety patterns
  - `sudo-check.test.sh`: 10 tests for sudo detection and timeout
  - `package-install.test.sh`: 16 tests for installation logic
  - `common.test.sh`: 36 tests for utility functions
- **Testing Infrastructure**: Test helpers and fixtures
  - `tests/helpers/test_helper.bash`: Common assertions and utilities
  - `tests/fixtures/sudo-check-function.sh`: Extracted testable function
  - `tests/README.md`: Complete testing documentation (220 lines)
- **Utilities**: New `scripts/common.sh` library with 6 functions
  - `sanitize_project_name()`: Docker-safe project name conversion
  - `merge_env_value()`: Safe .env file updates (handles |, &, \)
  - `port_in_use()`: Port availability check (lsof/ss/netstat fallback)
  - `find_available_port()`: Find next free port with exclusions
  - `find_plugin_root()`: Locate plugin (env/dev/installed modes)
  - `validate_templates()`: Verify template files exist
- **Commands**: New `/sandboxxer:health` comprehensive diagnostics
  - 10 check categories: Docker, Compose, tools, VS Code, disk, ports, containers, config, services, hooks
  - Color-coded output with actionable fix suggestions
  - Verbose mode (`--verbose`) for detailed information
  - CI/CD friendly exit codes (0=pass, 1=fail)

### Changed
- **Commands**: Refactored `yolo-docker-maxxing.md` (421 → 227 lines, 46% reduction)
  - Unified normal and portless modes into single bash block
  - Automatic mode detection from `--portless` flag
  - Sources `scripts/common.sh` for shared functions
  - Zero remaining code duplication

### Technical Details
- Test mocking strategy avoids privileged operations (PATH manipulation, temp dirs)
- Common functions eliminate 160 lines of duplication (38% reduction)
- Health command checks: Docker daemon ≥20.10, Compose v2, jq, git, VS Code, disk ≥5GB, ports 8000/3000/5432/6379

## [4.12.0] - 2026-02-06

### Added
- **Hooks**: Activated docker-safety-hook in hooks.json - Docker safety protection now enabled by default
  - Prompts for confirmation on destructive commands (prune, rm, rmi, kill, compose down)
  - Prompts for disruptive operations (stop, restart, pause)
  - Prompts for privileged containers and security risks
- **Documentation**: Created hooks.example.json showing how to enable optional LangSmith tracing hook
- **Documentation**: Updated hooks/README.md with activation status indicators (ACTIVE vs NOT CONFIGURED)

### Changed
- **Agents**: Enhanced devcontainer-generator whenToUse field with concrete triggering examples
  - Added 3 context-specific examples showing when to invoke the agent
  - Improved natural language phrases for intelligent agent routing
- **Agents**: Enhanced devcontainer-validator whenToUse field with concrete triggering examples
  - Added 3 validation scenarios with user-assistant exchanges
  - Better integration with troubleshooting workflows

### Fixed
- **Critical**: docker-safety-hook was implemented but not configured - security protection was inactive
  - Hook existed since earlier versions but was never added to hooks.json
  - Users had no Docker command safety net despite hook being available
- **Critical (Windows)**: run-hook.cmd didn't forward stdin to hook scripts on Windows
  - Git Bash `-c` flag doesn't automatically pass stdin through
  - docker-safety-hook.sh would receive empty input on Windows, causing it to exit 0 (allow all)
  - Fixed by explicitly redirecting stdin with `<CON` in the CMD portion
  - Unix/Linux/macOS/WSL users were not affected (stdin inheritance works correctly)
- **Agent Discovery**: Poor whenToUse descriptions prevented intelligent agent routing
  - Agents said "Manually invoked" without trigger phrases
  - Claude couldn't auto-dispatch agents appropriately

## [4.11.2] - 2026-02-06

### Changed
- **Docker Safety Hook**: Destructive commands (prune, rm, rmi, kill, compose down) now prompt for permission instead of auto-blocking
  - Provides better user experience while maintaining safety warnings
  - Users can proceed after explicit confirmation

### Fixed
- **Hooks**: Removed Windows path normalization pattern (`${CLAUDE_PLUGIN_ROOT//\\\\//}`) that caused infinite loops on Linux/WSL
- **Documentation**: Fixed version badge mismatch (README showed 4.11.1)
- **Documentation**: Fixed broken reference to non-existent `tests/README.md` in CONTRIBUTING.md
- **Documentation**: Removed reference to non-existent `.internal/scripts/regenerate-devcontainer.sh`
- **Documentation**: Replaced placeholder security contact with GitHub private vulnerability reporting link
- **Documentation**: Fixed incomplete sentence in skills/README.md

### Added
- **Documentation**: Troubleshooting guide for path normalization infinite loop issue in hooks/README.md
- **Documentation**: Added docs/features/README.md directory index
- **Documentation**: Added agents/README.md directory index with agent concepts explanation

## [4.11.1] - 2026-02-06

### Fixed
- Documentation: Updated DEVELOPMENT.md project structure to include all commands (yolo-linux-maxxing.md, linux-troubleshoot.md)

## [4.11.0] - 2026-02-04

### Breaking Changes
- **Command Rename**: `yolo-vibe-maxxing` → `yolo-docker-maxxing`
  - Updated command: `/sandboxxer:yolo-docker-maxxing`
  - Renamed file: `commands/yolo-vibe-maxxing.md` → `commands/yolo-docker-maxxing.md`
  - Rationale: With addition of `/sandboxxer:yolo-linux-maxxing` (bubblewrap for native Linux), the rename creates clearer distinction:
    - `yolo-docker-maxxing`: Docker container isolation with network firewall
    - `yolo-linux-maxxing`: Native Linux bubblewrap sandboxing (no network isolation)
  - Tool-based naming (`docker` vs `linux`) is more intuitive than experience-based naming (`vibe` vs `linux`)

### Changed
- **All Documentation**: Updated `yolo-vibe-maxxing` → `yolo-docker-maxxing` across 22 files
  - README.md, DEVELOPMENT.md, CHANGELOG.md (root documentation)
  - commands/: quickstart.md, yolo-linux-maxxing.md, README.md
  - docs/: ARCHITECTURE.md, TESTING.md, SETUP-OPTIONS.md, diagrams
  - skills/: README.md, templates, base.dockerfile
  - Updated plugin-architecture.svg diagram

### Migration Guide
```bash
# Old command (no longer works)
/sandboxxer:yolo-vibe-maxxing

# New command (v4.11.0+)
/sandboxxer:yolo-docker-maxxing
```

### Fixed
- **Issue #241**: Missing Python shared library causing `npm install` failures
  - Added `libpython3.12.so*` copy from `python-uv-source` stage to both Dockerfiles
  - Added `ldconfig` to update dynamic linker cache
  - Fixes error: `python: error while loading shared libraries: libpython3.12.so.1.0`
  - Resolves native Node module compilation failures (e.g., `node-pty` via `node-gyp`)
  - Files updated: `.devcontainer/Dockerfile`, `skills/_shared/templates/base.dockerfile`

### Changed
- Convert anonymous `.venv` volume to named volume `py312-uv-venv` for easier identification (#108)

## [4.10.1] - 2026-01-30

### Fixed
- Version consistency across plugin.json, marketplace.json, and README.md
- Updated version badge to reflect current release

## [4.10.0] - 2026-01-30

### Changed
- **Docker Compose Templates**: Enhanced template quality and maintainability
  - Improved consistency across all docker-compose template variants
  - Better volume configuration and naming conventions
  - Enhanced documentation and comments in template files

- **Setup Script Improvements**: Enhanced `setup-claude-credentials.sh`
  - Improved error handling and user feedback
  - Better cross-platform compatibility
  - More robust credential setup process

- **DevContainer Configuration**: Streamlined devcontainer setup
  - Optimized docker-compose profile configurations
  - Better integration between portless and prebuilt variants
  - Enhanced volume mounting patterns

### Technical Details
- All docker-compose templates synchronized for consistency
- Setup script hardened with additional validation steps
- SSH key persistence and auto-generation improvements

### Added
- **Issue #88**: Docker Compose profiles for containerized app services
  - New template: `docker-compose-profiles.yml` with optional backend/frontend services
  - Automatic detection of `backend/` and `frontend/` directories in Step 1.8
  - New Step 1.85: Ask about Docker Compose profiles when app directories detected
  - Two modes: `docker compose up` (DevContainer only) vs `docker compose --profile app up` (full stack)
  - Profile services include health checks and proper dependency ordering

- **Issue #86**: Missing DevContainer features
  - Added `cap_add: [NET_ADMIN, NET_RAW]` to all docker-compose templates for firewall support
  - Added persistent volumes: `commandhistory` (bash history) and `claude-data` (Claude config)
  - Added ESLint and Prettier extensions to devcontainer.json
  - Added editor settings: `formatOnSave`, `defaultFormatter`, `codeActionsOnSave`
  - Added `NODE_OPTIONS=--max-old-space-size=4096` to containerEnv
  - Added `CLAUDE_CONFIG_DIR` and `POWERLEVEL9K_DISABLE_GITSTATUS` environment variables
  - Updated `postStartCommand` to automatically run firewall initialization script

### Fixed
- **Issues #89/#91**: Volume mode failures and empty workspace
  - Added `initializeCommand` to automatically create workspace volume if needed
  - Added `onCreateCommand` to sync source code to volume on first container creation
  - Added `/tmp/host-source` bind mount for initial sync in volume mode
  - Updated volume mode documentation with clear explanation of sync mechanism

### Changed
- **Issue #90**: Closed as duplicate of #89
- All docker-compose templates now include persistent volumes for better state management
- Volume mode now handles automatic source code sync without manual intervention
- DevContainer templates now include code quality tools by default

## [4.6.0] - 2025-12-25

### Breaking Changes
- **Plugin Rename**: `devcontainer-setup` → `sandboxxer`
  - Plugin name: `sandboxxer`
  - Marketplace name: `sandbox-maxxing`
  - All slash commands updated: `/devcontainer:*` → `/sandboxxer:*`
  - Command examples: `/sandboxxer:quickstart`, `/sandboxxer:yolo-docker-maxxing`

### Changed
- **All Documentation**: Updated plugin name references across all files
  - Plugin configuration files (`plugin.json`, `marketplace.json`)
  - README.md, DEVELOPMENT.md, CONTRIBUTING.md
  - All command and agent documentation
  - Examples and templates

### Removed
- Obsolete skill references: `devcontainer-setup-basic`, `devcontainer-setup-advanced`, `devcontainer-setup-yolo`

### Migration Guide
```bash
# Uninstall old plugin
claude plugins remove devcontainer-setup

# Install new plugin
claude plugins add sandboxxer

# Commands are now:
/sandboxxer:quickstart
/sandboxxer:yolo-docker-maxxing
/sandboxxer:troubleshoot
/sandboxxer:audit
```

## [4.5.0] - 2025-12-24

### Breaking Changes
- **Command Renames**: Updated command names for better clarity and style
  - `/devcontainer:setup` → `/devcontainer:quickstart`
  - `/devcontainer:yolo` → `/devcontainer:yolo-docker-maxxing`
  - File renames: `commands/setup.md` → `commands/quickstart.md`
  - File renames: `commands/yolo.md` → `commands/yolo-docker-maxxing.md`

### Changed
- **All Documentation**: Updated 12+ files with new command names
  - README.md: Updated all command references and examples
  - commands/README.md: Updated command documentation
  - CHANGELOG.md: Updated historical references
  - skills/: Updated skill cross-references
  - docs/: Updated all documentation files

### Migration Guide
Update your usage:
```bash
# Old commands (no longer work)
/devcontainer:setup
/devcontainer:yolo

# New commands (v4.5.0)
/sandboxxer:quickstart
/sandboxxer:yolo-docker-maxxing
```

### Technical Details
- Commands renamed for clarity:
  - "setup" → "quickstart" (more descriptive of the quick interactive flow)
  - "yolo" → "yolo-docker-maxxing" (more stylistic, matches project vibe)
- All file references updated across codebase
- Version bumped to 4.5.0 (breaking change in command names)

## [4.4.3] - 2025-12-24

### Fixed
- **Banner Display**: Made base stack banner more compact to prevent cutoff on narrow terminals
  - Changed from 44-character wide Unicode box to 30-character single line
  - Previous: `╔══════...╗` with multiple lines (44 chars)
  - New: `[Base: Python 3.12 + Node 20]` (30 chars)

### Changed
- **commands/quickstart.md**:
  - Step 1.5: Replaced wide Unicode banner with single-line bracket format
  - Banner now fits in narrow terminals without truncation
  - Updated version footer to 4.4.3

### Technical Details
- Old banner width: ~44 characters (Unicode box drawing, 5 lines)
- New banner width: ~30 characters (single line)
- Format: `[Base: Python 3.12 + Node 20]`

## [4.4.2] - 2025-12-24

### Changed
- **UX Improvement: Clearer Base Stack Communication**
  - Added visual banner showing "BASE STACK (always included): Python 3.12 + Node 20"
  - Updated question text to emphasize "ADDITIONAL" tools (not just "additional")
  - Added descriptions to all tool category options explaining what they include
  - "None - use base only" option now clearly states "Just Python 3.12 + Node 20 - ready to code!"

### Technical Details
- **commands/quickstart.md**:
  - New Step 1.5: Shows base stack banner before first question
  - Step 2 question: "What ADDITIONAL tools do you want to add to your stack?"
  - Added arrow-prefixed descriptions (→) for each option
  - Updated version footer to 4.4.2

### Benefits
- Users see what's included BEFORE answering any questions
- "ADDITIONAL" emphasis makes it clear Python + Node are always present
- Option descriptions provide context about what each choice adds
- Reduces confusion about base tooling

## [4.4.1] - 2025-12-24

### Fixed
- **Windows Compatibility**: All bash scripts now work on Windows (Git Bash/WSL), Linux, and macOS
  - Fixed Windows path handling with `!` character (history expansion)
  - Fixed backslash escape character issues in paths
  - Portable `sed` usage (removed `-i` flag, use temp files)
  - Portable shebangs: `#!/usr/bin/env bash` instead of `#!/bin/bash`

### Changed
- **commands/quickstart.md**:
  - Added `set +H` to disable history expansion (fixes Windows paths with `!`)
  - Windows path conversion: `${CLAUDE_PLUGIN_ROOT//\\//}` converts backslashes to forward slashes
  - Reordered plugin discovery: check current directory before searching ~/.claude/plugins
  - Portable sed: use temp file approach instead of `sed -i`
- **commands/yolo-docker-maxxing.md**:
  - Applied same plugin discovery and sed fixes as setup.md
- **hooks/verify-template-match.sh**:
  - Changed shebang to `#!/usr/bin/env bash`
  - Updated shebang validation to accept both `#!/bin/bash` and `#!/usr/bin/env bash`
- **hooks/verify-devcontainer-complete.sh**:
  - Changed shebang to `#!/usr/bin/env bash`
- **skills/_shared/templates/setup-claude-credentials.sh**:
  - Changed shebang to `#!/usr/bin/env bash`
  - Fixed 3 occurrences of `sed -i` to use portable temp file approach

### Technical Details
- Plugin discovery now checks in this order:
  1. `CLAUDE_PLUGIN_ROOT` environment variable (with backslash conversion)
  2. Current directory (if templates exist)
  3. `~/.claude/plugins` directory (fallback)
- All `sed -i "s/old/new/" file` replaced with: `sed "s/old/new/" file > file.tmp && mv file.tmp file`
- History expansion disabled with `set +H 2>/dev/null || true` at start of scripts

### Benefits
- Works with Windows paths like `D:\!wip\sandbox-maxxing`
- No more "syntax error near unexpected token" on Windows
- Consistent behavior across all platforms
- More robust error handling with fallbacks

## [4.4.0] - 2025-12-24

### Added
- **Multi-Stack Selection**: Users can now select multiple tools to build full stacks
  - Example: Python + Node (base) + Go (backend) + PostgreSQL tools
  - Solves AskUserQuestion 4-option limit with category-based flow
  - "Add more tools?" loop enables building complete development stacks

### Changed
- **commands/quickstart.md**: Complete rewrite of question flow
  - Step 1: Initialize `SELECTED_PARTIALS` array
  - Step 2-6: Category selection with loop-back logic
    - Backend languages: Go, Rust, Java, Ruby (via "More languages..."), PHP
    - Database tools: PostgreSQL client + extensions
    - C++ development: Clang 17 or GCC (mutually exclusive)
  - Step 10: Build Dockerfile now loops over all selected partials
  - Step 13: Report shows complete stack summary
- **skills/_shared/templates/partials/postgres.dockerfile**:
  - Removed duplicate `PGHOST`, `PGUSER`, `PGDATABASE` ENV definitions
  - Base dockerfile already defines these values
  - Added comment explaining why ENVs are not redefined

### Technical Details
- New question flow supports:
  - Multi-select: Choose Go + PostgreSQL + C++ in one session
  - Overflow handling: "More languages..." for Ruby/PHP (4-option limit)
  - Mutual exclusion: C++ Clang vs GCC handled by single-select question
- Partial composition:
  - All partials use `USER root` → `USER node` pattern
  - Safely composable (no USER command conflicts)
  - PATH extensions use `$PATH:...` pattern (no conflicts)
- ENV conflict resolution:
  - Postgres partial no longer redefines PGHOST/PGUSER/PGDATABASE
  - Uses base values: `sandboxxer_user` / `sandboxxer_dev`

### Benefits
- Users can build realistic multi-stack projects (frontend + backend + database)
- All 9 project types discoverable through categories
- Stays within AskUserQuestion 4-option limit
- No ENV conflicts when composing multiple partials

## [4.2.1] - 2025-12-23

### Fixed
- **Basic Mode: Template Source Correction**
  - Fixed command to use canonical templates from `skills/_shared/templates/` instead of `docs/examples/demo-app-sandbox-basic/`
  - Command now copies and processes actual templates with placeholder replacement
  - Includes required `data/allowable-domains.json` for Docker build

### Changed
- **commands/basic.md**:
  - Added plugin directory discovery (works in both installed and development environments)
  - Copies from `skills/_shared/templates/` (canonical source)
  - File mapping: `base.dockerfile` → `Dockerfile`, `init-firewall/disabled.sh` → `init-firewall.sh`
  - Uses `sed` to replace `{{PROJECT_NAME}}` placeholders
  - Copies `allowable-domains.json` to `data/` directory for Docker build

### Technical Details
- Plugin discovery (3 methods, in order):
  1. `${CLAUDE_PLUGIN_ROOT}` environment variable (inline/development plugins)
  2. Search in `~/.claude/plugins` (installed plugins)
  3. Current directory if templates exist (fallback)
- Template processing: 5 DevContainer files + 1 data file = 6 total files
- Placeholder replacement: `{{PROJECT_NAME}}` replaced in devcontainer.json and docker-compose.yml

## [4.2.0] - 2025-12-23

### Breaking Changes
- **Basic Mode: Converted from Skill to Command**
  - Replaced `skills/devcontainer-setup-basic/` with `commands/basic.md`
  - Added `allowed-tools: [Bash]` restriction to enforce file copying at system level
  - Command now uses direct `cp -r` from reference implementation at `docs/examples/demo-app-sandbox-basic/`
  - Write tool is now **prohibited** at the system level, preventing agent from generating files

### Fixed
- **Root cause of incomplete file generation**: Both planning and default modes were using Write tool instead of copying from reference
  - Planning mode placed files correctly due to more deliberate reasoning time
  - Default mode grouped all files in `.devcontainer/` including docker-compose.yml (wrong location)
  - Solution: System-level tool restriction forces exact file copying behavior

### Changed
- **Basic mode workflow**:
  - Old: Agent reads skill, attempts to generate files via Write tool
  - New: Agent executes single bash command to copy all 5 files from reference
  - Result: Guaranteed correct files, correct locations, no interpretation needed

### Technical Details
- Command uses: `cp -r docs/examples/demo-app-sandbox-basic/.devcontainer . && cp docs/examples/demo-app-sandbox-basic/docker-compose.yml .`
- All 5 files copied: Dockerfile, devcontainer.json, init-firewall.sh, setup-claude-credentials.sh, docker-compose.yml
- docker-compose.yml placed at project root (correct Docker Compose convention)
- Scripts automatically marked executable via `chmod +x`

## [4.1.1] - 2025-12-23

### Fixed
- **Basic Mode: Enforced Bash Tool Usage**
  - Fixed issue where agent ignored skill's bash cp instructions and used Write tool instead
  - Added explicit tool restrictions prohibiting Write tool for devcontainer files
  - Made Bash command mandatory with clear directive language
  - Updated Stop hook to enforce all 5 files present (exit 2 if missing)
  - Cleaned up non-working PreToolUse/PostToolUse hooks from hooks.json
  - Root cause: Agent interpreted bash code blocks as documentation rather than executable instructions

### Changed
- **devcontainer-setup-basic skill**
  - Added "TOOL RESTRICTIONS" section at top with explicit prohibitions
  - Converted multi-line bash example into single-line mandatory command
  - Added "DO NOT" list to prevent common mistakes
- **verify-devcontainer-complete.sh hook**
  - Moved script files from optional warnings to required errors
  - Changed exit behavior: exit 2 (block) on errors instead of exit 0 (informational)
  - All 5 files now mandatory: Dockerfile, devcontainer.json, docker-compose.yml, init-firewall.sh, setup-claude-credentials.sh
- **hooks.json**
  - Removed PreToolUse and PostToolUse hooks (matched but never executed)
  - Kept only Stop hook which reliably executes

## [4.1.0] - 2025-12-22

### Fixed
- **Basic Mode: Direct Copy from Reference Implementation**
  - Fixed missing files issue (`init-firewall.sh`, `setup-claude-credentials.sh` were not generated)
  - Fixed wrong file locations (`docker-compose.yml` was in `.devcontainer/` instead of root)
  - Fixed incorrect configurations (wrong user, missing postStartCommand, etc.)
  - **Solution**: Basic mode now copies all 5 files directly from `docs/examples/demo-app-sandbox-basic/`
  - Benefits: Guaranteed consistency, all files present, correct configurations
  - Evaluated against requirements in Dec 2025 gap analysis

### Changed
- **devcontainer-setup-basic skill v4.1.0**
  - Replaced agent-based generation with direct file copy
  - Removed template composition complexity
  - Updated validation checks to verify reference file integrity
  - Added clear documentation about the change

## [4.0.0] - 2025-12-22

### Major Breaking Changes
- **Mandatory Planning Mode**: All devcontainer skills now require planning phase before execution
  - Scans project directory and detects configuration
  - Creates plan document in `docs/plans/YYYY-MM-DD-devcontainer-setup.md`
  - Presents plan to user for approval
  - Only implements after explicit user approval
  - Benefits: User visibility, opportunity to review, clear decision documentation

- **Intermediate Mode Deprecated**: Removed devcontainer-setup-intermediate skill
  - Analysis showed 90% of users preferred Basic (simple) or Advanced (security-focused)
  - Maintenance burden of duplicate templates eliminated
  - Users should migrate to Basic or Advanced modes
  - See `commands/intermediate.md` for migration guide

### Added
- **Shared Resources Architecture**: Consolidated templates and data
  - New `skills/_shared/` directory structure
  - `skills/_shared/planning-phase.md` - Common planning workflow
  - `skills/_shared/templates/` - Single source of truth for all templates (~45 → ~18 files)
  - `skills/_shared/templates/data/` - Consolidated data files (moved from root `data/`)
  - `skills/_shared/templates/init-firewall/` - Three firewall variants (disabled/permissive/strict)

### Changed
- **Simplified Skills**: All SKILL.md files dramatically reduced in size
  - devcontainer-setup-basic: 1093 → 234 lines (79% reduction)
  - devcontainer-setup-advanced: 780 → 309 lines (60% reduction)
  - devcontainer-setup-yolo: 1092 → 372 lines (66% reduction)
  - Total: 2965 → 915 lines (69% average reduction)
  - Skills now reference shared resources instead of duplicating content

- **Updated Documentation**: All docs updated for v4.0.0
  - Removed intermediate mode references
  - Added planning phase documentation
  - Updated skill comparison tables
  - Updated command reference guides

- **Repository Cleanup**: Removed duplicate root directories
  - Deleted `data/` directory (exact duplicate of `skills/_shared/templates/data/`)
  - Deleted `templates/` directory (outdated master template system)
  - Deleted `.internal/scripts/sync-templates.sh` (no longer needed)
  - Updated `skills/_shared/templates/data/README.md` paths to reference new location
  - Rewrote `docs/ARCHITECTURE.md` for v4.0.0 shared resources architecture

### Benefits
- Single source of truth for templates (easier maintenance)
- Consistent planning workflow across all modes
- User approval before execution (no surprises)
- ~70% reduction in skill file sizes
- Eliminated template duplication

