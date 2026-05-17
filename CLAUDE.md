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
- **Known-good recipe: `14_build_sh_fixed.sh` + `8_meta_yaml_fixed.txt`** (assembled in
  `recipe/`, maintainer `waterbug`). Builds, packages, passes the recipe `test:` block,
  `conda create -n test-42 -c local 42` resolves cleanly, the headless core sim runs to
  completion, and the GUI no longer aborts at init. Iteration 14 = iteration 12 plus the one
  real fix that mattered for the GUI: **install `Kit/Shaders/` into `${PREFIX}/share/42`**.
  - Iteration 12 was the prior known-good (builds + headless sim only).
  - Iterations 9–13 are failed/abandoned attempts; **do not start from them**. In particular,
    iters 13's GL-symlink / single-provider / libglvnd-double-load theory was a *dead end* —
    the GUI crash was never a GL-linkage problem.
  - **GUI caveat:** the GUI cannot be fully validated headlessly here. Under `xvfb-run` it now
    runs the render loop but then SIGSEGVs inside the *host* system Mesa
    (`/lib/x86_64-linux-gnu/libgallium-*`) via legacy `glutBitmapCharacter()`. That is an
    environment artifact (no `libgallium` in conda `mesalib` to override the host driver),
    **not a recipe defect**; validate the full GUI on a machine with a real display/GPU.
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
conda build <recipe-dir>          # recipe-dir contains the chosen meta.yaml + build.sh
conda create -n test-42 42        # smoke test the produced package
```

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

Install step: `install` the `42` binary to `${PREFIX}/bin`, copy data dirs
(`InOut Demo Model World Docs` **and `Kit/Shaders`**) to `${PREFIX}/share/42`, copy headers to
`${PREFIX}/include/42`, and generate a `42-run` wrapper that `cd`s into the data dir
(42 must run from a directory containing its `InOut` *and* `Kit/Shaders` data) before
`exec`-ing the real binary.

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
`gdb`; install it into the test env (`conda install -n test-42 gdb`), and for the GUI run under
a virtual display: `cd $PREFIX/share/42 && xvfb-run -a conda run -n test-42 gdb -batch -ex run
-ex bt --args 42`. The iter-14 fix came directly from the backtrace pointing at
`LoadCamShaders` → `free()`; the four prior speculative GL iterations did not. Distinguish a
package defect from an environment artifact by reading *which library* faults: a fault in
`./Source/*.c` or a missing `./Kit/...` asset is ours to fix; a fault inside the host
`/lib/x86_64-linux-gnu/libgallium-*` (system Mesa under Xvfb) is not.
