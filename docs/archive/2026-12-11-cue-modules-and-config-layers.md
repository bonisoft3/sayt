---
type: decision
title: CUE modules per tree and layered sayt configuration
description: Every published tree is its own CUE module with the checkout replacing its dependencies, and sayt's configuration files become ordered layers folded as data under one schema step.
status: done
---

# CUE modules per tree and layered sayt configuration

Two changes that CUE 0.17 makes possible and that depend on each other only
loosely: the monorepo stops being one CUE module, and sayt's `.say.*` files
stop being peers that fail on conflict.

## Context

CUE 0.17 respects a nested `cue.mod` as a module boundary and reads
`cue.mod/local-module.cue`, which replaces a dependency with a directory
(`replaceWith: "../../plugins/bayt"`) for the main module only and is left out
of a published module.

Before it, the repository was one module, `bonisoft.org`, and a tree that is
also published (sayt, bayt, omnishell, mecha, pronto, each installed app)
imported its siblings as `bonisoft.org/plugins/<x>`. Its mirror needed a
second module declaration kept in `.mirror/cue.mod`, staged by Copybara, and
every import rewritten to `github.com/bonisoft3/<x>` on the way out. A data
file (`render_import.nuon`) existed only so that rewrite could reach an import
path bayt writes from nushell.

The same limit shaped sayt. A `.say.cue` could import only inside that one
namespace, so whatever a higher tool computed in CUE reached sayt as a
generated file in sayt's weakest syntax: pronto wrote `.say.yaml` with "do not
edit" over the one file a person edits to take a verb over, and gave people a
side channel (`pronto/config.cue`) instead.

## Decision

### One module per published tree

Each published tree holds its real `cue.mod/module.cue`, the one its mirror
publishes, and imports every other tree by its published path in both layouts.
`cue.mod/local-module.cue` replaces each requirement with the checkout's
directory. The root module `bonisoft.org` stays for what is not published; it
requires the five platform modules and replaces them the same way.

A mirror is then the tree as it is: Copybara leaves `local-module.cue` out and
rewrites no import. An app's `local-module.cue` is the checkout's own file as
`mise.local.toml` is, and pronto's `write.ts` writes the two together.

bayt's workspace is the set of modules a local replace links. From a
directory, the root is its nearest `cue.mod`, then each enclosing module that
replaces that one or that it replaces into (an app's `../../plugins/bayt`
makes it a member of the module two levels up). A nested module no replace links
is a workspace of its own, as before. A project's port salt is the nearest
`module.cue`, so it is the same in the monorepo and in the mirror.

### sayt's files are layers

sayt's configuration is one value, `say`, written in forms of increasing power.
They are read in a fixed order, lowest first:

| Layer | Form | Written by |
|---|---|---|
| `.say.json` | data | a generator |
| `.say.nu` | data, computed | a person |
| `.say.yaml`, `.say.yml`, `.say.toml` | data | a person |
| `.say.cue` and `config.cue` | CUE | a person, and sayt |

Between data layers a higher file's value replaces a lower one's: two structs
merge field by field, and a scalar, a list or `null` replaces whatever stood
there whole. That is JSON Merge Patch (RFC 7396) with one difference: `null`
stays in the data as a value, since the schema is what removes with it. The
fold is nushell's `merge deep --strategy overwrite`: each layer is read on its
own and laid over the one below, and the outcome is the lower layer of the next fold. Files
of the same row are peers and unify before they are laid over. Promoting the
lower layer to CUE defaults instead would unify two lists of equal length
element by element, and a command that left `use` out would keep the one
below.

The last step is the schema step: the folded data, concrete, unifies with
`config.cue` and with `.say.cue`. So `.say.cue` extends the schema. Its
concrete values are constraints the layers below cannot override, and its
defaults sit below them. Inside that step nothing has precedence, and the
recipe for a value another CUE file may change is the one `config.cue` already
uses: a `#MapAsList` entry carrying a default, which a peer or a layer below
modifies, removes with `null` or reorders with `priority`. A rule a data layer
states is concrete by then, so `.say.cue` cannot remove it; a data layer above
it can.

The schema meets only the folded data. A layer resolved through `config.cue`
before the next one would carry the schema's defaults (`jobs: *1 | int`) as
if it had stated them.

A project with one data layer loads as it does today, in one evaluation. Each
further data layer adds one small evaluation (about 20 ms).

The sugar fields keep their limit: a `lint.copy` in one layer and a
`lint.copies` in another are two fields to the fold and one to the schema, and
conflict there.

An explicit selector (`--config`, `SAYT_CONFIG`) still loads only the files it
names, which is how a Task leaf reads `.bayt/checks.yaml`.

### Generators write their own layer

pronto stops writing `.say.yaml` and writes the same projection as
`.say.json`, the lowest layer. The other `.say.*` files in a pronto app belong
to the person: a `.say.yaml` there changes or removes a generated rule by
naming it. sayt still discovers `.say.*` and nothing else, and the generator
owns the glue that places its output there. A sayt that predates the layers
reads `.say.json` as a peer, so an app that adds no file of its own loads the
same under both.

A `.say.yaml` pronto wrote earlier would now overrule every write. The web
writer removes it as it removes any file its last manifest lists and the
emission no longer does; the CLI writer keeps no manifest and refuses to run
while a `.say.yaml` carrying its banner stands. With that file deleted
and no `.say.json` yet, `sayt generate` has only its built-ins, so a CLI app
crosses over by running the writer once by hand.

## Measurements

On `apps/iris`, cue 0.18, a warm machine.

| What is evaluated | Time |
|---|---|
| The app's package as the root, any `-e` | 0.8–1.0 s |
| The same package behind an import, one cheap field | 0.13–0.21 s |
| The app's `say` behind an import | 0.37 s |
| `load-config` over a generated file, today | 0.08 s |
| `load-config` over a `.say.cue` importing the app's `say` | 0.47 s |
| The whole emission with every tree a nested module | 0.85 s, byte-identical |

CUE evaluates what is named on the command line whole and an imported package
only where it is referenced, per struct.

## Alternatives

- **`.say.cue` imports the app's package for `say`.** It works and reproduces
  `checks.yaml` exactly, at six times the load cost, paid by every sayt process
  of a run. A generated data layer costs nothing and keeps `generate` the only
  step that evaluates a program.
- **One unification of every file.** It has no order, so a person cannot
  change a generated value, only add beside it. CUE has one level of default
  per field and three parties want it: the schema, the generator and the
  person.
- **Folding in CUE, the lower layer promoted to defaults** (a struct as
  `*{…} | _`, anything else as `*v | _`). It replaces scalars and merges
  structs, and unifies lists of equal length instead of replacing them.
- **Resolving each layer through the schema before the next.** Measured
  wrong, above.
- **Freeing the schema's default slot** (`jobs?: int` with a computed
  fallback) so `.say.cue` could default every field. Refused: within the CUE
  layer the override hook is `#MapAsList`, and one idiom is easier to teach
  than two.
- **Reading the tools' own files (`tasks.json`, `compose.yaml`) into the same
  value.** Possible with `cue export -l`, and not a problem anyone has.
- **sayt reads `.bayt/say.yaml` itself.** It would tie sayt's loader to one
  generator's directory; `config_generation_test.nu` holds that sayt loads no
  generated file a project did not place.
- **Listing the apps in the root's `local-module.cue`** as the single
  membership signal. CUE loads every replacement when it expands the module
  graph, so a tree that carries the root module without those apps (a
  reference app's mirror, a test fixture) stops resolving.

## Not changed

- `say.self.version` stays the version authority. `cue.mod` pins the schema a
  `.say.cue` may import, and nothing holds the two together.
- `task-leaf.nu` keeps its settle loop: `generate` rewrites the file it was
  loaded from.
- `projectGates` stays in TypeScript: it derives one projection from another,
  and nothing reads it in CUE.
- `mise where` still locates a tree's Deno code; CUE modules do not reach it.
