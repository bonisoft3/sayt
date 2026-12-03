# vscode.nu — VS Code tasks.json task runner
use tools.nu [run-cue run-mise quote-nu-arg]

const _self_dir = (path self | path dirname)

def vtr-split-task [task: record]: nothing -> record {
  let cmd_tokens = if (not ($task.cmd | path exists)) and ($task.cmd | str contains ' ') { $task.cmd | split row ' ' | where $it != "" } else { [ $task.cmd ] }
  let base_args = if ($task.args | describe | str contains "list") { $task.args } else { [ $task.args ] }
  { cmd: $cmd_tokens, args: ($base_args | flatten | each { into string }) }
}

# Resolve the cwd from a task record, expanding ${workspaceFolder} to $env.PWD.
# `cwd` in vscode tasks.json is meant for the VSCode UI's terminal launch and is
# expressed relative to the workspace root. When sayt invokes the same task from
# the project subdir (e.g. `cd guis/web && just build`), substituting PWD doubles
# the path (`guis/web/guis/web`). If the resolved path doesn't exist, return
# null — the cwd was never sayt's concern, only vscode's.
def vtr-resolve-cwd [task: record] {
  if ("cwd" not-in ($task | columns)) {
    return null
  }
  let resolved = ($task.cwd | str replace '${workspaceFolder}' $env.PWD)
  if ($resolved | path exists) { $resolved } else { null }
}

export def fallback-cmd [cmd_tokens: list<string>, args: list<string> = []]: nothing -> string {
  let all = ([...$cmd_tokens ...$args] | each { |a| $a | into string })
  let ident_prefix = ($all | take while { |t| $t =~ '^[A-Za-z_][A-Za-z0-9_-]*$' })
  let min_words = ($cmd_tokens | take while { |t| $t =~ '^[A-Za-z_][A-Za-z0-9_-]*$' } | length)
  let max_words = ($ident_prefix | length)
  let resolved_len = if $max_words == 0 {
    0
  } else {
    let matched = (1..$max_words | each { $in } | reverse | where { |k| (which --all ($ident_prefix | first $k | str join " ") | is-not-empty) } | get 0? | default 0)
    if $matched > $min_words { $matched } else if $min_words > 0 { $min_words } else { 1 }
  }
  let head = if $resolved_len == 0 {
    $"^(($all | first) | to nuon)"
  } else {
    $all | first $resolved_len | str join " "
  }
  let skip_n = if $resolved_len == 0 { 1 } else { $resolved_len }
  let tail = ($all | skip $skip_n | each { |a| quote-nu-arg $a })
  [$head ...$tail] | str join " "
}

def run-task [cmd_tokens: list<string>, args: list<string>, envs: record] {
  let argv = [...$cmd_tokens ...$args]
  let script = '
    let argv = ($env._SAYT_VTR_ARGV | from json)
    let envs = ($env._SAYT_VTR_ENVS | from json)
    let cmd = $env._SAYT_VTR_CMD
    hide-env _SAYT_VTR_ARGV _SAYT_VTR_ENVS _SAYT_VTR_CMD
    # Mise preserves inherited PATH order in children; active pins must lead it.
    let tools = (^$env.SAYT_MISE_BIN bin-paths --json | from json | each { |tool| $tool.path | path dirname } | uniq)
    $env.PATH = ($tools ++ $env.PATH | uniq)
    let found = (which --all ($argv | first) | where type == external | get 0?.path)
    if ($found | is-not-empty) {
      with-env $envs { ^$found ...($argv | skip 1) }
    } else {
      with-env $envs { ^$nu.current-exe -c $cmd }
    }
  '
  with-env {_SAYT_VTR_ARGV: ($argv | to json --raw), _SAYT_VTR_ENVS: ($envs | to json --raw), _SAYT_VTR_CMD: (fallback-cmd $cmd_tokens $args)} {
    run-mise exec -- $nu.current-exe -c $script
  }
}

export def --wrapped vtr [...args: string] {
  if (not (".vscode/tasks.json" | path exists)) {
    print -e "vscode tasks file not found at .vscode/tasks.json"
    exit -1
  }
  let label = if ($args | is-empty) { "build" } else { $args | first }
  let extra_args = $args | skip 1
  let script_dir = $_self_dir
  let platform = match $nu.os-info.name { "windows" => "windows", "macos" => "osx", _ => "linux" }
  let cue_result = (run-cue export -p vscode ($script_dir | path join "vscode.cue") ($script_dir | path join "vscode_runner.cue") .vscode/tasks.json -t $'label=($label)' -t $'platform=($platform)' --out json | from json)

  # Run dependency tasks first
  for dep in ($cue_result.deps? | default []) {
    let dep_cwd = vtr-resolve-cwd $dep
    let orig_pwd = $env.PWD
    if $dep_cwd != null {
      cd $dep_cwd
    }
    let dep_parts = vtr-split-task $dep
    run-task $dep_parts.cmd $dep_parts.args ($dep.env? | default {})
    cd $orig_pwd
  }

  # Run the main command
  let cmd_cwd = vtr-resolve-cwd $cue_result.command
  let orig_pwd = $env.PWD
  if $cmd_cwd != null {
    cd $cmd_cwd
  }
  let main_parts = vtr-split-task $cue_result.command
  run-task $main_parts.cmd ($main_parts.args | append $extra_args) ($cue_result.command.env? | default {})
  cd $orig_pwd
}
