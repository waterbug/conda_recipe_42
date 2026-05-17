#!/bin/bash

set -ex

echo "=== Starting 42 build (iteration 13) ==="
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

# Fix 3 (iter 13): SINGLE GL provider, no faked symlinks.
#
# Iterations 8-12 made the GUI binary link BOTH the legacy libglvnd dispatch
# (libGL) AND the new split (libOpenGL + libGLX + libGLdispatch). Loading both
# dispatch layers in one process is the libglvnd double-load anti-pattern and
# corrupts the heap at GLUT context init => "free(): invalid pointer" / SIGABRT
# (headless sim is fine; only the `Graphics Front End? TRUE` path crashes).
#
# Fix: link ONLY the legacy libglvnd libGL (it dispatches correctly with
# freeglut on its own). Create just the libGL/libGLU/libglut/libXxf86vm dev
# symlinks, pointing libGL at the REAL libGL (never at libGLX), and do NOT
# create libGLX.so/libOpenGL.so dev symlinks so the link cannot pick them up.
echo "=== Creating GL/X dev symlinks (single-provider) in ${PREFIX}/lib ==="
ls -la ${PREFIX}/lib/*GL*.so* ${PREFIX}/lib/*Xxf86vm*.so* 2>/dev/null || true

link_if_missing() {
    # link_if_missing <target-soname> <linkname>
    local target="$1" linkname="$2"
    if [ ! -e "${PREFIX}/lib/${linkname}" ] && [ -e "${PREFIX}/lib/${target}" ]; then
        ln -sf "${target}" "${PREFIX}/lib/${linkname}"
        echo "linked ${linkname} -> ${target}"
    fi
}

# Locate the REAL legacy libGL (libglvnd). NEVER fall back to libGLX here.
real_libgl=""
for cand in libGL.so.1.7.0 libGL.so.1.2.0 libGL.so.1; do
    if [ -e "${PREFIX}/lib/${cand}" ] && [ ! -L "${PREFIX}/lib/${cand}" ]; then
        real_libgl="$cand"; break
    fi
done
if [ -z "$real_libgl" ] && [ -e "${PREFIX}/lib/libGL.so.1" ]; then
    real_libgl="libGL.so.1"   # already a versioned symlink to the real lib
fi
if [ -z "$real_libgl" ]; then
    echo "ERROR: no real legacy libGL found in ${PREFIX}/lib"
    ls -la ${PREFIX}/lib/libGL* 2>/dev/null || true
    exit 1
fi
[ -e "${PREFIX}/lib/libGL.so.1" ] || ln -sf "$real_libgl" ${PREFIX}/lib/libGL.so.1
link_if_missing libGL.so.1 libGL.so
link_if_missing libGLU.so.1.3.1 libGLU.so.1
link_if_missing libGLU.so.1     libGLU.so
link_if_missing libXxf86vm.so.1.0.0 libXxf86vm.so.1
link_if_missing libXxf86vm.so.1  libXxf86vm.so

# Deliberately remove any libGLX/libOpenGL *.so dev symlinks so a stray
# -lGLX/-lOpenGL cannot resolve at link time (runtime sonames are untouched;
# libglvnd's libGL dlopen's libGLdispatch/libGLX itself, coherently).
rm -f ${PREFIX}/lib/libGLX.so ${PREFIX}/lib/libOpenGL.so

# Fix 3b: rewrite the Makefile link line to a single GL provider.
# Upstream linux LIBS = -lglut -lGLU -lGLX -lOpenGL -lGL -lXxf86vm ...
# Drop the "-lGLX -lOpenGL" pair => -lglut -lGLU -lGL -lXxf86vm ...
echo "=== Forcing single GL provider in Makefile LIBS ==="
sed -i -E 's@-lGLX[[:space:]]+-lOpenGL[[:space:]]+@@g' Makefile
grep -nE 'LIBS *=.*-lGL' Makefile || true

echo "=== Verifying link-time libraries ==="
for lib in libglut.so libGLU.so libGL.so libGL.so.1 libXxf86vm.so; do
    if [ -e "${PREFIX}/lib/$lib" ]; then
        echo "OK   $lib$( [ -L "${PREFIX}/lib/$lib" ] && echo "  -> $(readlink ${PREFIX}/lib/$lib)" )"
    else
        echo "MISS $lib"
        find ${PREFIX}/lib -name "$(echo $lib | sed 's/\.so.*//')*" 2>/dev/null | head -3
    fi
done
# These MUST NOT be present as dev symlinks anymore:
for lib in libGLX.so libOpenGL.so; do
    [ -e "${PREFIX}/lib/$lib" ] && echo "WARN $lib dev symlink still present" || echo "OK   $lib absent (intended)"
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

# Assert the libglvnd double-load is gone: libGL must be a direct dep but
# libOpenGL/libGLX must NOT be (libglvnd's libGL loads them coherently itself).
echo "=== Asserting single GL provider in linked binary ==="
ldd 42 | grep -q 'libGL\.so\.1' || { echo "ERROR: 42 not linked against libGL"; exit 1; }
if ldd 42 | grep -qE 'libOpenGL\.so|libGLX\.so'; then
    echo "ERROR: 42 still directly links libOpenGL/libGLX (double-load not fixed)"
    ldd 42 | grep -E 'libOpenGL\.so|libGLX\.so'
    exit 1
fi
echo "OK: single GL provider (libGL only)"

# Install
install -D -m 755 42 ${PREFIX}/bin/42

echo "=== Installing data files ==="
for dir in InOut Demo Model World Docs; do
    if [ -d "$dir" ]; then
        mkdir -p ${PREFIX}/share/42
        cp -r "$dir" ${PREFIX}/share/42/
    fi
done

if [ -d Include ]; then
    mkdir -p ${PREFIX}/include/42
    cp -r Include/* ${PREFIX}/include/42/
fi
if [ -d Kit/Include ]; then
    mkdir -p ${PREFIX}/include/42/Kit
    cp -r Kit/Include/* ${PREFIX}/include/42/Kit/
fi

cat > ${PREFIX}/bin/42-run << 'EOF'
#!/bin/bash
# 42 must run from a directory containing its data files
export FORTY_TWO_HOME="${CONDA_PREFIX}/share/42"
cd "${FORTY_TWO_HOME}" || { echo "Error: cannot find 42 data directory"; exit 1; }
exec ${CONDA_PREFIX}/bin/42 "$@"
EOF
chmod +x ${PREFIX}/bin/42-run

echo "=== Build complete ==="
