#!/bin/bash

set -ex

echo "=== Starting 42 build (iteration 10) ==="
echo "PREFIX is: ${PREFIX}"
echo "BUILD_PREFIX is: ${BUILD_PREFIX}"
echo "CONDA_BUILD_SYSROOT is: ${CONDA_BUILD_SYSROOT:-<unset>}"
echo "CC is: ${CC}"

# Clean any previous attempts
make clean || true

# Fix 1: Add POSIX definition for nanosleep
echo "=== Fixing nanosleep issue ==="
if ! grep -q "_POSIX_C_SOURCE" Source/42exec.c; then
    sed -i '1i#define _POSIX_C_SOURCE 200809L' Source/42exec.c
fi

# Fix 2 (NEW in iter 10): Stop system-include leakage.
# The upstream Makefile hardcodes "-I /usr/include/..." entries. Pulling the
# host's /usr/include/stdlib.h into a conda compile breaks with
#   error: expected ',' or ';' before '__attribute_alloc_align__'
# because the conda compiler's sysroot/<sys/cdefs.h> is bypassed.
# Strip ALL hardcoded /usr/include include dirs and let conda's
# ${CC}/${CPPFLAGS}/${CFLAGS} (which carry the correct sysroot) provide system,
# X11 and GL headers from ${PREFIX}/include instead.
echo "=== Stripping hardcoded /usr/include paths from Makefile ==="
# Drop "-I /usr/include/<anything>" and "-I/usr/include/<anything>" tokens.
sed -i -E 's@-I[[:space:]]*/usr/include[^[:space:]]*@@g' Makefile
# Point GL/GLUT includes at the conda prefix explicitly.
sed -i -E 's@(INC_DIRS[[:space:]]*\+?=)@\1 -I${PREFIX}/include -I${PREFIX}/include/GL @' Makefile
grep -nE '/usr/include|INC_DIRS' Makefile || true

# Fix 3: Confirm GL headers are reachable in the conda prefix
echo "=== Checking GL header locations ==="
if [ -f "${PREFIX}/include/GL/glut.h" ]; then
    echo "glut.h found at expected location: ${PREFIX}/include/GL/glut.h"
else
    echo "WARNING: glut.h not found at ${PREFIX}/include/GL/glut.h"
    find ${PREFIX}/include -name "glut.h" -type f 2>/dev/null || echo "glut.h not found"
    if [ -f "${PREFIX}/include/glut.h" ]; then
        echo "Found glut.h directly in ${PREFIX}/include/ - rewriting source includes"
        find . -name "*.h" -o -name "*.c" | xargs grep -l "#include <GL/glut.h>" 2>/dev/null | while read file; do
            sed -i 's|#include <GL/glut.h>|#include <glut.h>|g' "$file"
        done
    fi
fi

# Fix 4: Fix library paths in Makefile
echo "=== Fixing library paths in Makefile ==="
sed -i "s|LFLAGS = -L \$(KITDIR)/GL/lib/|LFLAGS = -L${PREFIX}/lib|g" Makefile
sed -i "s|LFLAGS = -L./Kit/GL/lib/|LFLAGS = -L${PREFIX}/lib|g" Makefile
sed -i "s|LFLAGS = -L ./Kit/GL/lib/|LFLAGS = -L${PREFIX}/lib|g" Makefile
sed -i "s|-L./Kit//GL/lib/|-L${PREFIX}/lib|g" Makefile
sed -i "s|-L ./Kit//GL/lib/|-L${PREFIX}/lib|g" Makefile

# Fix 5: Create ALL necessary GL library symlinks
echo "=== Creating GL library symlinks ==="
echo "Available GL libraries:"
ls -la ${PREFIX}/lib/*GL*.so* 2>/dev/null | head -20 || echo "No GL libraries found"
ls -la ${PREFIX}/lib/*glx*.so* 2>/dev/null | head -20 || echo "No GLX libraries found"

if [ ! -f "${PREFIX}/lib/libOpenGL.so" ]; then
    if [ -f "${PREFIX}/lib/libOpenGL.so.0" ]; then
        ln -sf libOpenGL.so.0 ${PREFIX}/lib/libOpenGL.so
    elif [ -f "${PREFIX}/lib/libOpenGL.so.0.0.0" ]; then
        ln -sf libOpenGL.so.0.0.0 ${PREFIX}/lib/libOpenGL.so.0
        ln -sf libOpenGL.so.0 ${PREFIX}/lib/libOpenGL.so
    fi
fi

if [ ! -f "${PREFIX}/lib/libGL.so.1" ]; then
    if [ -f "${PREFIX}/lib/libGL.so.1.7.0" ]; then
        ln -sf libGL.so.1.7.0 ${PREFIX}/lib/libGL.so.1
    elif [ -f "${PREFIX}/lib/libGL.so.1.2.0" ]; then
        ln -sf libGL.so.1.2.0 ${PREFIX}/lib/libGL.so.1
    elif [ -f "${PREFIX}/lib/libGLX.so.0" ]; then
        ln -sf libGLX.so.0 ${PREFIX}/lib/libGL.so.1
    fi
fi

if [ ! -f "${PREFIX}/lib/libGL.so" ]; then
    if [ -f "${PREFIX}/lib/libGL.so.1" ]; then
        ln -sf libGL.so.1 ${PREFIX}/lib/libGL.so
    elif [ -f "${PREFIX}/lib/libGLX.so.0" ]; then
        ln -sf libGLX.so.0 ${PREFIX}/lib/libGL.so
    fi
fi

if [ ! -f "${PREFIX}/lib/libGLX.so" ]; then
    if [ -f "${PREFIX}/lib/libGLX.so.0" ]; then
        ln -sf libGLX.so.0 ${PREFIX}/lib/libGLX.so
    elif [ -f "${PREFIX}/lib/libGLX.so.0.0.0" ]; then
        ln -sf libGLX.so.0.0.0 ${PREFIX}/lib/libGLX.so.0
        ln -sf libGLX.so.0 ${PREFIX}/lib/libGLX.so
    fi
fi

echo "=== Checking for libXxf86vm ==="
if [ ! -f "${PREFIX}/lib/libXxf86vm.so.1" ]; then
    if [ -f "${PREFIX}/lib/libXxf86vm.so.1.0.0" ]; then
        ln -sf libXxf86vm.so.1.0.0 ${PREFIX}/lib/libXxf86vm.so.1
    fi
fi
if [ ! -f "${PREFIX}/lib/libXxf86vm.so" ]; then
    if [ -f "${PREFIX}/lib/libXxf86vm.so.1" ]; then
        ln -sf libXxf86vm.so.1 ${PREFIX}/lib/libXxf86vm.so
    fi
fi

echo "=== Verifying required libraries ==="
for lib in libglut.so libGLU.so libGL.so libGL.so.1 libGLX.so libXxf86vm.so libXxf86vm.so.1; do
    if [ -f "${PREFIX}/lib/$lib" ]; then
        echo "OK   $lib"
        [ -L "${PREFIX}/lib/$lib" ] && echo "  -> $(readlink ${PREFIX}/lib/$lib)"
    else
        echo "MISS $lib"
        base=$(echo $lib | sed 's/\.so.*//')
        find ${PREFIX}/lib -name "${base}*" -type f 2>/dev/null | head -3
    fi
done

# Fix 6: Update link flags for modern split Mesa
echo "=== Updating link flags in Makefile ==="
sed -i 's|-lglut -lGLU -lGL|-lglut -lGLU -lGLX -lXxf86vm|g' Makefile
if [ -f "${PREFIX}/lib/libOpenGL.so" ]; then
    sed -i 's|-lglut -lGLU -lGLX -lXxf86vm|-lglut -lGLU -lGLX -lOpenGL -lXxf86vm|g' Makefile
fi
if [ -f "${PREFIX}/lib/libGL.so" ]; then
    sed -i 's|-lXxf86vm|-lGL -lXxf86vm|g' Makefile
fi

# Fix 7: Build using the conda toolchain so the correct sysroot is honored.
echo "=== Building 42 ==="
# Force conda's compiler flags (these carry --sysroot=${CONDA_BUILD_SYSROOT}).
export CPPFLAGS="-I${PREFIX}/include -I${PREFIX}/include/GL ${CPPFLAGS}"
export LDFLAGS="-L${PREFIX}/lib -Wl,-rpath,${PREFIX}/lib -Wl,-rpath-link,${PREFIX}/lib ${LDFLAGS}"
export LIBRARY_PATH="${PREFIX}/lib:${LIBRARY_PATH}"
export LD_LIBRARY_PATH="${PREFIX}/lib:${LD_LIBRARY_PATH}"

# Pass the full conda toolchain into make. Crucially CFLAGS includes the conda
# --sysroot so /usr/include is no longer consulted.
make \
    CC="${CC}" \
    CFLAGS="${CFLAGS} ${CPPFLAGS}" \
    LFLAGS="-L${PREFIX}/lib" \
    -j${CPU_COUNT}

if [ ! -f 42 ]; then
    echo "ERROR: 42 executable not found after build"
    ls -la
    ls -la Object/ 2>/dev/null || echo "Object directory not found"
    exit 1
fi

echo "=== Successfully built 42 ==="
ls -la 42
echo "=== Checking executable dependencies ==="
ldd 42 | head -20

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
# 42 needs to run from a directory with its data files
export FORTY_TWO_HOME="${CONDA_PREFIX}/share/42"
cd "${FORTY_TWO_HOME}" || {
    echo "Error: Cannot find 42 data directory"
    exit 1
}
exec ${CONDA_PREFIX}/bin/42 "$@"
EOF
chmod +x ${PREFIX}/bin/42-run

echo "=== Build complete ==="
