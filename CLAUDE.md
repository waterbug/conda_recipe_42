# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this directory is

This is **not** an application source tree. It is a scratch/working directory for developing a
**conda-build recipe** (`meta.yaml` + `build.sh`) that packages the upstream **"42" spacecraft
attitude & orbit dynamics simulator** (https://github.com/ericstoneking/42, built from `git_rev: master`).

The deliverables produced here are meant to be copied into a conda recipe directory and built
with conda-build against the upstream `42` source — the upstream C source is *not* checked in here.

## Layout and file conventions

- Files are **iterations**, not modules. `build.sh` and `meta.yaml` candidates are versioned by a
  numeric prefix (`8_build_sh_fixed.sh`, `9_build_sh_fixed.sh`, `8_meta_yaml_fixed.txt`, ...).
  **The highest-numbered file is the latest/most-complete attempt** — start there.
- **Known-good recipe: `17_build_sh_fixed.sh` + `8_meta_yaml_fixed.txt`** (assembled in
  `recipe/`, maintainer `waterbug`, build number 5). Builds, packages, passes the recipe `test:`
  block, `conda create -n test-42 -c local 42` resolves cleanly, the headless core sim runs to
  completion, and **the GUI now actually runs on a real display** (verified: gets past
  `Done Initializing Cam Window` into the sim render loop without SIGSEGV). Iteration 17 = 15
  plus the real upstream-source fix from
  [issue #188](https://github.com/ericstoneking/42/issues/188): vendored, drop-in replacements
  for `Source/42init.c` (orphaned `%[\n]` scanf format → fscanf wrote through a garbage
  pointer; latent heap corruption) and `Kit/Source/glkit.c` (`DrawBitmapString`/`DrawString8x11`
  rewritten to walk the `Font8x11` bitmap with `GL_POINTS`, bypassing the legacy
  `glBitmap`/`glutBitmapCharacter` path that crashes inside modern Mesa 25.x). These ship in
  `recipe/` as `42init.c.patched` / `glkit.c.patched` and are `cp`'d over upstream sources in
  `build.sh` right after the nanosleep fix.
  - Iteration 14 was the prior known-good for headless; GUI was only-sometimes-broken before
    iter-17 made it reliable on a real display.
  - Iteration 15 added the `42-run` wrapper with a per-user writable data home
    (`$FORTY_TWO_HOME`, default `~/42_home`), seeded once from `${prefix}/share/42` with `cp -n`.
    Bare `42` still needs to be run from a CWD containing `InOut/Inp_Sim.txt`.
  - Iteration 16 was a *dead end*: tried setting `LIBGL_ALWAYS_SOFTWARE=1` in the wrapper to
    dodge the host-libgallium crash. Doesn't work — conda-forge `mesalib` ships **no DRI
    drivers / no llvmpipe / no swrast / no glvnd vendor configs**, so the env-var has nothing
    in-tree to fall back to and Mesa still loads the (crashing) host driver. iter-17 removed
    this knob; the issue-188 source patches make it unnecessary.
  - Iterations 9–13 are failed/abandoned attempts; **do not start from them**. In particular,
    iters 13's GL-symlink / single-provider / libglvnd-double-load theory was a *dead end* —
    the GUI crash was never a GL-linkage problem.
- `recipe/*.c.patched` are full-file replacements applied in `build.sh` (not unified diffs).
  They live in `recipe/` directly, **not in a subdirectory** — conda-build interprets
  subdirectories of the recipe dir as separate sub-recipes and bails with `No valid recipes
  found`. Naming convention is `<basename>.patched` so the original tree path is recoverable.
- `*.md` files are debugging narratives documenting a specific failure and its fix (e.g.
  `fix_for_42_nanosleep_bug.md`, `conda-42-fixed-prefix.md`). They contain multiple alternative
  approaches; treat them as history, not as the current answer.
- `non_working_stuff/` — earlier attempts kept for reference; assume broken.
- `junk_home/` — unrelated runtime/data files; not part of the packaging effort.

When asked to "fix the build" or "update the recipe", produce a *new* highest-numbered iteration
rather than editing an old one in place, consistent with the existing convention.

## Building / testing

There is no local build, lint, or test harness in this directory. Validation means running
conda-build with the candidate recipe, e.g.:

```bash
conda build /abs/path/to/recipe   # USE AN ABSOLUTE PATH (see quirk below)
conda create -n test-42 42        # smoke test the produced package
```

**Conda-build quirk:** `conda build recipe/` (relative path) sometimes fails with
`ValueError: No valid recipes found for input: ['recipe/']` even when `conda render recipe/`
parses the same dir cleanly. Workaround: pass an absolute path to `conda build`. Reproduced
during iter-17 work; cause not isolated.

The recipe's own `test:` block only checks `test -f $PREFIX/bin/42`, `which 42`, and `ldd` of the
binary (full GUI test needs an X display and is intentionally skipped).

## Architecture of the recipe (the actual "big picture")

The whole effort centers on adapting upstream `42`'s hand-written `Makefile` to a conda
build environment. Every iteration of `build.sh` is layering fixes for the same recurring problems:

1. **`nanosleep` implicit-declaration error** — upstream `Source/42exec.c` needs a POSIX feature
   test macro. Fix: prepend `#define _POSIX_C_SOURCE 200809L` to `Source/42exec.c` (idempotent
   `grep`-guarded `sed`).
2. **Host-header leak vs. conda sysroot (the hard one — see iter 9→12).** Upstream's Makefile
   linux branch hardcodes `CINC = -I /usr/include/` and `GLINC = -I /usr/include/GL/`, *and* the
   compile rule is `$(CC) $(CFLAGS) -c ...` where `CFLAGS` is the Makefile's own definition (it
   includes `-I $(INC)` for `Include/42.h`). Two failure modes result:
   - Leaving `-I /usr/include*` in pulls host glibc headers →
     `error: expected ',' or ';' before '__attribute_alloc_align__'`.
   - Passing `CFLAGS=...` on the `make` command line to inject conda flags *overrides* the whole
     line and drops `-I $(INC)` → `fatal error: 42.h: No such file or directory`.
   The working fix (iteration 12): inject a fresh `$(CONDA_CFLAGS)` token into the Makefile's
   `CFLAGS =` line via `sed`, feed conda's sysroot/include flags through that *new* variable on
   the `make` command line (so the Makefile's own `-I $(INC)` survives), **and** `sed`-strip every
   `-I /usr/include*` token from the Makefile. `LFLAGS` *is* safe to override on the command line
   (it is not built from compile-critical sub-parts).
3. **Modern Mesa libGL split** — conda's Mesa splits OpenGL across `libGLX`, `libOpenGL`,
   `libGLvnd` rather than a single `libGL`. `build.sh` creates the expected GL/X dev symlinks in
   `${PREFIX}/lib`. NOTE: upstream's *current* linux `LIBS` already ships the split link line
   (`-lglut -lGLU -lGLX -lOpenGL -lGL -lXxf86vm`); do **not** chase a libglvnd
   "single-provider / double-load" theory here — iteration 13 did and it was wrong (libglvnd is
   designed for legacy+split coexistence; it was never the cause of the GUI crash).
4. **Library path / rpath** — the build exports `LDFLAGS`/`LIBRARY_PATH`/`LD_LIBRARY_PATH` with
   `${PREFIX}/lib` and an rpath so the binary resolves GL libs at runtime.
5. **Runtime data completeness (the GUI crash, iter 14).** 42 reads asset files relative to its
   CWD at runtime. The GUI path `LoadCamShaders()` (`Source/42gl.c:5159`) does
   `FileToString("./Kit/Shaders/SunVtx.glsl",&buf,&len); …; free(buf);` — if the shader file is
   **missing**, `buf` is left invalid and `free()` aborts with `free(): invalid pointer`
   (SIGABRT) the moment the GUI starts; the headless sim is unaffected. The install step
   therefore MUST also copy **`Kit/Shaders/`** into `${PREFIX}/share/42`. (Only `./Kit/Shaders/`
   is referenced at runtime; `Kit/Include`/`Kit/Source` are build-time only.)
6. **Upstream GUI bugs surfacing under modern Mesa (iter 17, upstream issue #188).**
   After iter-14, the GUI still SIGSEGV'd on the first frame inside
   `/lib/x86_64-linux-gnu/libgallium-*` called from `glutBitmapCharacter` →
   `DrawBitmapString` → `DrawCamHUD`. Two upstream source bugs were the root cause:
   `Source/42init.c` has an orphaned `%[\n]` scanf format with no matching arg, causing
   `fscanf` to write through a garbage pointer (latent heap corruption, fires regardless of
   GUI), and `Kit/Source/glkit.c::DrawBitmapString`/`DrawString8x11` use the legacy
   `glBitmap` / `glutBitmapCharacter` path which crashes inside modern Mesa 25.x. The fix is
   *not* a Makefile patch — it requires replacing the C source files. `build.sh` `cp`s the
   patched files from `${RECIPE_DIR}/{42init,glkit}.c.patched` over the upstream sources
   after the nanosleep fix. **Do not try to fix this with `LIBGL_ALWAYS_SOFTWARE=1` or
   other env-var workarounds** — iter-16 attempted that and it was a dead end (conda-forge
   `mesalib` ships no DRI drivers, so there's no software-GL fallback to land on; the host
   driver still gets loaded).

Install step: `install` the `42` binary to `${PREFIX}/bin`, copy data dirs
(`InOut Demo Model World Docs` **and `Kit/Shaders`**) to `${PREFIX}/share/42`, copy headers to
`${PREFIX}/include/42`, and generate a `42-run` wrapper (iter 15) that picks a sane CWD:
either the user's current dir (if it already contains `InOut/Inp_Sim.txt`), or a per-user
writable data home (`$FORTY_TWO_HOME`, default `~/42_home`) seeded once with `cp -n` from
`${prefix}/share/42`. The wrapper then `exec`s the real binary. The bare `42` ELF stays at
`${PREFIX}/bin/42` so the recipe `test:` block keeps working.

`meta.yaml` correspondingly pins the full X11 + Mesa/GLX stack in `host`/`run`
(`freeglut`, `libglu`, `libglvnd`, `mesalib`, `libglx`, `xorg-libx*`, `xorg-libxxf86vm`);
`libglx` and `xorg-libxxf86vm` are the critical/non-obvious ones. Build is `skip: True  # [win]`.

When changing one of the problem areas above, check whether the corresponding `meta.yaml`
dependency and the Makefile-patching `sed` lines in `build.sh` both still agree.

To diagnose a `build.sh` failure, read the real compile/link command and the upstream `Makefile`
from the preserved conda work dir (`~/miniforge3/conda-bld/42_*/work/`) rather than reasoning
from memory — the upstream `Makefile` has changed over time (e.g. it now ships the modern split
GL link line itself), so assumptions from older `*.md` notes may be stale.

To diagnose a *runtime* crash, get a real backtrace instead of theorizing. There is no system
`gdb`; install it into the test env (`conda install -n test-42 gdb`), and on a real display run
`cd ~/42_home && conda run -n test-42 gdb -batch -ex run -ex "bt 40" --args 42` (under
`xvfb-run` if no display). The iter-14 and iter-17 fixes both came directly from gdb
backtraces; the four+ prior speculative GL iterations did not. Distinguish a package defect
from an environment artifact by reading *which library* faults: a fault in `./Source/*.c` or a
missing `./Kit/...` asset is ours to fix; a fault inside `/lib/.../libgallium-*` called from a
named upstream `./Source/*.c` or `./Kit/Source/*.c` frame is *also* ours to fix — the host
driver is the proximate cause but the trigger is upstream's legacy-GL or scanf bug (see iter-17
/ upstream issue #188). A host-Mesa fault with **no** upstream-source frame above it is the one
that's an environment artifact.
