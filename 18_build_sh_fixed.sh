#!/bin/bash

set -ex

echo "=== Starting 42 build (iteration 17) ==="
echo "PREFIX=${PREFIX}"
echo "BUILD_PREFIX=${BUILD_PREFIX}"
echo "CONDA_BUILD_SYSROOT=${CONDA_BUILD_SYSROOT:-<unset>}"
echo "CC=${CC}"

make clean || true

# Fix 1: POSIX feature-test macro so nanosleep is declared.
echo "=== Fixing nanosleep declaration ==="
if ! grep -q "_POSIX_C_SOURCE" Source/42exec.c; then
    sed -i '1i#define _POSIX_C_SOURCE 200809L' Source/42exec.c
fi

# iter 17: apply upstream issue #188 patches.
# https://github.com/ericstoneking/42/issues/188
#
# Without these the GUI SIGSEGVs on the first frame inside the host system
# Mesa, called from glutBitmapCharacter -> DrawCamHUD (see iter-16 notes for
# the full backtrace). iter-16's LIBGL_ALWAYS_SOFTWARE=1 workaround failed
# because conda-forge's mesalib ships no DRI drivers / no llvmpipe, so Mesa
# still falls back to the (incompatible) host libgallium-*.
#
# Two upstream-source replacements were provided by @ex0atmospheric in issue
# #188. Only ONE is still applied:
#
#   1. Source/42init.c -- DROPPED 2026-08-08, obsolete.  It removed an orphaned
#      "%[\n]" scanf format specifier in the orbit-spline parser, whose missing
#      &newline arg made fscanf write through a garbage pointer.  Upstream has
#      since replaced fscanf with its own ScanLine() helper throughout that file
#      (179c5a8/0f4749f, 2026-07-20): current 42init.c contains *zero* fscanf
#      calls and zero "%[\n]", so the bug cannot occur.  Continuing to drop a
#      May snapshot on top of it silently reverted that refactor -- a 1121-line
#      difference -- along with everything else upstream had done to the file.
#      See the assertion below, which shouts if upstream ever reintroduces
#      fscanf there.
#
#   2. Kit/Source/glkit.c -- STILL REQUIRED.  Rewrites
#      DrawBitmapString/DrawString8x11 to walk the Font8x11 bitmap data with
#      GL_POINTS instead of glBitmap / glutBitmapCharacter, bypassing the
#      legacy GL path that crashes inside modern Mesa on conda libc.  Upstream
#      has NOT adopted this: current glkit.c still calls glutBitmapCharacter
#      and glBitmap in those functions.
#
# This rides along in recipe/ as <name>.c.patched (a full-file replacement, not
# a diff) since it came from the upstream issue as a drop-in replacement.
# It lives in recipe/ directly (not a subdir) because conda-build treats
# subdirectories of the recipe dir as separate sub-recipes.
#
# NOTE on full-file replacements generally: they are silent when upstream moves
# underneath them.  That is exactly what happened to the 42init.c one.  If a
# third patch is ever needed, prefer a real diff so a conflict is loud.
echo "=== Checking whether the dropped 42init.c patch is still unnecessary ==="
if grep -q 'fscanf' Source/42init.c; then
    echo "WARNING: upstream Source/42init.c contains fscanf again."
    echo "         The issue-188 orphaned-%[\\n] bug may have returned; see"
    echo "         https://github.com/ericstoneking/42/issues/188"
    grep -n 'fscanf' Source/42init.c | head
else
    echo "OK: no fscanf in Source/42init.c (upstream ScanLine refactor intact)"
fi

echo "=== Applying issue-188 source patches from ${RECIPE_DIR} ==="
for f in Kit/Source/glkit.c; do
    src="${RECIPE_DIR}/$(basename "$f").patched"
    if [ ! -f "$src" ]; then
        echo "ERROR: patched file missing: $src"
        exit 1
    fi
    cp "$src" "$f"
    echo "patched $f  ($(wc -c < "$f") bytes)"
done

# Fix 2: Honor the conda sysroot WITHOUT clobbering the Makefile's own CFLAGS.
#
# The compile rule is `$(CC) $(CFLAGS) -c ...` and the Makefile hardcodes
#   CFLAGS = -std=gnu11 ... -I $(INC) -I $(KITINC) -I $(KITSRC) ...
# Passing CFLAGS=... on the `make` command line OVERRIDES that whole line and
# drops `-I $(INC)` (=> "fatal error: 42.h: No such file or directory").
# Conversely, NOT injecting conda's flags means gcc never sees
# `--sysroot=$CONDA_BUILD_SYSROOT` and pulls host /usr/include/stdlib.h
# (=> "expected ',' or ';' before '__attribute_alloc_align__'").
#
# Solution: prepend a fresh `$(CONDA_CFLAGS)` token to the Makefile's CFLAGS
# definition and feed conda's sysroot/include flags through that NEW variable
# on the command line. The Makefile's own `-I $(INC)` etc. are preserved.
echo "=== Injecting CONDA_CFLAGS token into Makefile CFLAGS ==="
sed -i 's|^CFLAGS = -std=gnu11|CFLAGS = $(CONDA_CFLAGS) -std=gnu11|' Makefile
grep -nE '^CFLAGS =' Makefile

# Fix 2b: Upstream's linux branch hardcodes the host include dirs
#   CINC  = -I /usr/include/
#   GLINC = -I /usr/include/GL/
# Those force the host's glibc headers into a conda compile and re-trigger the
# "__attribute_alloc_align__" error even when --sysroot is supplied. Strip every
# "-I /usr/include..." token from the Makefile; the conda sysroot (via
# CONDA_CFLAGS) plus -I${PREFIX}/include[/GL] already provide system + GL headers.
echo "=== Stripping hardcoded -I /usr/include* from Makefile ==="
sed -i -E 's@-I[[:space:]]+/usr/include[^[:space:]]*@@g' Makefile
grep -nE 'CINC =|GLINC =|/usr/include' Makefile || echo "no /usr/include refs remain"

# Fix 3: GL dev symlinks. Modern conda Mesa ships split libraries
# (libGLX/libOpenGL/libGLvnd); upstream links `-lGL -lGLU -lGLX -lOpenGL
# -lXxf86vm`, which needs the unversioned .so dev symlinks present at
# link time and the runtime sonames present at run time.
echo "=== Creating GL/X dev symlinks in ${PREFIX}/lib ==="
ls -la ${PREFIX}/lib/*GL*.so* ${PREFIX}/lib/*Xxf86vm*.so* 2>/dev/null || true

link_if_missing() {
    # link_if_missing <target-soname> <linkname>
    local target="$1" linkname="$2"
    if [ ! -e "${PREFIX}/lib/${linkname}" ] && [ -e "${PREFIX}/lib/${target}" ]; then
        ln -sf "${target}" "${PREFIX}/lib/${linkname}"
        echo "linked ${linkname} -> ${target}"
    fi
}

# libGL.so.1 / libGL.so (fall back to libGLX if Mesa has no standalone libGL)
if [ ! -e "${PREFIX}/lib/libGL.so.1" ]; then
    for cand in libGL.so.1.7.0 libGL.so.1.2.0 libGLX.so.0; do
        link_if_missing "$cand" libGL.so.1 && break
    done
fi
link_if_missing libGL.so.1 libGL.so
[ -e "${PREFIX}/lib/libGL.so" ] || link_if_missing libGLX.so.0 libGL.so

# libGLX.so / libOpenGL.so / libXxf86vm.so dev symlinks
link_if_missing libGLX.so.0      libGLX.so
link_if_missing libGLX.so.0.0.0  libGLX.so.0
link_if_missing libGLX.so.0      libGLX.so
link_if_missing libOpenGL.so.0   libOpenGL.so
link_if_missing libOpenGL.so.0.0.0 libOpenGL.so.0
link_if_missing libOpenGL.so.0   libOpenGL.so
link_if_missing libXxf86vm.so.1.0.0 libXxf86vm.so.1
link_if_missing libXxf86vm.so.1  libXxf86vm.so

echo "=== Verifying link-time libraries ==="
for lib in libglut.so libGLU.so libGL.so libGLX.so libOpenGL.so libXxf86vm.so; do
    if [ -e "${PREFIX}/lib/$lib" ]; then
        echo "OK   $lib$( [ -L "${PREFIX}/lib/$lib" ] && echo "  -> $(readlink ${PREFIX}/lib/$lib)" )"
    else
        echo "MISS $lib"
        find ${PREFIX}/lib -name "$(echo $lib | sed 's/\.so.*//')*" 2>/dev/null | head -3
    fi
done

# Fix 4: Build. Override only the link-side LFLAGS (safe: not built from
# compile-critical sub-parts) and feed sysroot/includes via CONDA_CFLAGS.
echo "=== Building 42 ==="
make \
    CC="${CC}" \
    CONDA_CFLAGS="${CFLAGS} ${CPPFLAGS} -I${PREFIX}/include -I${PREFIX}/include/GL" \
    LFLAGS="-L${PREFIX}/lib -Wl,-rpath,${PREFIX}/lib -Wl,-rpath-link,${PREFIX}/lib ${LDFLAGS}" \
    -j${CPU_COUNT}

if [ ! -f 42 ]; then
    echo "ERROR: 42 executable not produced"
    ls -la
    ls -la Object/ 2>/dev/null || true
    exit 1
fi

echo "=== Built 42 ==="
ls -la 42
ldd 42 | head -30

# Install. 42 stays the real ELF at ${PREFIX}/bin/42 so the recipe test: block
# (`test -f`, `which 42`, `ldd`) keeps working; 42-run is the wrapper users run.
install -D -m 755 42 ${PREFIX}/bin/42

echo "=== Installing data files ==="
for dir in InOut Demo Model World Docs; do
    if [ -d "$dir" ]; then
        mkdir -p ${PREFIX}/share/42
        cp -r "$dir" ${PREFIX}/share/42/
    fi
done

# iter 14: install Kit/Shaders runtime assets. Without these, the GUI path
# (Graphics Front End? TRUE) calls FileToString("./Kit/Shaders/SunVtx.glsl",..)
# in LoadCamShaders() (Source/42gl.c); a missing file leaves ShaderText invalid
# and the subsequent free() aborts with "free(): invalid pointer" / SIGABRT.
# The 42-run wrapper makes Kit/Shaders the CWD-relative ./Kit/Shaders, so it
# must live alongside the other data dirs in the run directory.
# (Kit/Include and Kit/Source are build-time only, already handled below.)
if [ -d Kit/Shaders ]; then
    mkdir -p ${PREFIX}/share/42/Kit
    cp -r Kit/Shaders ${PREFIX}/share/42/Kit/
    echo "installed $(ls ${PREFIX}/share/42/Kit/Shaders | wc -l) shader files to share/42/Kit/Shaders"
else
    echo "ERROR: upstream Kit/Shaders not found in source tree"
    exit 1
fi

if [ -d Include ]; then
    mkdir -p ${PREFIX}/include/42
    cp -r Include/* ${PREFIX}/include/42/
fi
if [ -d Kit/Include ]; then
    mkdir -p ${PREFIX}/include/42/Kit
    cp -r Kit/Include/* ${PREFIX}/include/42/Kit/
fi

# iter 15: data-directory handling.
#
# Problem this fixes: 42 reads/writes its data files (InOut/, Model/, World/,
# Kit/Shaders/, ...) RELATIVE TO THE CURRENT WORKING DIRECTORY. The iter-14
# wrapper cd'd into ${CONDA_PREFIX}/share/42 and ran there, which (a) wrote sim
# output back into the read-only conda install tree, and (b) broke entirely if
# the user ran the bare `42` from an arbitrary directory ("cannot find
# InOut/Inp_Sim.txt"), or cd'd into the 42 *source* tree (picks up the wrong,
# build-polluted InOut/).
#
# iter-15 wrapper policy (chosen: run-in-place, else seed):
#   1. If the CWD already looks like a 42 run directory (./InOut/Inp_Sim.txt
#      present), run there as-is. Lets a user keep several independent working
#      dirs and just `cd` into the one they want.
#   2. Otherwise use a per-user, WRITABLE data home: $FORTY_TWO_HOME, default
#      ~/42_home. Seed it ONCE from the packaged read-only template
#      (${prefix}/share/42), using `cp -n` so a user's edited inputs or prior
#      sim output are never clobbered on subsequent runs. Then cd there.
#
# The install prefix is resolved from the wrapper's own location (not
# $CONDA_PREFIX) so it works whether or not the conda env is activated and
# whether invoked via PATH or an absolute path.
# iter-15 wrapper (data-home policy). iter-16's LIBGL_ALWAYS_SOFTWARE=1 hack
# was removed in iter-17 -- it didn't work (conda mesalib ships no in-tree
# llvmpipe to fall back to, so Mesa still loaded the crashing host driver),
# and the real fix (issue-188 source patches, applied above) makes the
# workaround unnecessary.
cat > ${PREFIX}/bin/42-run << 'EOF'
#!/bin/bash
# 42 reads/writes its data files relative to the current working directory.
# Pick a sane CWD, then exec the real 42 binary. See build.sh (iter 15) for
# the rationale behind this policy.
set -e

self="$(readlink -f "${BASH_SOURCE[0]:-$0}")"
prefix="$(cd "$(dirname "$self")/.." && pwd)"
template="${prefix}/share/42"

if [ -f "./InOut/Inp_Sim.txt" ]; then
    : # CWD is already a 42 run directory -- use it as-is.
else
    FORTY_TWO_HOME="${FORTY_TWO_HOME:-$HOME/42_home}"
    if [ ! -f "${FORTY_TWO_HOME}/InOut/Inp_Sim.txt" ]; then
        echo "42-run: seeding data directory '${FORTY_TWO_HOME}' from '${template}'" >&2
        mkdir -p "${FORTY_TWO_HOME}"
        # -n: never overwrite files the user has edited or sim output already
        # written. Copies contents (incl. dotfiles) of the packaged template.
        cp -rn "${template}/." "${FORTY_TWO_HOME}/"
    fi
    cd "${FORTY_TWO_HOME}" || {
        echo "42-run: cannot enter data directory '${FORTY_TWO_HOME}'" >&2
        exit 1
    }
fi

exec "${prefix}/bin/42" "$@"
EOF
chmod +x ${PREFIX}/bin/42-run

echo "=== Build complete ==="
