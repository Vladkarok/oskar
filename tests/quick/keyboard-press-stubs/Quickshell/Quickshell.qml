pragma Singleton
import QtQuick

// No runtime directory exists for the test: nothing real is ever reached.
QtObject {
    function env(name) { return name === "XDG_RUNTIME_DIR" ? "/nonexistent-run" : "" }
}
