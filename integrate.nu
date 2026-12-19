# integrate.nu — Integration testing workflow.
#
# Two orthogonal axes, set per project via `say.integrate.args` in .say.yaml:
#   * build — compose (default) | --bake | --depot | --no-build. Bake builds
#     run against a `docker compose config`-flattened file; --builder picks
#     the buildx builder.
#   * up — on by default: `docker compose up <target>` runs the integrate
#     service with compose-runtime semantics (entrypoint, network, volumes,
#     testcontainers shadows). --no-up stops after the build; `--bake --no-up`
#     is the envelope — the test runs inside the bake target's RUN, bake's
#     exit code is the verdict, and output stays `type=cacheonly`.
# The capability flags (--with-*) collect host facilities into the sandbox over
# docker-bridge.nu's bridge.

use tools.nu [run-docker run-docker-compose run-live run-mise-live mise-bin compose-stub note]
use compose.nu [compose-vrun compose-vup compose-slug project-dir compose-project]
use docker-bridge.nu

# Pure (so integrate_test.nu covers it without docker): axis flags → plan.
# Single-valued build axis defaulting to `compose`.
export def resolve-plan [flags: record]: nothing -> record {
	let picks = [
		(if ($flags.bake? | default false) { "bake" })
		(if ($flags.depot? | default false) { "depot" })
		(if ($flags.no_build? | default false) { "none" })
	] | compact
	if ($picks | length) > 1 {
		error make {msg: $"integrate: build axis is single-valued; got conflicting flags → (($picks | str join ', ')). Pick one of --bake / --depot / --no-build."}
	}
	{
		build: ($picks | get 0? | default "compose")  # compose | bake | depot | none
		up: (not ($flags.no_up? | default false))
		# --with-buildx ⇒ --with-docker: the injected builder is only reachable
		# through the bridged daemon (the builder ⇒ socat invariant).
		docker: (($flags.with_docker? | default false) or ($flags.with_buildx? | default false))
		buildx: ($flags.with_buildx? | default false)
		kube: ($flags.with_kube? | default false)
		testcontainers: ($flags.with_testcontainers? | default false)
		host_env: ($flags.with_host_env? | default false)
	}
}

export def bake-build [plan: record]: nothing -> bool {
	$plan.build in ["bake" "depot"]
}

# The session is the transport for TESTCONTAINERS_HOST_OVERRIDE and the
# host.env projection, so a runtime that never bakes can still need one.
export def wants-session [plan: record]: nothing -> bool {
	(bake-build $plan) or $plan.host_env or $plan.testcontainers
}

# Drop buildx-bake-only flags from a `compose up` passthrough: a cache-strip
# (`--set *.cache-to=`) belongs to the bake, so a non-bake `up` inheriting it
# from the CI/bake command would die on compose's "unknown flag: --set".
# Compose-valid args (--scale, -d, service overrides) ride through. Value
# flags consume their value token (both `--set X` and `--set=X` forms).
export def strip-bake-flags [args: list<string>]: nothing -> list<string> {
	let value_flags = ["--set" "--allow" "--call" "--metadata-file"]
	mut out = []
	mut i = 0
	let n = ($args | length)
	while $i < $n {
		let a = ($args | get $i)
		if ($value_flags | any {|f| $a == $f }) {
			$i = $i + 2  # skip flag and its separate value token
		} else if ($value_flags | any {|f| $a | str starts-with $"($f)=" }) {
			$i = $i + 1  # `--flag=value` is a single token
		} else {
			$out = ($out | append $a)
			$i = $i + 1
		}
	}
	$out
}

# Exporting a cache needs credentials for its registry, which a developer's
# machine has not got, and a failed export fails the build; so only CI, or a
# run holding a depot token, writes the cache unless CACHE_TO overrides it.
export def exports-cache [vars: record]: nothing -> bool {
	let explicit = ($vars.CACHE_TO? | default "")
	if ($explicit | is-not-empty) {
		match $explicit {
			"true" => true
			"false" => false
			_ => { error make {msg: $"integrate: CACHE_TO must be true or false, got '($explicit)'"} }
		}
	} else {
		(($vars.CI? | default "") == "true") or ($vars.DEPOT_TOKEN? | default "" | is-not-empty)
	}
}

export def imports-cache [vars: record]: nothing -> bool {
	let explicit = ($vars.CACHE_FROM? | default "")
	if ($explicit | is-not-empty) {
		match $explicit {
			"true" => true
			"false" => false
			_ => { error make {msg: $"integrate: CACHE_FROM must be true or false, got '($explicit)'"} }
		}
	} else {
		true
	}
}

export def parse-targets [target: string]: nothing -> list<string> {
	let targets = ($target | split row "," | where ($it | is-not-empty))
	if ($targets | is-empty) {
		error make {msg: "integrate: --target must name at least one target"}
	}
	$targets
}

export def target-batches [targets: list<string>, jobs: int]: nothing -> list {
	if $jobs < 1 { error make {msg: "integrate: --jobs must be positive"} }
	$targets | chunks $jobs
}

export def validate-targets [plan: record, targets: list<string>] {
	if (not (bake-build $plan)) and ($targets | length) > 1 {
		error make {msg: $"multi-target --target only supported with a bake build; got ($targets | length) targets in compose mode"}
	}
	if $plan.up and ($targets | length) > 1 {
		error make {msg: $"multi-target --target requires --no-up; got ($targets | length) targets with compose up enabled"}
	}
}

# Caller env var wins over the session-derived fallback when set non-empty.
def env-or [name: string, fallback: string]: nothing -> string {
	let v = ($env | get --optional $name | default "")
	if ($v | is-empty) { $fallback } else { $v }
}

# Down the stack a previous run of THIS project left behind. The
# compose-stamped `integrate` service label marks a stack as sayt's; the
# project name scopes it to this checkout: a sibling worktree's run carries
# the same label under a name of its own, and `down -v` takes volumes, which
# a stopped stack holds exactly as a running one does — a failed run leaves
# its containers for inspection. An unreapable leftover costs a named
# command; reaping someone else's costs their data.
def reap-integrate-stacks [] {
	let names = (do { ^docker ps -a --filter label=com.docker.compose.service=integrate --format '{{.Label "com.docker.compose.project"}}' } | complete)
	# The name compose will actually use here: an explicit override, or the
	# basename of the project directory it derives by default. Not the name this
	# checkout could publish — a worktree that has not published one shares the
	# main checkout's, and the reap must scope to the stack this run will touch.
	let override = ($env.COMPOSE_PROJECT_NAME? | default "" | str trim)
	# docker reports the label in compose's normalized form, so an override
	# compared verbatim — uppercase, say — matches nothing.
	let mine = if ($override | is-empty) { compose-slug (project-dir | path basename) } else { compose-slug $override }
	# An empty name matches nothing, so every stack would read as another run's —
	# this one's included, which is the stack the reap exists to clear.
	if ($mine | is-empty) {
		error make {msg: $"no compose project name for (project-dir): its basename normalizes to nothing"}
	}
	# A container carrying the label with no project label yields an empty name,
	# and `-p ''` is not a project.
	for n in ($names.stdout | lines | each { |l| $l | str trim } | where { |l| $l | is-not-empty } | uniq) {
		if $n != $mine {
			note $"sayt: leaving compose project '($n)' alone — not this run's; `docker compose -p ($n) down -v` clears it"
			continue
		}
		note $"sayt: tearing down leftover compose project '($n)'"
		do { ^(mise-bin) tool-stub (compose-stub) -p $n down -v --timeout 0 --remove-orphans } | complete | ignore
	}
}

# Tear down the docker bridge (a no-op on a null session) and abort with the
# red failure verdict and the build's exit code.
def close-and-fail [session: any, code: int] {
	docker-bridge down $session
	print -e $"(ansi red_bold)integrate ✗ failed(ansi reset)"
	exit $code
}

export def --wrapped main [
	--target: string = "integrate" # Comma separated list of compose services/bake targets. Sometimes your services hit buildkit 4mb grpc cap, and you can sidestep it by feeding multiple targets.
	--jobs: int = 2    # Maximum bake targets per batch; independent test envelopes keep separate stacks.
	--no-cache        # Build without cache
	--no-cache-from   # Suppress cache-from import, outer + inner; escape hatch for runs without registry auth.
	--no-cache-to     # Suppress cache-to export, outer + inner; escape hatch for runs without registry auth.
	--progress: string = "auto" # Progress output (auto/plain/tty)
	--bake            # build via `docker buildx bake` (build axis)
	--depot           # bake with DEPOT_* in the session so the inner bake runs `depot bake` (build axis; needs DEPOT_PROJECT_ID). The outer command is the same `docker buildx bake` as --bake.
	--no-build        # skip build; `compose up --no-build` (images must pre-exist)
	--no-up           # stop after the build (don't compose up). `--bake --no-up` = the envelope: the test runs in the bake RUN and bake's exit code is the verdict.
	--with-docker     # a build RUN gets the host daemon over the docker bridge (socat tcp) — ability to run containers
	--docker-bridge-port: int = 0  # force the docker bridge onto this port (0 = kernel-assigned)
	--with-buildx     # inject the host buildx builder into a build RUN — ability to bake (implies --with-docker)
	--with-kube       # collect host kubeconfig into the sandbox (KUBECONFIG_DATA)
	--with-testcontainers  # provision testcontainers: reachable daemon + host override
	--with-host-env   # compose path: graph env-sources HOST_ENV → open a docker bridge
	--builder: string # names the buildx builder to inject (--with-buildx) and/or drive the outer bake
	...args           # Additional flags passed to compose up or bake
] {
	let args = ($args | each { |a| $a | into string })
	let no_cache_from = ($no_cache_from or not (imports-cache $env))
	let no_cache_to = ($no_cache_to or not (exports-cache $env))
	let plan = (resolve-plan {
		bake: $bake
		depot: $depot
		no_build: $no_build
		no_up: $no_up
		with_docker: $with_docker
		with_buildx: $with_buildx
		with_kube: $with_kube
		with_testcontainers: $with_testcontainers
		with_host_env: $with_host_env
	})
	let is_bake = (bake-build $plan)
	let targets = (parse-targets $target)
	let batches = (target-batches $targets $jobs)
	validate-targets $plan $targets
	# ...args go to the mode's primary tool: bake in bake modes, compose up in
	# compose mode. A dual-phase bake's compose up is fully sayt-driven.
	let raw_args = if ($args | length) > 0 and ($args | first) == "--" { $args | skip 1 } else { $args }
	# Bake routes raw_args to the bake (below); compose up gets nothing. Non-bake
	# forwards to compose up, minus bake-only flags (see strip-bake-flags).
	let up_args = if $is_bake { [] } else { (strip-bake-flags $raw_args) }
	reap-integrate-stacks
	# integrate owns bridge policy, uniformly for both transports: the plan
	# drives one bridge up whether the test rides a bake RUN or the compose
	# runtime. The RUN's daemon (--with-docker) and builder (--with-buildx,
	# named by --builder) are explicit; auth rides every bridge;
	# gha/depot/frontend auto-forward from host env. The compose transport
	# (--with-host-env) always bridges and carries kube — host.env consumers
	# expect both; a bake --up fall-through's compose up reuses the session.
	let bridge_builder = if $plan.buildx {
		if ($builder | is-empty) { docker-bridge current-builder } else { $builder }
	} else { "" }
	let want_gha = ("ACTIONS_RESULTS_URL" in $env) and ("ACTIONS_RUNTIME_TOKEN" in $env)
	# depot: the --depot axis, or an ambient DEPOT_TOKEN (the depot CI action
	# sets it to route the inner bake to depot).
	let want_depot = ($plan.build == "depot") or ($env.DEPOT_TOKEN? | default "" | is-not-empty)
	let want_frontend = ($env.BUILDKIT_SYNTAX? | default "" | is-not-empty)
	let session = if (wants-session $plan) {
		(docker-bridge up
			--auth
			--socat=($plan.docker or $plan.host_env)
			--port $docker_bridge_port
			--builder $bridge_builder
			--gha=$want_gha
			--depot=$want_depot
			--frontend=$want_frontend
			--kube=($plan.kube or (not $is_bake))
			--testcontainers=($plan.testcontainers))
	} else { null }
	# The inner-facing flag exports both transports feed to bayt's env-sourced
	# secrets (inject declares them on every consumer): the bake path spreads
	# them into the bake env; the compose path needs them at compose-up, where
	# strict env-sourced secrets fail on unset vars.
	let sayt_env = {
		# The inner bake's do-script reads these as `${VAR:+--set ...}`; the
		# outer's equivalent strip is applied as bake args below.
		SAYT_NO_CACHE: (if $no_cache { "1" } else { "" }),
		SAYT_NO_CACHE_FROM: (if $no_cache_from { "1" } else { "" }),
		SAYT_NO_CACHE_TO: (if $no_cache_to { "1" } else { "" }),
		BAYT_IMAGE_TAG: ($env.BAYT_IMAGE_TAG? | default ""),
		BAYT_PULL_POLICY: ($env.BAYT_PULL_POLICY? | default ""),
		# A bkid runner names its inner stack `<this>_<check>` (sayt.ci): read,
		# never exported, so a caller's own COMPOSE_PROJECT_NAME wins. Only a bake
		# runs a runner; elsewhere it is empty, and a runner refuses to start.
		BKID_PROJECT: (if $is_bake { compose-project } else { "" }),
	}
	if $is_bake {
		# The bake env spreads the bridge session ABI as a unit — DOCKER_HOST_TCP,
		# DOCKER_AUTH_CONFIG, BUILDX_*, CACHE_SCOPE*, KUBECONFIG_DATA,
		# TESTCONTAINERS_HOST_OVERRIDE, DEPOT_*, BUILDKIT_SYNTAX — which bayt's inject
		# step materializes as /run/secrets/<x> files in the inner sandbox. Only the
		# vars below are computed here; HOST_ENV (the env-file projection) is
		# compose-path only, never a bake input.
		let session_env = $session.env

		let tmpdir = (mktemp -t -d)
		let flat_compose = $"($tmpdir)/compose.yaml"

		# Invocation-local vars merged over the session ABI. DOCKER_HOST_TCP
		# (not DOCKER_HOST) stays from the session: the sandbox's inject body extracts
		# it into $DOCKER_HOST — setting DOCKER_HOST here would point the outer bake CLI
		# at a VM-only tcp endpoint.
		let local_env = {
			# A caller can route the inner builder elsewhere (e.g. depot's
			# ~/.docker/buildx/instances/depot_<proj>) without touching --builder; the
			# instance file's "Endpoint" is pre-rewritten to the socat tcp endpoint so
			# the sandbox's context-less buildx can resolve it.
			BUILDX_INSTANCE: (env-or "BUILDX_INSTANCE" $session_env.BUILDX_INSTANCE),
			BUILDX_BUILDER: (env-or "BUILDX_BUILDER" $session_env.BUILDX_BUILDER),
			DEPOT_DISABLE_OTEL: "1",
			BUILDX_NO_DEFAULT_ATTESTATIONS: "1",
			# SOURCE_DATE_EPOCH pins manifest timestamps (stable digests);
			# BUILDX_BAKE_ENTITLEMENTS_FS clears the fs-read block for the /tmp flat
			# compose's out-of-dir contexts. It is the whole grant, so the bake
			# needs no git checkout to name a root; an act replay's context has none.
			SOURCE_DATE_EPOCH: "0",
			BUILDX_BAKE_ENTITLEMENTS_FS: "0",
		}
		let bake_exit = with-env ($session_env | merge $sayt_env | merge $local_env) {
			# Flatten the compose graph before bake: compose's include resolution
			# dedupes services that appear in multiple included files (e.g. shared
			# bayt-runtime-stub); bake otherwise errors with "services.X conflicts
			# with imported resource". --profile "*": root aliases are profile-gated
			# (gen_compose compose.root); without it they drop out of the flat file
			# and bake fails to find the target.
			let cfg_exit = (run-mise-live tool-stub (compose-stub) --profile "*" config -o $flat_compose)
			if $cfg_exit != 0 {
				print -e $"compose config exited ($cfg_exit)"
				$cfg_exit
			} else {
				let builder_args = if ($builder | is-empty) { [] } else { ["--builder", $builder] }
				# --no-cache: also strip the compose x-bake.cache-from /
				# cache-to refs at the outer level. `--no-cache` alone tells
				# buildkit "don't use cached layers" but it still configures
				# the registry importer for cache-from, which 401s on
				# unauthenticated repros. The SAYT_NO_CACHE env above does
				# the same suppression for the inner bake.
				let no_cache_args = if $no_cache {
					["--no-cache", "--set", "*.cache-from=", "--set", "*.cache-to="]
				} else { [] }
				# Outer keeps cache-from/cache-to (reads + memoizes on its local
				# builder) unless --no-cache-from / --no-cache-to is set (local runs
				# with no registry auth).
				let no_cache_from_args = if $no_cache_from { ["--set", "*.cache-from="] } else { [] }
				let no_cache_to_args = if $no_cache_to { ["--set", "*.cache-to="] } else { [] }
				# Frontend selection, per invocation: the built-in frontend
				# delegates to the image named by the BUILDKIT_SYNTAX
				# build-arg. The arg must be ABSENT (not empty) when
				# unpinned — an empty value fails the build with "invalid
				# reference format" — hence a conditional --set instead of
				# a generated compose arg with an empty default.
				let syntax_args = if ($session_env.BUILDKIT_SYNTAX | is-empty) { [] } else {
					["--set", $"*.args.BUILDKIT_SYNTAX=($session_env.BUILDKIT_SYNTAX)"]
				}
				# --up loads images (type=docker) for the compose up below; --no-up
				# is the envelope — the test is the bake RUN itself, so cacheonly.
				let output_set = if $plan.up { ["--set", "*.output=type=docker"] } else { ["--set", "*.output=type=cacheonly"] }
				let bake_args = ($builder_args ++ $syntax_args ++ [
					"-f", $flat_compose,
					"--progress", $progress
				] ++ $output_set ++ $no_cache_args ++ $no_cache_from_args ++ $no_cache_to_args) ++ $raw_args
				# Load-bearing ordering: the flatten above interpolated
				# ${CACHE_SCOPE} into the x-bake refs with the OUTER value;
				# bayt's env-sourced cache_scope secret resolves HERE, at
				# bake invocation, so this nested env hands the INNER scope
				# (caller INNER_CACHE_SCOPE wins, else the outer's) to the
				# sandbox without touching the outer refs.
				with-env {
					CACHE_SCOPE: (env-or "INNER_CACHE_SCOPE" $session_env.CACHE_SCOPE),
					CACHE_SCOPE_FALLBACK: (env-or "INNER_CACHE_SCOPE_FALLBACK" $session_env.CACHE_SCOPE_FALLBACK),
				} {
					mut result = 0
					for batch in $batches {
						$result = (run-live docker buildx bake ...$bake_args ...$batch)
						if $result != 0 { break }
					}
					$result
				}
			}
		}
		rm -rf $tmpdir

		if $bake_exit != 0 { close-and-fail $session $bake_exit }
		# Envelope: nothing was loaded to run.
		if not $plan.up {
			docker-bridge down $session
			note --stdout $"(ansi green_bold)integrate ✓ passed(ansi reset)"
			return
		}
		# --up: images are loaded; fall through to run them (compose up
		# --no-build) on the still-open session.
		note $"(ansi green_bold)bake ✓(ansi reset) — running compose up against the loaded images"
	}

	# `compose` builds the graph; `none` and a bake/depot --up fall-through both
	# run pre-existing images (bake loaded them above).
	let compose_build_flag = if $plan.build == "compose" { "--build" } else { "--no-build" }
	let compose_target = ($targets | get 0? | default $target)

	# --no-up here (non-bake): build only, don't run. `none --no-up` is a no-op.
	if not $plan.up {
		if $plan.build == "compose" {
			let build_exit = with-env ({BUILDX_NO_DEFAULT_ATTESTATIONS: "1"} | merge $sayt_env) {
				compose-vrun --session=$session build --progress $progress $compose_target ...$raw_args
			}
			if $build_exit != 0 { close-and-fail $session $build_exit }
		}
		docker-bridge down $session
		note --stdout $"(ansi green_bold)integrate ✓ built(ansi reset) (--no-up)"
		return
	}

	# Clean slate: remove any leftover containers from previous runs.
	run-docker-compose down -v --timeout 0 --remove-orphans

	# Disable buildkit's default provenance + SBOM attestations: they
	# embed wall-clock timestamps in image manifests, drifting digests
	# across runs. For chained bayt targets (one FROMs another), that
	# drift cascades into cache misses on downstream RUNs.
	let exit_code = with-env ({BUILDX_NO_DEFAULT_ATTESTATIONS: "1"} | merge $sayt_env) {
		let build_exit = if $no_cache and ($plan.build == "compose") {
			compose-vrun --session=$session build --no-cache $compose_target
		} else { 0 }
		# `compose up` has no --progress flag (only `compose build`
		# does); when --no-cache is set, the build above already
		# honored $progress.
		if $build_exit != 0 { $build_exit } else {
			compose-vup --session=$session $compose_target --abort-on-container-failure --exit-code-from $compose_target --force-recreate $compose_build_flag --renew-anon-volumes --remove-orphans --attach-dependencies ...$up_args
		}
	}
	docker-bridge down $session

	# Explicit pass/fail verdict. `compose up --exit-code-from` always
	# emits a red "Aborting on container exit..." right before stop —
	# even on success it reads like a failure. The verdict line overrides.
	# Cleanup only on success — keep containers for inspection on failure.
	# `do | complete` instead of compose-vrun so the verdict still prints
	# if the cleanup itself fails.
	if $exit_code == 0 {
		let cleanup = (do { ^(mise-bin) tool-stub (compose-stub) down -v --timeout 0 --remove-orphans } | complete)
		note --stdout $"(ansi green_bold)integrate ✓ passed(ansi reset)"
		if $cleanup.exit_code != 0 {
			print -e $"(ansi yellow_bold)cleanup warning(ansi reset): `docker compose down` exited ($cleanup.exit_code) — run 'docker compose down -v' manually if containers persist."
		}
	} else {
		print -e $"(ansi red_bold)integrate ✗ failed(ansi reset) — containers left for inspection; run 'docker compose logs' or 'docker compose down -v' when done \(the next sayt integrate cleans them up automatically\)."
		exit $exit_code
	}
}
