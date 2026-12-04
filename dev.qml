import QtQuick
import Quickshell

// Standalone development harness — not a plugin entry point.
//
// Runs the plugin's real Panel.qml (game window) and BarWidget-free, so the
// game can be developed without restarting the shell:
//
//   QML_IMPORT_PATH=/usr/share/omarchy/shell qs -p dev.qml
//
// qs.Commons and qs.Ui live under /usr/share/omarchy/shell, so they must be on
// the import path for the theme-aware pieces to resolve. The harness stays in
// this directory: the QML scanner blackholes Loader sources that point at a
// parent directory, which would silently leave no window at all.
//
// The game is played from the bar's popout; this harness opens the same
// Panel.qml without the shell's bar, so the game can be developed without
// restarting the shell.
ShellRoot {
  Loader {
    id: panelLoader

    source: "Panel.qml"
    onLoaded: if (item) item.open()
  }
}
