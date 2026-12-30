# Whole-verb sandboxes

macOS and Linux support all three engines. Native Windows x64 support is
experimental and limited to QEMU. See [[index]].

Choose one environment for an entire Sayt invocation. Sayt stages two plain
directories and launches a command. The caller selects the input tree and
decides which products to return. This keeps build graphs, source control,
cache restoration and agent lifecycle out of the sandbox interface.

## Run a verb

```sh
sayt --sandbox mise --input . --output reports test
sayt --sandbox docker --cache-home build test
sayt --sandbox qemu --home personal --cache-home tools setup
```

Place sandbox options before the verb. Directory selection with `-d` happens
first. Sayt dispatches before loading the project's Sayt configuration, then
runs its own engine inside the sandbox with the verb, platform and arguments.
Omit `--sandbox` to keep the ordinary execution path.

A client with its own command can call the bundled script. The second
separator protects the command's flags. The command receives an argv vector.
Use an explicit shell for shell syntax.

```sh
sayt --script sandbox.nu -- --backend mise --input src --output dist -- \
  sh -ec 'wc -c < README.md > "$SAYT_OUTPUT/size"'
```

## Directories and publication

**Both directories default to the current directory.** The command can read
everything in the input, including dotfiles, ignored files, credentials and
Git history. It can replace files in the output, even on failure. For
untrusted work, prepare a minimal input and a separate empty output. Inspect
returned files before using them. Network access remains enabled.

1. Record destination metadata and copy the input into a private writable
   `SAYT_WORKSPACE`. The command starts there with a separate empty
   `SAYT_OUTPUT`. Identical and partially overlapping host paths work because
   publication starts after execution.
2. Stage the complete result, including diagnostics from a failed command.
   Reject special files, absolute links, links containing `..`, file type
   conflicts and changes detected at returned paths. A failed transfer or
   preflight leaves the destination alone.
3. Create directories and replace files individually, preserving file permission
   bits and safe relative links. The overlay never deletes unrelated paths.
   A client that needs deletions can return and consume its own patch.
   Each file replacement is atomic. An I/O failure during publication can
   leave earlier files installed. Concurrent writers should use separate
   output directories.

The command exit status survives a successful publication. Infrastructure
errors fail the invocation. Guest execution is noninteractive.

## Storage

| Option | Environment | Lifetime |
| --- | --- | --- |
| `--home NAME` | `HOME` | Durable user data and tool installations |
| `--cache-home NAME` | `XDG_CACHE_HOME` | Independently disposable caches |

Each omitted root is fresh, even when the other persists. A tool ignoring
`XDG_CACHE_HOME` may still put its cache in the home or workspace. Clients
configure those tools and rebuild any missing working state. A cache must
always be safe to discard. System changes disappear with the guest.

Names start with a letter or digit and contain up to 48 ASCII letters, digits,
dots, underscores or hyphens. The physical name is
`sayt-<backend>-<host OS>-<host arch>-<home or cache>-<name>`, for example
`sayt-qemu-darwin-arm64-cache-tools`. Each named store has an exclusive
nonblocking lock under `sayt/locks` in the host data directory. Windows
uses a lock file under `%LOCALAPPDATA%\sayt\locks`. Unix uses a directory.
After a hard kill, check that the owner has stopped before removing a stale
lock. Locks apply to callers
sharing that directory. Coordinate access across hosts using a remote daemon.
Keep names separate across trust domains.

To evict an idle store, remove its directory, Docker volume or Lima disk using
the physical name. Deleting a home removes durable data. No sandbox machine
needs to be kept or resumed.

## Engines and bootstrap

The bundled Nushell scripts use the existing Sayt toolchain. Docker and QEMU
also need host curl, tar and network access on first use. Sayt verifies
and caches Linux Mise and Nushell downloads and stages the executing engine's
modules with the tools. Guest architectures are arm64 and amd64.

* **Mise** uses a private directory, a minimal PATH and the launcher's Mise and
  Nushell under your user account. It runs the command through `mise exec`
  with `--allow-read` and `--allow-write` for the workspace, output, home,
  cache and temporary directory. The engine and executables get read access.
  [Mise sandboxing](https://mise.jdx.dev/sandboxing.html) also allows system
  and temporary paths according to platform policy. Keep untrusted code in a
  separate VM and review its output. Named roots live under
  `$XDG_DATA_HOME/sayt/sandbox` and `$XDG_CACHE_HOME/sayt/sandbox` with
  defaults under `~/.local/share` and `~/.cache`.
* **Docker** builds a pinned Debian slim and Lazybox environment on the
  selected daemon, runs an ephemeral container and uses Docker-managed
  volumes. Archive transfer avoids client bind mounts. No host socket is
  mounted.
* **QEMU** uses Lima in plain mode with a pinned Debian 13 cloud disk,
  no host shares, SSH agent forwarding or automatic port forwarding.
  This boot path runs independently of Docker. Its system packages differ
  from the Docker image. Named roots use sparse 32 GiB ext4 disks attached
  to the disposable VM. Selecting QEMU fetches Lima through Mise. On Apple
  Silicon running macOS 15 or newer, Windows and glibc Linux (2.35 or newer), Mise also installs the
  [portable QEMU bundle](https://github.com/jzombie/lab-qemu-portable)
  pinned in `qemu.toml`, including firmware and `qemu-img`. Only the sandbox
  process uses this tool directory. On older Macs, Intel Macs and musl Linux, install
  QEMU and its firmware yourself and put `qemu-img` and the host
  architecture's `qemu-system-*` executable on PATH.

### Native Windows

Install the OpenSSH client and put OpenSSH, curl and tar on PATH.
Enable Windows Hypervisor Platform for hardware acceleration. Use
`.\saytw.ps1 --sandbox qemu test` in PowerShell. This starts a Linux
guest directly on Windows. WSL and Docker are unnecessary.

[Mise cannot restrict Windows filesystem access](https://mise.jdx.dev/sandboxing.html#platform-details).
Instead of extracting guest archives on the host, Sayt copies regular
files individually into a fresh staging directory. It rejects symlinks,
special files, reserved Windows names and path collisions. Unix permissions
are not preserved. Returning many small files costs one guest call per file.

## Environment

Use repeatable `--pass-env NAME` for ambient values. Missing names and
overrides of sandbox-owned variables fail. All three engines receive selected values over stdin after startup and place
them in the command environment.
The launcher keeps values out of command arguments, temporary files, image
layers and saved guest configuration. A command can still print, persist or
export anything it receives. File-based secret injection and forwarding
build services are outside this interface.
