#!/bin/bash

set -ex

echo "=== Starting 42 build ==="
echo "PREFIX is: ${PREFIX}"

# Clean any previous attempts
make clean || true

# Fix 1: Add POSIX definition for nanosleep
echo "=== Fixing nanosleep issue ==="
if ! grep -q "_POSIX_C_SOURCE" Source/42exec.c; then
    sed -i '1i#define _POSIX_C_SOURCE 200809L' Source/42exec.c
fi

# Fix 2: Update the Makefile to add conda's include paths
echo "=== Updating Makefile include paths ==="
sed -i "s|-I /usr/include/GL/|-I ${PREFIX}/include/GL/ -I ${PREFIX}/include/|g" Makefile

# Fix 3: Check if GL headers are in the expected location
echo "=== Checking GL header locations ==="
if [ -f "${PREFIX}/include/GL/glut.h" ]; then
    echo "glut.h found at expected location: ${PREFIX}/include/GL/glut.h"
else
    echo "WARNING: glut.h not found at ${PREFIX}/include/GL/glut.h"
    echo "Searching for glut.h..."
    find ${PREFIX}/include -name "glut.h" -type f 2>/dev/null || echo "glut.h not found"
    
    # If glut.h is directly in include/, we need to fix the source files
    if [ -f "${PREFIX}/include/glut.h" ]; then
        echo "Found glut.h directly in ${PREFIX}/include/"
        echo "Fixing source files to look for glut.h without GL/ prefix"
        find . -name "*.h" -o -name "*.c" | xargs grep -l "#include <GL/glut.h>" 2>/dev/null | while read file; do
            echo "Fixing GL includes in $file"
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

# First, let's see what GL libraries we have
echo "Available GL libraries:"
ls -la ${PREFIX}/lib/*GL*.so* 2>/dev/null | head -20 || echo "No GL libraries found"
ls -la ${PREFIX}/lib/*glx*.so* 2>/dev/null | head -20 || echo "No GLX libraries found"

# Create libOpenGL.so symlink if needed
if [ ! -f "${PREFIX}/lib/libOpenGL.so" ]; then
    if [ -f "${PREFIX}/lib/libOpenGL.so.0" ]; then
        echo "Creating libOpenGL.so symlink"
        ln -sf libOpenGL.so.0 ${PREFIX}/lib/libOpenGL.so
    elif [ -f "${PREFIX}/lib/libOpenGL.so.0.0.0" ]; then
        echo "Creating libOpenGL.so symlink chain"
        ln -sf libOpenGL.so.0.0.0 ${PREFIX}/lib/libOpenGL.so.0
        ln -sf libOpenGL.so.0 ${PREFIX}/lib/libOpenGL.so
    fi
fi

# Create libGL symlinks - in modern Mesa, libGL might not exist as a separate library
# We'll create symlinks pointing to libGLX which provides the GL functionality
if [ ! -f "${PREFIX}/lib/libGL.so.1" ]; then
    echo "Creating libGL.so.1 symlink..."
    
    # Check for Mesa's libGL
    if [ -f "${PREFIX}/lib/libGL.so.1.7.0" ]; then
        echo "Found Mesa libGL.so.1.7.0"
        ln -sf libGL.so.1.7.0 ${PREFIX}/lib/libGL.so.1
    elif [ -f "${PREFIX}/lib/libGL.so.1.2.0" ]; then
        echo "Found libGL.so.1.2.0"
        ln -sf libGL.so.1.2.0 ${PREFIX}/lib/libGL.so.1
    else
        # If no real libGL, create a symlink to libGLX which provides GL functionality
        echo "No traditional libGL found, creating symlink to libGLX"
        if [ -f "${PREFIX}/lib/libGLX.so.0" ]; then
            ln -sf libGLX.so.0 ${PREFIX}/lib/libGL.so.1
        fi
    fi
fi

# Create libGL.so symlink
if [ ! -f "${PREFIX}/lib/libGL.so" ]; then
    if [ -f "${PREFIX}/lib/libGL.so.1" ]; then
        ln -sf libGL.so.1 ${PREFIX}/lib/libGL.so
    elif [ -f "${PREFIX}/lib/libGLX.so.0" ]; then
        # Use libGLX as libGL
        echo "Creating libGL.so as symlink to libGLX"
        ln -sf libGLX.so.0 ${PREFIX}/lib/libGL.so
    fi
fi

# Ensure libGLX.so exists (provides GLX symbols)
if [ ! -f "${PREFIX}/lib/libGLX.so" ]; then
    if [ -f "${PREFIX}/lib/libGLX.so.0" ]; then
        echo "Creating libGLX.so symlink"
        ln -sf libGLX.so.0 ${PREFIX}/lib/libGLX.so
    elif [ -f "${PREFIX}/lib/libGLX.so.0.0.0" ]; then
        echo "Creating libGLX.so symlink chain"
        ln -sf libGLX.so.0.0.0 ${PREFIX}/lib/libGLX.so.0
        ln -sf libGLX.so.0 ${PREFIX}/lib/libGLX.so
    fi
fi

# Fix 6: Check for libXxf86vm and create symlinks
echo "=== Checking for libXxf86vm ==="
if [ ! -f "${PREFIX}/lib/libXxf86vm.so.1" ]; then
    echo "Creating libXxf86vm.so.1 symlink..."
    if [ -f "${PREFIX}/lib/libXxf86vm.so.1.0.0" ]; then
        ln -sf libXxf86vm.so.1.0.0 ${PREFIX}/lib/libXxf86vm.so.1
    fi
fi

if [ ! -f "${PREFIX}/lib/libXxf86vm.so" ]; then
    if [ -f "${PREFIX}/lib/libXxf86vm.so.1" ]; then
        ln -sf libXxf86vm.so.1 ${PREFIX}/lib/libXxf86vm.so
    fi
fi

# Verify all required libraries exist
echo "=== Verifying required libraries ==="
for lib in libglut.so libGLU.so libGL.so libGL.so.1 libGLX.so libXxf86vm.so libXxf86vm.so.1; do
    if [ -f "${PREFIX}/lib/$lib" ]; then
        echo "✓ Found $lib"
        # Show what it links to if it's a symlink
        if [ -L "${PREFIX}/lib/$lib" ]; then
            echo "  -> $(readlink ${PREFIX}/lib/$lib)"
        fi
    else
        echo "✗ Missing $lib"
        # Try to find alternatives
        base=$(echo $lib | sed 's/\.so.*//')
        echo "  Searching for ${base}..."
        find ${PREFIX}/lib -name "${base}*" -type f 2>/dev/null | head -3
    fi
done

# Fix 7: Update link flags to include all necessary libraries
echo "=== Updating link flags in Makefile ==="
# Since modern Mesa splits GL into multiple libraries, we need to link them correctly
# libGLX provides GLX functions, libOpenGL provides core OpenGL
sed -i 's|-lglut -lGLU -lGL|-lglut -lGLU -lGLX -lXxf86vm|g' Makefile

# If we have libOpenGL, include it; otherwise libGLX should be sufficient
if [ -f "${PREFIX}/lib/libOpenGL.so" ]; then
    echo "Including libOpenGL in link"
    sed -i 's|-lglut -lGLU -lGLX -lXxf86vm|-lglut -lGLU -lGLX -lOpenGL -lXxf86vm|g' Makefile
fi

# If we have libGL.so, include it for compatibility
if [ -f "${PREFIX}/lib/libGL.so" ]; then
    echo "Including libGL in link"
    sed -i 's|-lXxf86vm|-lGL -lXxf86vm|g' Makefile
fi

# Build with conda compiler
echo "=== Building 42 ==="
# Pass comprehensive LDFLAGS with rpath
export LDFLAGS="-L${PREFIX}/lib -Wl,-rpath,${PREFIX}/lib -Wl,-rpath-link,${PREFIX}/lib ${LDFLAGS}"
export LIBRARY_PATH="${PREFIX}/lib:${LIBRARY_PATH}"
export LD_LIBRARY_PATH="${PREFIX}/lib:${LD_LIBRARY_PATH}"

# Use make with verbose output to debug if it fails
make CC="${CC}" LFLAGS="-L${PREFIX}/lib" -j${CPU_COUNT}

# Check if executable was created
if [ ! -f 42 ]; then
    echo "ERROR: 42 executable not found after build"
    echo "Contents of current directory:"
    ls -la
    echo "Contents of Object directory:"
    ls -la Object/ 2>/dev/null || echo "Object directory not found"
    
    # Additional debugging
    echo "=== Debugging link failure ==="
    echo "Checking symbol availability:"
    nm -D ${PREFIX}/lib/libGLX.so 2>/dev/null | grep glXGetFBConfigAttrib || echo "glXGetFBConfigAttrib not in libGLX"
    nm -D ${PREFIX}/lib/libGL.so 2>/dev/null | grep glXGetFBConfigAttrib || echo "glXGetFBConfigAttrib not in libGL"
    
    exit 1
fi

echo "=== Successfully built 42 ==="
ls -la 42

# Verify the executable is properly linked
echo "=== Checking executable dependencies ==="
ldd 42 | head -20

# Install the executable
install -D -m 755 42 ${PREFIX}/bin/42

# Install data directories
echo "=== Installing data files ==="
for dir in InOut Demo Model World Docs; do
    if [ -d "$dir" ]; then
        mkdir -p ${PREFIX}/share/42
        cp -r "$dir" ${PREFIX}/share/42/
    fi
done

# Install headers
if [ -d Include ]; then
    mkdir -p ${PREFIX}/include/42
    cp -r Include/* ${PREFIX}/include/42/
fi
if [ -d Kit/Include ]; then
    mkdir -p ${PREFIX}/include/42/Kit
    cp -r Kit/Include/* ${PREFIX}/include/42/Kit/
fi

# Create wrapper script that sets up the environment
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