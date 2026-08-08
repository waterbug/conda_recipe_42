# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this directory is

This is **not** an application source tree. It is a scratch/working directory for developing a
**conda-build recipe** (`meta.yaml` + `build.sh`) that packages the upstream **"42" spacecraft
attitude & orbit dynamics simulator** (https://github.com/ericstoneking/42, built from `git_rev: master`).

The deliverables produced here are meant to be copied into a conda recipe directory and built
with conda-build against the upstream `42` source — the upstream C source is *not* checked in here.

## Layout and file conventions

- **`recipe/` is the single source of truth.** Edit `recipe/build.sh` and
  `recipe/meta.yaml` directly; git tracks their history.
- *Historical note:* this directory used to carry numbered per-iteration snapshots
  (`8_build_sh_fixed.sh` … `18_build_sh_fixed.sh`, `*_meta_yaml_fixed.txt`) under a
  "highest number = current" convention. **Removed 2026-08-08.** They duplicated git for
  iterations 14+, and their real content — *why* each iteration did what it did, including
  the dead ends — is the narrative below, which is the part worth keeping. The convention
  was also a trap: it invited editing a snapshot rather than the file that actually builds.
  All of them remain in git history (`git show 3361acb:13_build_sh_fixed.sh`).
- **Known-good recipe: `recipe/` as committed** (maintainer `waterbug`, version
  `2026.07.24`, build number 0). Builds, packages, passes the recipe `test:`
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


## Iteration 18 (2026-08-08): repairing a recipe that had stopped building

The recipe built cleanly in May and failed in August with **no change on our side**.
Two independent causes, only one of which was the actual failure.

### 1. THE FAILURE: conda-forge split the GL packages into runtime and `-devel`

```
freeglut_std.h:143:13: fatal error: GL/gl.h: No such file or directory
```

`mesalib` is now a **pure metapackage that ships zero files**; `libgl`, `libglx` and
`libopengl` ship only their runtime sonames. The headers *and* the unversioned
`lib*.so` link-time symlinks moved to separate packages:

| package | provides |
|---|---|
| `libgl-devel` | `include/GL/gl.h`, `lib/libGL.so`, `gl.pc` |
| `libglx-devel` | `lib/libGLX.so`, `glx.pc` |
| `libopengl-devel` | `lib/libOpenGL.so`, `opengl.pc` |
| `libglvnd-devel` | `include/glvnd/*.h`, `lib/libGLdispatch.so` |

`host:` pinned the runtime packages, so the build env silently lost `GL/gl.h`. 42 itself
only includes `<GL/glut.h>` and `<GL/glu.h>`; the break comes through **freeglut's own**
`#include <GL/gl.h>`. `glu.h` was still satisfied by `libglu`, which is why only `gl.h`
was missing.

**Fix:** added `libgl-devel`, `libglx-devel`, `libopengl-devel` to `host:`.

**Consequence for Fix 3 in `build.sh` (the `link_if_missing` block):** it is now a no-op.
The iter-18 build log shows it created **zero** symlinks and all six libraries verified
`OK` straight from the devel packages. It is left in place as a harmless fallback, but
the devel packages are the real mechanism now — do not conclude from its presence that
the symlinks are hand-made.

### 2. LATENT: the `42init.c` full-file patch had gone stale — DROPPED

Not the cause of the failure (the build reached the GL error with it applied), but it
was silently reverting upstream work.

Upstream replaced `fscanf` with its own `ScanLine()` helper throughout `Source/42init.c`
(179c5a8 / 0f4749f, 2026-07-20). Current upstream calls `ScanLine` **450 times** and has
**zero** `fscanf` calls; the recipe's May snapshot has exactly the reverse. Copying the
snapshot over it reverted that refactor — a **1121-line** difference — and everything
else upstream had done to the file.

And the patch was **obsolete**: it existed to remove an orphaned `%[\n]` scanf format
whose missing `&newline` argument made `fscanf` write through a garbage pointer. With no
`fscanf` left in the file, the bug cannot occur.

**Fix:** dropped the patch, deleted `recipe/42init.c.patched`, and added a build-time
check that shouts if `fscanf` ever reappears in that file.

**`Kit/Source/glkit.c` is still required** and is unchanged. Upstream has *not* adopted
it: current `glkit.c` still calls `glutBitmapCharacter` (line 40) and `glBitmap`
throughout the `DrawBitmapString`/`DrawString8x11` paths. The snapshot post-dates
upstream's last change to that file and its diff is confined to those functions.

### Generalisable lesson

**Full-file replacements are silent when upstream moves underneath them.** A `.patched`
whole-file copy always applies cleanly, so nothing ever tells you it has gone stale — it
just quietly reverts whatever changed. A real diff would have conflicted loudly in July.
If a third patch is ever needed, prefer a diff.

### Verification performed

- `conda build` succeeds; package `42-1.0.0-h3fd9d12_7.conda`.
- Recipe `test:` block passes (it only checks `test -f`, `which`, `ldd` — weak).
- **Headless sim run to completion**: seeded a working dir from
  `${PREFIX}/share/42`, set `Graphics Front End? FALSE`, ran to `100% Complete at Time =
  10000.000`, exit 0, output `.42` files written.
- **GUI smoke test on an isolated Xvfb display** (`:77`/`:78`, so nothing appeared on the
  user's desktop): ran to the time cap without segfault, abort or `invalid pointer`, and
  **regenerated `InOut/PosN.42`** — proving the sim loop advanced with the GUI up rather
  than hanging at init.
  *Caveat:* Xvfb gives software GL (llvmpipe). The original iter-16/17 crash was inside
  the **host** Mesa driver, so this proves the build and the glkit patch are sound but is
  not a substitute for running the GUI on real hardware.

### Versioning and source pinning

**`git_rev` is pinned to a full commit hash, and `version` is that commit's date**
(currently `f5988756…` / `2026.07.24`). Bump the two together and reset `build/number`;
`recipe/meta.yaml` carries the procedure.

Why a date: upstream publishes **no tags and no releases** (`git tag` is empty), so there
is nothing else to key a version to. The previous hardcoded `1.0.0` said nothing about
what was inside — every build was `1.0.0` whatever commit it contained, so an installed
package could not be traced to a revision.

Why pinned: a date version on an unpinned rev would quietly start describing source it no
longer contains — the same silent-staleness that let a stale full-file patch revert
upstream's `42init.c` refactor for weeks (iteration 18 above). Pinning is also what makes
a green build stay green: with `git_rev: master` the recipe can break with no local
change at all.

And it cannot be automated away. conda-build *does* expose `GIT_FULL_HASH` in meta.yaml
Jinja at render time (verified — it renders the real HEAD), but **not** a commit date, and
`GIT_DESCRIBE_TAG` is unavailable without upstream tags. So a truthful date version
requires the pin; it cannot be derived from the source.

Version ordering was checked against conda's own `VersionOrder`: `1.0.0 < 2026.07.24`, so
existing installs see an upgrade rather than a downgrade, and dates sort correctly across
month and year boundaries (`2026.07.24` and `2026.7.24` compare equal, so leading zeros
are cosmetic).
