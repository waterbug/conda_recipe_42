# conda_recipe_42

A [conda-build](https://docs.conda.io/projects/conda-build/) recipe that packages the
[**42** spacecraft attitude & orbit dynamics simulator](https://github.com/ericstoneking/42)
by Eric Stoneking (NASA GSFC) for Linux.

This repo does **not** contain the upstream `42` C source — only the recipe
(`meta.yaml`, `build.sh`). conda-build clones `42` from upstream at build time, from a
**pinned commit**.

## Status

Linux-only (`skip: True  # [win]`). Builds against conda-forge with `gcc`/`gxx`. Headless
sim and GUI both verified on iter-18. Current package: **`42-2026.07.24`**, build 0.

**Versioning:** upstream publishes no tags or releases, so the package version is the
**commit date of the pinned `git_rev`** (`2026.07.24`). To move to newer upstream source,
bump `git_rev` and the version *together* and reset the build number — see the comments
in `recipe/meta.yaml`. See [`CLAUDE.md`](CLAUDE.md) for the
full architectural rationale and the iteration history.

**2026-08-08:** the recipe had stopped building, with no change on our side — conda-forge
split the GL stack into runtime and `-devel` packages, and `mesalib` became a metapackage
shipping no files, so `GL/gl.h` vanished from the build environment. Fixed by adding
`libgl-devel`, `libglx-devel` and `libopengl-devel` to `host:`. The now-obsolete
`42init.c` source patch was dropped at the same time (upstream removed `fscanf` from that
file entirely). See iteration 18 in `CLAUDE.md`.

## Install

Build the recipe locally, then install from the `local` channel:

```bash
conda build /absolute/path/to/recipe          # NOTE: absolute path; see CLAUDE.md
conda create -n 42-sim -c local -c conda-forge 42
conda activate 42-sim
```

(`conda build recipe/` with a relative path sometimes fails with a misleading
`No valid recipes found` — use an absolute path.)

## Running

The package installs two entry points:

| Command | What it does |
| --- | --- |
| `42`     | The real ELF. Must be invoked from a directory that contains `InOut/Inp_Sim.txt` (and the `Kit/`, `Model/`, `World/` data). Fails otherwise — 42 reads everything relative to CWD. |
| `42-run` | Wrapper. Picks a sane CWD and execs `42`. Recommended for normal use. |

`42-run` policy (see `recipe/build.sh` for the rationale):

1. If your current directory already contains `InOut/Inp_Sim.txt`, run there as-is.
   Lets you keep multiple independent working dirs.
2. Otherwise use a per-user, writable data home: `$FORTY_TWO_HOME`
   (default `~/42_home`), seeded **once** from the packaged read-only template
   (`${CONDA_PREFIX}/share/42`) with `cp -n` so your edited inputs and prior sim
   output are never clobbered on re-runs.

Override the data home explicitly:

```bash
FORTY_TWO_HOME=/path/to/my/case 42-run
```

## What the recipe ships

```
${CONDA_PREFIX}/bin/42                     # the real ELF
${CONDA_PREFIX}/bin/42-run                 # wrapper (above)
${CONDA_PREFIX}/share/42/                  # InOut/, Demo/, Model/, World/, Docs/, Kit/Shaders/
${CONDA_PREFIX}/include/42/                # public headers (Include/, Kit/Include/)
```

`Kit/Shaders/` is part of the runtime install, not just a build asset — `LoadCamShaders()`
reads from `./Kit/Shaders/` and crashes the GUI at init if it's missing.

## Troubleshooting

- **`Error opening InOut/Inp_Sim.txt: No such file or directory`** — you ran the bare
  `42` from a directory without `InOut/`. Use `42-run` instead, or `cd` into a 42
  working dir first.
- **GUI segfaults inside `glutBitmapCharacter` / `DrawCamHUD`** — you're on a build
  older than iter-17. Rebuild from current `main`; the recipe vendors the `glkit.c` fix
  from [issue #188](https://github.com/ericstoneking/42/issues/188). (The companion
  `42init.c` fix from that issue was dropped in iter-18 — upstream has since replaced
  `fscanf` with `ScanLine` throughout that file, so the bug it addressed no longer
  exists.)

- **`fatal error: GL/gl.h: No such file or directory`** — your `host:` is missing
  `libgl-devel`. conda-forge moved the GL headers and the unversioned `lib*.so` link
  symlinks out of the runtime packages; `mesalib` alone is no longer enough.
- **`conda build recipe/` errors with "No valid recipes found"** — use an absolute
  path (`conda build /abs/path/recipe`).

## Repository layout

- `recipe/` — **the recipe** (`meta.yaml`, `build.sh`, plus `glkit.c.patched`, applied at
  build time). This is the single source of truth; edit these files directly.
- `CLAUDE.md` — engineering notes / iteration history for anyone (human or AI)
  working on the recipe itself.

  (Numbered per-iteration snapshots `<N>_build_sh_fixed.sh` were removed 2026-08-08 —
  they duplicated git and invited editing a snapshot rather than the live recipe. They
  remain in git history.)
- `non_working_stuff/`, `junk_home/` — historical scratch; ignore.

## Upstream

- **42 simulator:** https://github.com/ericstoneking/42
- **Patches vendored from:** https://github.com/ericstoneking/42/issues/188
  (`Source/42init.c` orphaned `%[\n]` scanf format; `Kit/Source/glkit.c` legacy
  `glBitmap` path crashing on modern Mesa).

## Maintainer

`waterbug` (Stephen Waterbury)

## License

The recipe metadata is MIT (see `LICENSE`). The upstream `42` source it packages
is in the public domain (US Government work, NASA Goddard).
