#!/bin/bash

set -ex

echo "=== Starting 42 build (iteration 14) ==="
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

# Install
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
# The 42-run wrapper cd's into share/42, so Kit/Shaders must live there too.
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

cat > ${PREFIX}/bin/42-run << 'EOF'
#!/bin/bash
# 42 must run from a directory containing its data files
export FORTY_TWO_HOME="${CONDA_PREFIX}/share/42"
cd "${FORTY_TWO_HOME}" || { echo "Error: cannot find 42 data directory"; exit 1; }
exec ${CONDA_PREFIX}/bin/42 "$@"
EOF
chmod +x ${PREFIX}/bin/42-run

echo "=== Build complete ==="
