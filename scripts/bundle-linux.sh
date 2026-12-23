#!/usr/bin/env bash
# Turns build/Cask into a portable folder: puts Qt and its plugins into lib/ and lib/plugins/,
# so Cask runs without Qt installed.
# Usage: scripts/bundle-linux.sh build/Cask
set -euo pipefail

DIR="$(cd "$1" && pwd)"
BIN="$DIR/cask"
LIB="$DIR/lib"
PLUG="$LIB/plugins"
KINDS="platforms platforminputcontexts platformthemes wayland-shell-integration wayland-decoration-client"
for k in $KINDS; do mkdir -p "$PLUG/$k"; done
mkdir -p "$LIB"

# QT_DIR: the Qt installation prefix (with lib/ and plugins/); without it the system Qt 6 is used.
if [ -n "${QT_DIR:-}" ]; then
  QT_PLUGINS="$QT_DIR/plugins"
  export LD_LIBRARY_PATH="$QT_DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
else
  QT_PLUGINS="$(find /usr/lib -type d -path '*/qt6/plugins' -print -quit)"
fi
[ -d "${QT_PLUGINS:-}" ] || { echo "Qt plugins dir not found" >&2; exit 1; }

# Platform plugins
for p in "$QT_PLUGINS"/platforms/libqxcb.so "$QT_PLUGINS"/platforms/libqoffscreen.so "$QT_PLUGINS"/platforms/libqwayland*.so; do
  [ -f "$p" ] && cp -L "$p" "$PLUG/platforms/"
done
# Wayland: window management (xdg-shell) and window decorations. The graphics (EGL) integrations are not needed:
# Cask is a Widgets app and draws with the shared-memory backing store.
# Only xdg-shell of the shell integrations: every current compositor supports it.
cp -L "$QT_PLUGINS"/wayland-shell-integration/libxdg-shell.so "$PLUG/wayland-shell-integration/" 2>/dev/null || true
cp -L "$QT_PLUGINS"/wayland-decoration-client/*.so "$PLUG/wayland-decoration-client/" 2>/dev/null || true
ls "$PLUG"/platforms/libqwayland*.so >/dev/null 2>&1 || echo "warning: no Wayland platform plugin in this Qt" >&2
# Input methods (IBus, compose key). No GL integrations of the xcb plugin: Cask draws with widgets, without OpenGL.
cp -L "$QT_PLUGINS"/platforminputcontexts/*.so "$PLUG/platforminputcontexts/" 2>/dev/null || true
# Platform themes: colours, fonts and dark mode of the desktop (GTK 3 and the XDG desktop portal; Qt chooses
# the plugin by the desktop name). GTK 3 itself is not bundled; without it the plugin is skipped.
# Only plugins built for this Qt version are accepted, so the system's own theme plugins cannot be used.
cp -L "$QT_PLUGINS"/platformthemes/*.so "$PLUG/platformthemes/" 2>/dev/null || true
[ -f "$PLUG/platformthemes/libqgtk3.so" ] || echo "warning: no GTK platform theme" >&2

# Which libraries to bundle (the rest, e.g. glibc, libGL, X11, wayland, freetype, fontconfig, comes from the system).
# Besides Qt itself (and the ICU it was built with): the small libraries Qt links dynamically (double-conversion,
# pcre2, md4c, libb2) and what the xcb plugin needs, much of which is missing on a bare system (xcb-cursor, xcb-util,
# icccm, image, keysyms, render-util, xkb, ...): they are small, so all xcb extension libraries are taken (not libxcb.so itself).
# libxkbcommon and libxkbcommon-x11 must come from the same build: the x11 part uses the internals of the
# main library, so a bundled -x11 next to a different system libxkbcommon crashes while Qt reads the keyboard.
want() {
  case "$(basename "$1")" in
    libQt6*|libicu*|libdouble-conversion*|libpcre2-16*|libmd4c*|libb2*) return 0 ;;
    libxcb-*|libxkbcommon*) return 0 ;;
    *) return 1 ;;
  esac
}

collect() {
  ldd "$1" 2>/dev/null | awk '/=> \//{print $3}' | while read -r so; do
    if want "$so" && [ ! -f "$LIB/$(basename "$so")" ]; then
      cp -L "$so" "$LIB/"
    fi
  done
}

# Several passes to pull in dependencies of dependencies
for _ in 1 2 3; do
  collect "$BIN"
  for f in "$PLUG"/platforms/*.so "$PLUG"/platforminputcontexts/*.so "$PLUG"/platformthemes/*.so "$PLUG"/wayland-*/*.so "$LIB"/*.so*; do
    [ -f "$f" ] && collect "$f"
  done
done

# Qt links libgthread-2.0, a stub that glib has not needed since 2.32 (the functions live in libglib) and that
# newer distributions (e.g. openSUSE Tumbleweed) no longer ship: the dependency is dropped from our files.
for f in "$BIN" "$LIB"/*.so* "$PLUG"/*/*.so; do
  [ -f "$f" ] || continue
  if patchelf --print-needed "$f" 2>/dev/null | grep -qx 'libgthread-2.0.so.0'; then
    patchelf --remove-needed libgthread-2.0.so.0 "$f"
  fi
done

# Strip debug symbols before patchelf (strip can break a file that patchelf had to grow).
strip --strip-unneeded "$LIB"/*.so* "$PLUG"/*/*.so 2>/dev/null || true

# RPATH: the binary looks in ./lib, libraries next to each other, plugins (lib/plugins/<kind>/) in ../..
patchelf --set-rpath '$ORIGIN/lib' "$BIN"
for f in "$LIB"/*.so*; do patchelf --set-rpath '$ORIGIN' "$f"; done
for f in "$PLUG"/platforms/*.so "$PLUG"/platforminputcontexts/*.so "$PLUG"/platformthemes/*.so "$PLUG"/wayland-*/*.so; do
  [ -f "$f" ] && patchelf --set-rpath '$ORIGIN/../..' "$f"
done

# No qt.conf: the binary adds lib/plugins to the Qt library path itself (see src/main.cpp).

# Every binary we ship must resolve all its libraries, including the Qt plugins
# (an unresolved plugin dependency only shows up at run time as "could not load the platform plugin").
for f in "$BIN" "$PLUG"/platforms/*.so "$PLUG"/platforminputcontexts/*.so "$PLUG"/platformthemes/*.so "$PLUG"/wayland-*/*.so; do
  [ -f "$f" ] || continue
  if ldd "$f" | grep -q 'not found'; then
    echo "Unresolved libraries in $f:" >&2
    ldd "$f" | grep 'not found' >&2
    exit 1
  fi
done
echo "Bundled $(ls "$LIB" | wc -l) libraries into $LIB"
