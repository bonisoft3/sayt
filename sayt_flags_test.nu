#!/usr/bin/env nu
# Tests for sayt.nu --install, --commit, and --global flags
# Run with: nu sayt_flags_test.nu

use std/assert

def main [] {
	print "Running sayt flags tests...\n"

	test_help_shows_install_flag
	test_help_shows_global_flag
	test_help_shows_commit_flag
	test_help_shows_platform_flag
	test_help_shows_verb_flag
	test_help_does_not_show_task_flag
	test_output_flags_reach_nested_processes
	test_multi_directory_flag
	test_bracket_and_comma_directories
	test_install_from_bracketed_cache_dir

	print "\nAll flags tests passed!"
}

def test_help_shows_install_flag [] {
	print "test --install flag appears in help..."
	let result = (nu sayt.nu --help)
	assert ($result | str contains "--install")
	assert ($result | str contains "local user")
}

def test_help_shows_global_flag [] {
	print "test --global flag appears in help..."
	let result = (nu sayt.nu --help)
	assert ($result | str contains "--global")
	assert ($result | str contains "all users")
}

def test_help_shows_commit_flag [] {
	print "test --commit flag appears in help..."
	let result = (nu sayt.nu --help)
	assert ($result | str contains "--commit")
	assert ($result | str contains "wrapper")
}

def test_help_shows_platform_flag [] {
	print "test --platform flag appears in help..."
	let result = (nu sayt.nu --help)
	assert ($result | str contains "--platform")
}

def test_help_shows_verb_flag [] {
	print "test --verb flag appears in help..."
	let result = (nu sayt.nu --help)
	assert ($result | str contains "--verb")
}

def test_help_does_not_show_task_flag [] {
	print "test --task flag is gone from help..."
	let result = (nu sayt.nu --help)
	assert (not ($result | str contains "--task")) "expected --task removed from help"
}

# integrate runs as nested processes (sayt, bayt-task, task-leaf, nu); the mode
# must be decided at the top, where stdout is still the caller's terminal.
def test_output_flags_reach_nested_processes [] {
	print "test -v/-q reach a nested script..."
	let dir = (mktemp -d -t sayt-flags.XXXXXX)
	'print $"($env.SAYT_VERBOSITY)|($env.SAYT_LOG_DIR? | default none)"' | save -f $"($dir)/probe.nu"
	let quiet = (nu sayt.nu -d $dir -q --script ./probe.nu | str trim | split row "|")
	assert equal $quiet.0 "quiet"
	assert ($quiet.1 | path exists) "quiet run has no log directory"
	let piped = (with-env {SAYT_VERBOSITY: ""} { hide-env -i CI; nu sayt.nu -d $dir --script ./probe.nu | str trim | split row "|" })
	assert equal $piped.0 "normal" "a piped run did not default to normal"
	let verbose = (nu sayt.nu -d $dir -v --script ./probe.nu | str trim | split row "|")
	assert equal $verbose.0 "verbose"
	let both = (do { nu sayt.nu -d $dir -q -v --script ./probe.nu } | complete)
	assert ($both.exit_code != 0) "-v -q together were accepted"
}

def test_multi_directory_flag [] {
	print "test -d accepts JSON array and comma-separated directories..."
	let root = (mktemp -d -t sayt-multi-d.XXXXXX)
	let d1 = ($root | path join "a")
	let d2 = ($root | path join "b")
	mkdir $d1 $d2
	"print A\n" | save -f ($d1 | path join "probe.nu")
	"print B\n" | save -f ($d2 | path join "probe.nu")
	let json_dirs = ([$d1 $d2] | to json -r)
	let out_json = (nu sayt.nu -d $json_dirs -q --script ./probe.nu | lines)
	assert equal $out_json ["A" "B"]
	let csv_dirs = $"($d1),($d2)"
	let out_csv = (nu sayt.nu -d $csv_dirs -q --script ./probe.nu | lines)
	assert equal $out_csv ["A" "B"]
	let global_only = (do { nu sayt.nu -d $csv_dirs -q --global } | complete)
	assert ($global_only.exit_code != 0) "expected --global to be forwarded and rejected without --install"
	assert ($global_only.stderr | str contains "--global requires --install")
	rm -rf $root
}

def test_bracket_and_comma_directories [] {
	print "test -d handles [locale] and comma-containing directory names..."
	let root = (mktemp -d -t sayt-bracket-d.XXXXXX)
	let d_bracket = ($root | path join "[locale]")
	let d_comma = ($root | path join "a,b")
	mkdir $d_bracket $d_comma
	"print BRACKET\n" | save -f ($d_bracket | path join "probe.nu")
	"print COMMA\n" | save -f ($d_comma | path join "probe.nu")
	let single_b = (nu sayt.nu -d $d_bracket -q --script ./probe.nu | str trim)
	assert equal $single_b "BRACKET"
	let single_c = (nu sayt.nu -d $d_comma -q --script ./probe.nu | str trim)
	assert equal $single_c "COMMA"
	let both = (nu sayt.nu -d ([$d_bracket $d_comma] | to json -r) -q --script ./probe.nu | lines)
	assert equal $both ["BRACKET" "COMMA"]
	rm -rf $root
}

def test_install_from_bracketed_cache_dir [] {
	if $nu.os-info.name == "windows" { return }
	print "test --install locates sayt-* binary inside bracketed XDG_CACHE_HOME..."
	let root = (mktemp -d -t sayt-install.XXXXXX)
	let xdg = ($root | path join "[cache]")
	let home = ($root | path join "home")
	mkdir ($xdg | path join "sayt") $home
	"bin" | save ($xdg | path join "sayt" "sayt-macos-arm64")
	let r = (with-env {XDG_CACHE_HOME: $xdg, HOME: $home} { do { nu sayt.nu --install } | complete })
	assert equal $r.exit_code 0 $r.stderr
	assert (($home | path join ".local" "bin" "sayt") | path exists)
	rm -rf $root
}
