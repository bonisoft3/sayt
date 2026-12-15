<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg">
    <img src="assets/logo-light.svg" alt="sayt" width="320">
  </picture>
</p>

# SAYT CLI

Sayt is a small tool to manage your software development lifecycle (SLDC). It
codifies the learnings from multiple journeys of simple mvps to unicorn
companies, with a special eye towards making it up-scalable and down-scalable
so you can do go through that whole journey as well.

It can be used by both ai agentics and human beings, in either scenario it will
give you consistent and efficient flows that will speed up both your internal
development cycle and the larger product iteration loops, spawning from small
microservices to large monorepos. Sayt excels in brownfield development,
providing you the methodoly to keep growing without being eaten by the
complexity of modern software products.


Sayt overlaps with several tools with more narrow scopes, such as bazel,
docker, garden, tilt or skaffold. In fact, it will often interoperate with
these tools, providing a uniform semantics layer on top of them while steering
your codebase towards scalable practices with little upfront cost. With sayt
you keep your tools, but your build, tests and releases do not rot, they
blossom.

Once you adopt sayt and codifies your SLDC you will get not only a robust and
efficient CI/CD on your provider of choice, but you will also get the same
uniform host tooling that can be driven by LLMs to profusely write code in a
tight loop that where the knowledge from skill files that rot and eat your
context are now part of your codebase itself.

## Why SAYT?

- **Batteries included**: sayt is highly configurable, but it comes with
powerful defaults that can cover your whole software development lifecycle.
- **Zero drift**: tasks re-use configuration you already use, from your vscode
setup to your docker compose files.
- **Portable**: works anywhere nushell and docker are available - macOS,
Linux, Windows (native or WSL), dev containers, CI runners.
- **Developer-first**: sayt shows what it is doing and you can take over
control at any time.

Every document about sayt, with its type and status, is listed in [docs/index.md](docs/index.md).

## Install

**Mac / Linux / WSL:**
```bash
curl -fsSL https://raw.githubusercontent.com/bonisoft3/sayt/refs/heads/main/install | sh
```

**Windows (PowerShell):**
```powershell
irm https://raw.githubusercontent.com/bonisoft3/sayt/refs/heads/main/install | iex
```

After installation, `sayt` will be available in your PATH.

**Claude Code (plugin):**
```bash
claude plugin marketplace add bonisoft3/sayt
claude plugin install sayt@bonisoft3-sayt
```

<details>
<summary><strong>Extended Install Options</strong></summary>

### GitHub Actions

```yaml
- uses: bonisoft3/sayt/.github/actions/sayt/install@main
```

### Using mise package manager

If you use [mise](https://mise.jdx.dev/) for tool management:

```mise use -g github:bonisoft3/sayt```

### Manual binary download

**macOS / Linux:** (release assets are named `sayt-{macos,linux}-{x64,arm64,armv7}`)
```bash
os=$(uname -s | tr A-Z a-z); [ "$os" = darwin ] && os=macos
arch=$(uname -m); case $arch in x86_64) arch=x64;; aarch64|arm64) arch=arm64;; armv7*) arch=armv7;; esac
curl -fsSL -o sayt "https://github.com/bonisoft3/sayt/releases/latest/download/sayt-$os-$arch"
chmod +x sayt && command -v xattr >/dev/null && xattr -d com.apple.quarantine sayt
mv sayt ~/.local/bin/
```

**Windows (PowerShell):**
```powershell
curl -o sayt.exe https://github.com/bonisoft3/sayt/releases/latest/download/sayt-windows-x64.exe
Move-Item sayt.exe "$env:LOCALAPPDATA\Microsoft\WindowsApps\"
```

### Repository wrapper scripts

For teams who want zero external dependencies for contributors, you can commit
wrapper scripts directly in your repository. After cloning, anyone can run
`./saytw` without installing anything globally.

Download and commit these files to your repo:
- **macOS / Linux:** [`saytw`](https://raw.githubusercontent.com/bonisoft3/sayt/refs/heads/main/saytw) - POSIX shell wrapper
- **Windows:** [`saytw.ps1`](https://raw.githubusercontent.com/bonisoft3/sayt/refs/heads/main/saytw.ps1) - PowerShell wrapper

The wrappers automatically download and cache the SAYT binary on first run.

### Embedded in your repository (submodule or copy)

Since sayt is fully relocatable, you can embed it directly in your repository.
The binary auto-detects local mode when `sayt.nu` is colocated, so all scripts
and tool stubs are resolved from the embedded directory — no distribution
download needed.

**As a git submodule:**
```bash
git submodule add https://github.com/bonisoft3/sayt plugins/sayt
```

**As a plain copy:**
```bash
git clone --depth 1 https://github.com/bonisoft3/sayt /tmp/sayt
cp -r /tmp/sayt plugins/sayt
rm -rf plugins/sayt/.git
```

Run sayt from the embedded directory:
```bash
./plugins/sayt/saytw setup
./plugins/sayt/saytw build
```

For CI with GitHub Actions, point `wrapper-path` to the embedded directory:
```yaml
- uses: ./plugins/sayt/.github/actions/sayt/install
  with:
    wrapper-path: plugins/sayt
```

### Self-management flags

If you already have access to sayt, via wrapper or installation, these flags provide convenient shortcuts:

**Install sayt to your user directory:**
```bash
# Installs to ~/.local/bin (Unix) or %LOCALAPPDATA%\Programs\sayt (Windows)
sayt --install
```

**Install sayt system-wide for all users:**
```bash
# Installs to /usr/local/bin (Unix) or C:\Program Files\sayt (Windows)
# Requires sudo (Unix) or Administrator (Windows)
sudo sayt --install --global
```

**Add wrapper scripts to your repository:**
```bash
# Downloads saytw and saytw.ps1, then commits them to git
sayt --commit
```

Once committed, the wrappers follow the `say.self.version` pin: `sayt generate` rewrites a `saytw` or `saytw.ps1` whose default version lags the pinned release.

**Bootstrap wrapper scripts without installing sayt globally:**
```bash
# One-liner: pipe saytw to sh with --commit flag
curl -fsSL https://raw.githubusercontent.com/bonisoft3/sayt/refs/heads/main/saytw | sh -s -- --commit
```

This downloads and runs sayt via the wrapper, which then commits the wrapper scripts to your repo - no global installation needed.

### Bootstrap tools

Sayt exposes its pinned tool stubs before a project has a `.mise.toml`:

```sh
./saytw --script tools.nu cue version
./saytw --script tools.nu cue mod init example.com/my-app@v0
```

The selectors are `cue`, `docker`, `compose`, `git-cliff`, `goreleaser`, and `nu`.
They retain the distribution's pins and tool-specific environment. The `mise`
selector runs Sayt's private Mise; after generating the project configuration,
inspect and trust it, create its lockfile, then install and check the toolchain:

```sh
./saytw --script tools.nu mise trust .mise.toml
./saytw --script tools.nu mise lock
./saytw setup
./saytw doctor
./saytw generate
./saytw lint
```

Sayt places its private Mise on descendant processes' PATH. Project operations
honor `.mise.toml` locking; `lock` and tool stubs explicitly run unlocked.
Custom `--script` engines execute in the tool-stub environment and should import
`run-mise` from `tools.nu` for project operations. This requires no global Mise
installation or shell activation.

### Using with a command runner

Options that don't add `sayt` to your PATH — such as the wrapper scripts or an
embedded submodule — pair naturally with any command runner. For example, with
[just](https://just.systems):

```just
[no-cd]
sayt target *args:
  nu {{justfile_directory()}}/plugins/sayt/sayt.nu {{target}} {{args}}
```

This lets you run `just sayt build`, `just sayt test`, etc. from anywhere in the
repository without a global install.

</details>

## Getting started

Let us start teaching sayt how to compile your code. By default, it will piggyback on vscode configuration. If you already have it configured with a `.vscode/tasks.json`, you can simply do `sayt build`. If not, you can ask your favorite ai or search engine for help.

```bash
claude -p "Create .vscode/tasks.json with a shell 'build' task for this project." --allowedTools "Read,Write,Edit,Glob,Grep"
sayt build
```

And you can repeat the steps to add a test task that will run unit tests.

```bash
claude -p "Create .vscode/tasks.json with a shell 'test' task for this project that will run all the unit tests." --allowedTools "Read,Write,Edit,Glob,Grep"
sayt test
```

If you are using the sayt claude plugin, that is even easier, just tell it "configure sayt for build and test, verify both are working" and let claude do its magic.

This will give you uniform calling for all your project that you can use everywhere, in your CI, your documentation, your AGENTS.md or your muscle memory. Beyond build and test, sayt offers you several other verbs with integrated and efficient implementations encoding the best practices of the tools you already know and love.

## Command overview

The commands, or verbs, in sayt, come in pairs, with a verb that does something and a counterpart that verifies the results. You can see all of them by running `sayt --help` or learn more about any specific one with `sayt help <verb>`.


| Command | What it does |
| ------- | ------------- |
| `setup` | Install toolchains and environment, leverages mise by default, works in tandem with `doctor`. |
| `generate` | Generates code, powered by cue by default, complemented by `lint` for validation. |
| `build`| Compile your code, kept in lockstep with vscode config by default, can be followed by `test` for extra code validation. |
| `launch` | Bring up containerized version of the code, and coupled with `integrate` assures correct behavior, relies on docker compose by default. |
| `release` | Let others use your product and relies on `verify` to check what is out there, powered by goreleaser by default. |

These verbs often can work out of the box due to the fact that sayt by default uses popular tools that may already be configured. When that is not the case, you can use any code assistant to wire up those popular tools for you, or install the Claude Code plugin below — its per-verb skills teach the assistant how to write the right config for each verb.

Also, because sayt is ultimately a set of conventions, you have convenient scape hatches to change the behavior of each verb or even the verbs themselves.

## Configuring sayt.

The simplest form of configuration for sayt is through `.say.yaml`. If you prefer other formats, sayt will also read `.say.toml` or `.say.json`.

Beyond syntax choice for simple declarative configuration, sayt offers advanced composition through `.say.cue`, which leverages the full power of cue for configuration. Sayt config has a block for configuring sayt itself, and one for each command. Sayt automatically validates your config with a cue schema.

Sayt discovers `.say.*` files. A project owns the glue that places generated
configuration in those files, or selects a generated file explicitly.
The data files are layers, lowest first: `.say.json`, where a generator
writes; `.say.nu`; then `.say.yaml`, `.say.yml` and `.say.toml`. A higher
layer replaces what it names in a lower one, and `null` removes it. `.say.cue`
joins sayt's schema instead: a value it states conflicts with a different one
in any layer, and fails CUE validation. An explicit configuration selector
loads only its selected files, as peers.
`SAYT_CONFIG` supplies that selector to nested checker processes; an explicit
`load-config --config` argument takes precedence.

If you prefer to define configuration programmatically or you need to do it dynamically by inspecting the environment, you can drop a `.say.nu` config file — a [nushell](https://www.nushell.sh/) script that works identically across macOS, Linux, and Windows. In fact, all of sayt's verb default behaviors are defined in a default configuration, and you can fully adapt sayt to use your preferred semantics instead.

All these mechanisms co-exist peacefully through cuelang unification rules, but most users will never need to dive into them. It just works.

A repository can also pin the sayt version it expects under the `self` block:

```yaml
say:
  self:
    version: "v0.52.1"
```

When the invoked sayt's version differs from the pin, it re-execs itself through the colocated `saytw` wrapper with `SAYT_VERSION` set to the pinned version, so every contributor and CI run uses the same sayt regardless of what's installed. The `sayt/install` GitHub action treats this pin as the version authority.

### Verb dispatch

To override a verb, set `do` directly under it:

```yaml
say:
  build:
    do: "cargo build"
```

This replaces the built-in behavior for that verb. For example, `sayt build` will now run `cargo build` instead of the default vscode-based build.

<details>
<summary><strong>Advanced: rulemap dispatch</strong></summary>

Under the hood, each verb is configured as an ordered map of **rules**. A rule has a list of commands to execute and an optional `stop` flag:

```yaml
say:
  build:
    rulemap:
      my-build:
        stop: true
        cmds:
          - do: "cargo build"
```

When `stop: true`, dispatch halts after the rule executes. When `stop` is absent or `false`, dispatch continues to the next rule. Built-in rules for verbs like `build`, `test`, and `setup` default to `stop: true`. Code generation and lint rules default to run-all, so multiple generators and linters compose naturally.

In a multi-command rule, arguments reach closed preparation steps through
`SAYT_VERB_ARGS`. A command that calls its imported `cmd.use` module receives
the arguments directly, so preparation followed by `launch` preserves flags
such as `--watch`.

By default the first failing rule ends the verb. Set `keep_going: true` on a verb whose rules are independent batteries (say, a visual suite and a window suite under `integrate`): every rule runs, each failure is reported by rule name, and the verb exits 1 after the last rule if any failed. The commands within one rule still stop at the first failure, so a rule's test never runs after its stack failed to boot. `stop` keeps its meaning: no rules run after a rule with `stop: true`, whether that rule passed or failed.

```yaml
say:
  integrate:
    keep_going: true
    rulemap:
      visual: { cmds: [{ do: "..." }] }
      window: { cmds: [{ do: "..." }] }
```

Set `jobs: 4` on a verb to run up to four independent rules of the same priority concurrently. Priority groups finish before the next group starts; commands within each rule remain ordered and stop on failure. Parallel execution reports all failures in the current group, then stops unless `keep_going: true`. Active rules with `stop: true` are rejected before execution, so remove the builtin rule or set its `stop` to `false`. The default `jobs: 1` keeps sequential execution.

For deterministic `test` rules, declare all inputs to skip the command on an unchanged repeat:

```yaml
say:
  test:
    rulemap:
      builtin: null
      economy:
        incremental:
          inputs: ["src/economy/**", "tests/shared/**", "tests/economy.nu"]
          env: [TEST_MODE]
        cmds: [{do: "nu tests/economy.nu"}]
```

Sayt reports `cached` or why the rule runs. `SAYT_TEST_FORCE=1 ./saytw test` runs all selected rules and refreshes successes. Rules without `incremental` always run. A hit still honors `stop` and priority order.

Use Nushell globs relative to the project. Include the test runner, fixtures, dependency locks and environment variables it reads. Sayt does not infer dependencies or restore outputs. Leave rules that depend on time, services or undeclared state uncached. Each pattern must match a file; missing matches, unreadable files and matched symlinks cause a run.

Sayt keeps a local digest per working directory and rule under Nushell's cache directory (`sayt/test-v1`). It covers file paths and contents, declared environment values, the rule, effective arguments, platform, OS, architecture, Sayt and Nu versions, and local `mise.lock`, `mise.toml`, `.mise.toml` and `.tool-versions` when present. A run replaces a previous success only if every command passes and the inputs still match afterward.

Rules are evaluated in `priority` order (lower first, default 0). You can override, extend, or remove built-in rules by referencing their key in the rulemap:

```yaml
say:
  build:
    rulemap:
      builtin: null          # remove the default vscode-based build
      my-build:
        stop: true
        cmds:
          - do: "cargo build"
```

</details>

<details>
<summary><strong>Output levels: <code>-v</code> and <code>-q</code></strong></summary>

| Level | Default when | Prints |
| ----- | ------------ | ------ |
| verbose (`-v`) | stdout is a terminal, or `CI` is set | each command, then its output, streamed unbuffered |
| normal | stdout is a pipe, as for an agent or a script | each command, a heartbeat every minute while it runs, then `✓ name (lines, time, log: path)` |
| quiet (`-q`) | never | nothing unless a command fails |

Below verbose, a command's output goes to a log in one private temp directory per run. A failure prints the whole log to stdout and `✗ name exit N after T, log: path` at every level, and the exit code passes through. Nested sayt processes inherit the level through `SAYT_VERBOSITY`.

</details>

<details>
<summary><strong>Advanced: configuration dimensions</strong></summary>

Sayt has a fixed vocabulary of verbs, but three orthogonal ways to change what they do. Each corresponds to a flag that selects a coordinate in a three-dimensional configuration space:

| Flag | Dimension | What changes |
| ---- | --------- | ------------ |
| `--directory` | Directory | Which configuration files are active |
| `--platform` | Platform | Where the verb generates its effects |
| `--verb` | Vocabulary | What the action means |

The positional syntax you normally use is sugar over these flags. These three invocations are equivalent:

```bash
sayt build                          # positional sugar
sayt --verb build                   # explicit flag
sayt --verb build --platform host   # fully qualified (host is the default for build)
```

The `@` syntax compresses verb and platform into a single token:

```bash
sayt build@compose                  # same as: sayt --verb build --platform compose
sayt launch@preview                 # same as: sayt --verb launch --platform preview
sayt --directory services/api build@compose  # all three axes
```

#### Directory (`--directory`)

Each directory in your codebase can have its own `.say.yaml`, `.vscode/tasks.json`, `compose.yaml`, and `.mise.toml`. Running the same verb in different directories activates different configuration files, so `sayt build` means something completely different in a Go backend versus a React frontend. This is the spatial dimension — you are pointing sayt at a different place in your codebase.

```bash
sayt --directory services/api build    # Go compilation
sayt --directory guis/web build        # TypeScript bundling
```

Use this dimension when you want to **split configuration across projects or services**. Each directory is a self-contained unit with its own lifecycle.

#### Platform (`--platform`)

Within a single directory, rules in the rulemap can declare a `platform` field. The dispatcher filters rules to only run those matching the resolved platform. Built-in defaults vary per verb: `build` defaults to `host`, `launch` defaults to `compose`, `release` defaults to `preview`.

```yaml
say:
  launch:
    platform: compose           # default for this verb
    rulemap:
      compose:
        platform: compose
        cmds:
          - do: "docker compose up"
      native:
        platform: host
        cmds:
          - do: "npm run dev"
```

```bash
sayt launch                     # docker compose up (default)
sayt launch@host                # npm run dev
```

Use this dimension when you want to **vary where effects land**. Same operation, same directory, but the execution environment changes — local process, container, Kubernetes cluster, or cloud.

#### Vocabulary (`--verb`)

The built-in verbs cover the common lifecycle, but sometimes your project has operations that don't fit them. Instead of overloading `build` to also run database migrations, you define a `migrate` verb that communicates its own intent:

```yaml
say:
  migrate:
    do: "flyway migrate"
  seed:
    do: "python scripts/seed.py"
```

```bash
sayt migrate
sayt seed
```

Custom verbs participate in the same configuration system — they support rulemaps, platform targeting, and per-directory overrides. They can also shadow built-in verbs when the config merging order calls for it.

Use this dimension when you want to **name a distinct operation** whose semantics don't fit the existing verbs.

#### Choosing a dimension

There is no single right dimension for a given customization. All three have enough expressive power to fully change behavior. The choice depends on what you are trying to communicate:

- **Directory** says "this is a separate unit with its own files"
- **Platform** says "this is the same operation, targeting a different environment"
- **Vocabulary** says "this is a different operation with its own meaning"

A database migration could live as `sayt --directory db build`, as `sayt build@postgres`, or as `sayt migrate`. The first splits files, the second treats it as a build variant, the third names it. Most teams will find that `sayt migrate` communicates intent most clearly, but the other forms are not wrong — they just emphasize different things.

</details>

### Lint rules

The `lint` verb runs all rules and ships with three built-in types. By default, `auto-cue` validates `.cue` schema files against their target files. You can add declarative copy and shared checks without writing any scripts:

```yaml
say:
  lint:
    # Guarantee two files stay byte-for-byte identical
    copy: ["src/config", "deploy/config"]

    # Guarantee a regex-captured value matches across files
    shared:
      pattern: "v\\d+\\.\\d+\\.\\d+"
      files: ["VERSION", "package.json", "config.cue"]
```

Multiple checks use list syntax:

```yaml
say:
  lint:
    copy:
      - ["src/config", "deploy/config"]
      - ["lib/schema.sql", "test/schema.sql"]
    shared:
      - pattern: "v\\d+\\.\\d+\\.\\d+"
        files: ["VERSION", "package.json"]
      - pattern: "\\d+\\.\\d+\\.\\d+"
        files: ["VERSION", "plugin.json"]
```

CUE users get type annotations (`#copy`, `#shared`, `#vet`) for use in rulemap entries. Custom lint rules work the same as other verbs — add entries to `rulemap` with a `cmds` block.

## Claude Code plugin

Sayt ships as a [Claude Code plugin](https://docs.anthropic.com/en/docs/claude-code/plugins)
that teaches Claude how to write and fix the configuration files behind each
verb and how configure sayt itself.

### What the plugin provides

Each skill corresponds to a verb pair and is named after the environment where that pair most commonly executes:

| Skill | Verb pair | What Claude learns |
| ----- | --------- | ------------------ |
| **sayt-lifecycle** | overview | The seven-environment model, the real verb list, how sayt reuses existing config, and when to customize vs fall back to a direct command. |
| **sayt-tdd** | all | The ping-pong-then-cascade TDD loop, how to pick the right layer for the current problem, platforms (`verb@platform`), and bug-report anchoring. |
| **sayt-cli** | `setup` / `doctor` | How to write `.mise.toml` files with correct tool versions, settings, and platform stubs. |
| **sayt-code** | `generate` / `lint` | How to write `.say.cue` / `.say.yaml` — the ordered-map rule pattern, built-in generators (`auto-gomplate`, `auto-cue`, `auto-bayt`), built-in lint rules (`#copy`, `#shared`, `#vet`), CUE basics. |
| **sayt-ide** | `build` / `test` | How to write `.vscode/tasks.json` — build/test task schema, `dependsOn` chains, per-language examples (Node/pnpm, Gradle, Go, Python, Rust, plus adapters for Scala, Elixir, Ruby, .NET, Zig, C). |
| **sayt-cnt** | `launch` / `integrate` | How to write `Dockerfile` + `compose.yaml` — the `launch`/`integrate` service convention, multi-stage targets, multi-platform sha256 pinning, docker bridge helpers. |
| **sayt-k8s** | `release` / `verify` | How to write `skaffold.yaml` and `.goreleaser.yaml` — goreleaser for artifact publishing, skaffold for K8s deployment, preview/production profiles. |

The plugin also includes a **sayt-dev-loop** agent that can drive the full
setup → doctor → generate → lint → build → test → launch → integrate → release → verify lifecycle.

### Usage

The skills activate automatically based on context. Ask Claude about any
development lifecycle concern and it will draw on the relevant skill:

```
> help me write a .vscode/tasks.json for this Go project
> the integration tests are failing, can you fix the compose.yaml?
> set up this repo with sayt from scratch
```

To use the sayt-dev-loop agent explicitly:

```
> use the sayt-dev-loop agent to get this project building and passing tests
```

## Using sayt effectively

SAYT is designed for gradual adoption. We nickname the levels of adoption after engineering levels: senior, staff, principal and distinguished. Let us start configuring a codebase with SAYT at senior level.

### Senior

The goal is that anyone can clone the repository source code, build and test the code, and reproduce behaviors locally. In other words, fix the "works in my machine" problem.

For this, we first need to capture the commands that you use locally to build your system in a .vscode/tasks.json file, which will also become available to vscode/cursor, etc. You can do it by hand or just add any llm to do it. Then you can run `sayt build` and see if it works. If you have unit tests, you can follow the same steps to add a test task in the vscode config and then `sayt test`

Now you need to make sure that when another engineer clones the repo and tries
to run the same commands will not see a failure because they lack the required
tools in their machine. This time you can ask the llm to create a `.mise.toml`
if you don't already have one. Now when one runs `sayt setup` the required
tools will be installed. Finally, do `sayt --commit` to get `./saytw` in the repository root and then in a new machine running `./saytw --install` will install sayt for the local user.

This suffices to enable the development cycle on different machines, but there is still drift since the machines may run different operational systems, or have different applications available, among many other factors. We solve that by authoring a `Dockerfile` which will define a container that will serve as an isolation layer. That file can be as simple as starting from a ubuntu image, copying the repo into it, and running the setup and build commands we defined. Then we add a companion `compose.yaml` to it, with two services: a `launch` one which will `up` what you defined, and an `integrate` one which will be `run`.

And that is it. Sometimes challenges will arise, maybe your development environment cannot be expressed with mise, and you are `nix` enthusiastic, for example. In the end `sayt` is just a set of verbs, and what they do can fully customized, so you could just create `.sayt.nu` file that disables the battery-included `mise` flow and adds custom nushell code that installs and runs nix.

### Staff

Now we will deal with some cross cutting concerns. We will make a ci/cd, make the code debuggable,

Since `sayt integrate` already runs your integration tests inside containers,
the simplest CI is just running the same command:

```yaml
steps:
  - uses: actions/checkout@v4
  - run: ./saytw integrate
```

This works, but it builds the Docker image from scratch on every run. For faster CI you can use the [docker/bake-action](https://github.com/docker/bake-action) to build and cache the `integrate` target, then run it with `docker compose run`:

```yaml
steps:
  - uses: docker/setup-buildx-action@v3
  - uses: docker/bake-action@v5
    with:
      targets: integrate
      load: true
      set: |
        *.cache-from=type=gha,version=2
        *.cache-to=type=gha,version=2,mode=max
  - uses: actions/checkout@v4
  - run: docker compose run integrate
```

This idiom is packaged as the `sayt/integrate` action with several other goodies. You can read the detailed instructions on how to to configure the action in `bake` mode where it will leverage a powerful docker-out-of-docker idiom and docker bake to cache even the run step itself as a docker layer.

Two sibling actions round out the CI family:

- **`sayt/ci`** presets `sayt/integrate` with `mode: bake` and `target: ci` — use it when your compose graph has a `ci` cascade target that drives the whole test chain, and `sayt/integrate` when you run `integrate` itself.
- **`sayt/summary`** posts a buildx cache-hit summary to the job summary and uploads a `.dockerbuild` artifact — plus a `.bake-log` one when given a `progress-log`, since the job log truncates on a big bake. Call it with `if: always()`; it fails the step whenever a build record shows intra-record chain-ID divergence, which is always a bug.

<details>
<summary><strong>Advanced CI: docker-out-of-docker</strong></summary>

The `bake` mode of `sayt/integrate` loads `docker-bake.override.hcl` and
enables sayt's powerful docker-out-of-docker idioms. This lets you run the full integration flow inside a CI Dockerfile target.

```hcl
variable "CACHE_SCOPE" {
  default = ""
}

function "cache_from" {
  params = [name]
  result = CACHE_SCOPE != "" ? [
    "type=gha,version=2,scope=main-${name}",
    "type=gha,version=2,scope=${CACHE_SCOPE}-${name}",
  ] : []
}

function "cache_to" {
  params = [name]
  result = CACHE_SCOPE != "" ? [
    "type=gha,version=2,mode=max,scope=${CACHE_SCOPE}-${name}"
  ] : []
}

# Outer target: built by the CI action with docker buildx bake
target "ci" {
  secret     = ["id=host.env,env=HOST_ENV"]
  network    = "host"
  context    = "."
  cache-from = cache_from("ci")
  cache-to   = cache_to("ci")
  dockerfile-inline = <<-EOF
    FROM ghcr.io/bonisoft3/sayt:latest AS ci
    COPY . .
    RUN --mount=type=secret,id=host.env,required docker-bridge.sh sayt integrate
  EOF
}

# Inner target: built inside docker-bridge.sh where ACTIONS_RESULTS_URL is available
target "integrate" {
  cache-from = cache_from("integrate")
  cache-to   = cache_to("integrate")
}
```

The `docker-bridge.sh` helper points the container's `/var/run/docker.sock` at
the host daemon over the docker bridge (no second daemon), so `docker compose`
and `docker buildx` work without privileged mode or a host socket mount. Use the action with `mode: bake`:

```yaml
- uses: bonisoft3/sayt/.github/actions/sayt/integrate@main
  with:
    mode: bake
```

This gives you a fully hermetic CI where the build, test, and integration
steps all happen within a single reproducible container image. You can even run it locally with `sayt integrate --bake --target ci` (or `--depot` to route the inner bake through depot.dev remote builders) or with even more fidelity as `act -j ci` if you configure it as a github workflow job named ci and install the act local runner.

`--target` accepts a comma-separated list (`sayt integrate --bake --no-up --target ci,integrate`), which lets you sidestep buildkit's 4MB gRPC cap by splitting one oversized bake graph into several. Multi-target is only supported with a bake build and `--no-up`.

### `sayt integrate` flags

The build axis is single-valued — the flags conflict with each other:

| Flag | Axis | Effect |
|---|---|---|
| `--bake` | build | build via `docker buildx bake` instead of compose |
| `--depot` | build | same outer `docker buildx bake`, but `DEPOT_*` in the session routes the inner bake to `depot bake` (needs `DEPOT_PROJECT_ID`) |
| `--no-build` | build | skip the build; `compose up --no-build` (images must pre-exist) |
| `--no-up` | run | stop after the build. `--bake --no-up` is the *envelope*: the test runs inside the bake `RUN` and bake's exit code is the verdict |
| `--target <t,…>` | run | compose services / bake targets to run (multi-target needs a bake build and `--no-up`) |
| `--with-docker` | capability | a build `RUN` gets the host daemon over the docker bridge (socat tcp) |
| `--with-buildx` | capability | inject the host buildx builder into a build `RUN` (implies `--with-docker`) |
| `--with-kube` | capability | collect the host kubeconfig into the sandbox (`KUBECONFIG_DATA`) |
| `--with-testcontainers` | capability | provision testcontainers: reachable daemon + host override |
| `--with-host-env` | capability | compose path: graph env-sources `HOST_ENV` → open a docker bridge |
| `--builder <name>` | capability | names the buildx builder to inject and/or drive the outer bake |
| `--no-cache` / `--no-cache-from` / `--no-cache-to` | cache | escape hatches for runs without registry auth; each strips outer + inner |

Extra `...args` pass through: on a single-phase run they go to the one underlying tool (envelope → bake, compose → `compose up`); on a dual-phase bake+up run, whitelisted `buildx bake` flags (`--set`, `--allow`, `--print`, …) route to the bake and the rest to `compose up`.

</details>

<details>
<summary><strong>Remote builders: depot.dev</strong></summary>

The `sayt/depot` action runs `sayt/ci` on [depot.dev](https://depot.dev) remote builders. It sets up the depot buildx instance and routes the outer and inner bakes through it under one depot cache scope. It needs a `DEPOT_TOKEN` secret and a depot project id:

```yaml
- uses: bonisoft3/sayt/.github/actions/sayt/depot@main
  with:
    target-dir: services/api
    depot-project: <depot-project-id>
  env:
    DEPOT_TOKEN: ${{ secrets.DEPOT_TOKEN }}
```

The `phase` input can split CI in two: `build` runs a flat host-side `depot bake` of the project's committed depot HCL closure — building and pushing the runtime images with no bkid step — and `run` pulls that pushed closure and composes it up. The default `full` does both in one bkid job. The build phase bakes the project's committed `.bayt/depot.{yaml,hcl}` pair, so it needs no compose walk of its own; the project opts in with `#project.depot`.

The `targets` input narrows what a baking phase builds — a group name or a list of target names, defaulting per phase (`ci` for `full`, the `depot-build` group for `build`). Naming leaves is enough; their dependencies come along. A caller that knows which leaves are already published passes the remainder, and skips the action entirely when nothing needs rebuilding: empty means the phase default, i.e. a full build.

`no-cache: true` makes a single build-phase invocation reuse nothing — recovery for a builder that has lost refs under a wide bake, without `depot cache reset`'s whole-project blast radius. It drops `cache-from` along with the builder's own cache and leaves `cache-to` alone, so the cold rebuild still writes back.

</details>

### Senior Staff

We can now go from continuous integration to continuous delivery. The `release` verb packages and publishes your artifacts. It is powered by goreleaser by default, which handles versioning, changelog generation, and artifact publishing in one step.

```bash
sayt release
```

Once a release is out, `verify` checks that what you published actually works. It runs against the latest released version, not the local source, so it validates the real artifact your users receive. A typical verify step fetches the published install script, installs into a temp directory, and smoke-tests the binary:

```bash
sayt verify
```

Together, `release` and `verify` close the delivery loop. Wire them into your CI after `integrate` passes and you have a complete pipeline from commit to verified release.

<details>
<summary><strong>Releasing services to Kubernetes</strong></summary>

For services that land in Kubernetes, goreleaser can elegantly delegate to skaffold for the deployment step. In your `.goreleaser.yaml`, add a custom publisher that invokes skaffold with the tag goreleaser just built:

```yaml
publishers:
  - name: skaffold
    cmd: skaffold run -p production --tag={{ .Tag }}
```

This keeps goreleaser as the single release entrypoint while letting skaffold handle the Kubernetes-specific concerns — image pushing, manifest rendering, and rolling deployment.

</details>

<details>
<summary><strong>Configuring verify</strong></summary>

The `verify` verb has no default implementation — it is a no-op until you configure it. This is intentional: what "verification" means varies widely between projects. You configure it like any other verb through `.say.yaml` or `.say.cue`:

```yaml
say:
  verify:
    do: "skaffold verify -p production"
```

For Kubernetes services, delegating to `skaffold verify` is a natural fit since skaffold already knows your deployment topology and can run verification containers against the live environment.

</details>

### Principal

Software products are a composition of several assets, often written in different programming languages, managed by different tools, and with varying degrees of quality. There are reasons for that, some technical, some organizational and some even philosophical. The mix of inherent and accidental complexity makes this problem hard to deal with. But sayt can alleviate this pain.

Let us illustrate it with a software product that is developed by a handful of people or agents. You will typically have a frontend, a backend connected to a database and a couple microservices doing stateless or event driven computations. They can either live in a monorepo or in separated repos that can be composed in a single root with git submodules.

The key insight is that each service is just a directory with its own sayt configuration. A Go API, a React frontend, and a Python worker each have their own `.vscode/tasks.json`, `.mise.toml`, `Dockerfile`, and `compose.yaml`. Running `sayt build` in any of them does the right thing for that technology stack. At this level, nothing changes from what a senior engineer already set up — each directory is self-contained.

The principal concern is bringing these services together into a product. For this, you create a product directory — a thin glue layer that references the individual services without duplicating their configuration:

```
monorepo/
  services/api/           # Go backend — sayt build/test here
  services/worker/        # Python worker — sayt build/test here
  guis/web/               # React frontend — sayt build/test here
  products/todoapp/       # glue directory — sayt launch/integrate here
    skaffold.yaml
    compose.yaml
    overlays/
      preview/            # K8s manifests for local kind cluster
      production/         # Crossplane manifests for cloud deploy
```

The `skaffold.yaml` in the product directory uses `requires` to compose service-level skaffold configs:

```yaml
requires:
  - configs: [ "services_api" ]
    path: ../../services/api/skaffold.yaml
  - configs: [ "services_worker" ]
    path: ../../services/worker/skaffold.yaml
  - configs: [ "guis_web" ]
    path: ../../guis/web/skaffold.yaml
```

This keeps each service's build definition local to its own directory while the product directory only describes how they communicate once deployed — port forwarding, networking, shared databases, environment overlays. It is infrastructure-as-code in YAML: the product directory is declarative glue, not application logic.

With this structure, `sayt launch` in the product directory brings up the full stack locally via `skaffold dev`, and `sayt integrate` runs end-to-end tests against it. Individual service teams still run `sayt build` and `sayt test` in their own directories for fast feedback.

<details>
<summary><strong>Advanced: publishing with copybara</strong></summary>

A monorepo gives you atomic cross-service changes, but sometimes parts of it need to live in public repositories — an open-source tool, a client SDK, or the product itself. Copybara solves this by syncing subdirectories to external repos while rewriting paths and filtering files.

A `copy.bara.sky` at the repo root defines workflows for each published subset. For a single directory like a shared plugin:

```starlark
struct(
    name = "my-plugin",
    destination = "git@github.com:myorg/my-plugin.git",
    origin_files = ["plugins/my-plugin/**"],
    transformations = [core.move("plugins/my-plugin", "")],
    mode = "ITERATIVE",
)
```

This publishes `plugins/my-plugin/` as the root of a standalone repo, rewriting paths so it looks independent. For the full product, you include multiple directories:

```starlark
struct(
    name = "todoapp",
    destination = "git@github.com:myorg/todoapp.git",
    origin_files = [
        "services/api/**",
        "services/worker/**",
        "guis/web/**",
        "products/todoapp/**",
        "libraries/**",
    ],
    mode = "SQUASH",
)
```

Copybara fits naturally into the `release` verb. Configure it so that when a service or product is released, copybara syncs the relevant subset to its public repo:

```yaml
say:
  release:
    do: "copybara copy.bara.sky my-plugin"
```

The monorepo remains the source of truth, and the public repos are derived views. This lets you develop with the convenience of a monorepo while publishing with the accessibility of standalone repos.

</details>

### Generated CI with Bayt

Bayt turns the target graph that Sayt already drives into the Dockerfile,
Compose, and Bake inputs that CI needs. `sayt/ci` runs that graph in the same
containerized shape locally and in GitHub Actions, so a developer or coding
agent can reproduce the CI path with `sayt integrate --bake --target ci` and
iterate against the same generated closure.

For larger builds, `sayt/depot` sends that closure to Depot's remote builders.
Bayt emits the Depot-specific Bake inputs from the project graph, while Sayt
keeps the invocation, secrets, and result verification in the same verb pair.
The local and remote paths therefore share the target definitions and their
acceptance flow rather than maintaining a second CI-only build description.

## Contributing

- SAYT is written in nushell with high portability in mind. It is an elegant
middle ground between shell scripts and a full blown programming language, and
LLMs are reasonably good at driving it.
- SAYT internally leverages cuelang for its configuration mechanism and pure
data manipulation tasks involving json/toml/yaml due to its conciseness and
strong guarantees.
- SAYT relies on docker for providing isolation, and it stays compatible with
podman.
- SAYT is relocatable. This means that the source code directory can be moved
around and embedded in other codebases. Because of that it cannot rely on repo
level roots, as those demanded by cuelang and golang imports. Everything must
be expressible through relative paths.
- SAYT aims to be small and readable, with its core logic clocking under <1k
loc. It leverages mise as a gateway to other powerful tools to make this possible.
- SAYT can bootstrap itself on the most spartan environments and keeps its
dependencies on a very tight leash.

### Releasing

`sayt release --dry-run` previews the version computed from conventional commits. Before publishing, update `VERSION` and its pinned copies, verify with `sayt lint`, and merge the changes.

Release automation publishes the CUE module, binaries, source archives, and container images for the tagged version.

## License

[MIT](LICENSE). The repository wrapper scripts [`saytw`](saytw) and [`saytw.ps1`](saytw.ps1) are under `0BSD`.
