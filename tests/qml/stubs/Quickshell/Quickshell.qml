pragma Singleton
import QtQuick

// Stands in for Quickshell's own singleton. The plugin uses exactly one thing
// from it -- `env()`, which DesignTokens reads to let a user turn the theme
// crossfade off -- so that is all this stub answers.
//
// `environment` is a plain map a test can write to: assigning it re-evaluates
// every binding that called env(), which is how a suite can run the panel with
// the crossfade configured either way.
QtObject {
  property var environment: ({})

  function env(name) {
    return environment[name] !== undefined ? environment[name] : undefined
  }
}
