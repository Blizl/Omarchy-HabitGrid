import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons

// Every colour and measurement in the panel, in one place.
//
// The themed tokens are derived from the Omarchy theme, so the panel follows
// whatever `omarchy theme set` last did. The five contribution greens are the
// exception: they are fixed, and only the dark/light pair is chosen from the
// theme, because a contribution graph that is not green stops reading as one.
//
// Measurements are passed through Style.space() rather than used as raw
// pixels, so the layout survives a scaled display. At scale 1 they are the
// numbers in design/DESIGN.md.
QtObject {
  id: tokens

  // ---- Themed palette, with a crossfade on theme change ------------------
  // Every colour the panel draws is a copy of the shell's Color singleton,
  // which flips the instant `omarchy theme set` lands. One change handler
  // (_apply) copies the new palette across in a single step, and a Behavior on
  // each colour eases it over ~420ms -- so the whole panel (surfaces, text,
  // accent, tooltip, and the card fill it paints for itself) crossfades from
  // one theme to the next together, instead of jumping.
  //
  // VoxType's OSD wipes a diagonal band by snapshotting its own window; that
  // can't run here, because this panel lives inside the shell's popup card
  // whose background is drawn outside anything the plugin can capture. A
  // crossfade needs nothing but these Behaviors and looks the same everywhere.
  property color themeBackground: Commons.Color.background
  property color themeForeground: Commons.Color.foreground
  property color themeAccent: Commons.Color.accent
  property color themeTooltipBg: Commons.Color.tooltip.background
  property color themeTooltipBorder: Commons.Color.tooltip.border
  property color themeTooltipText: Commons.Color.tooltip.text
  // The shell paints the card with Commons.Color.popups.background and flips it
  // instantly; the panel paints its own copy behind the content (see panelBg)
  // so the background crossfades in step with everything else.
  property color themePopupBg: Commons.Color.popups.background

  /// Theme-crossfade duration (ms); 0 switches instantly. Override with
  /// $HABITGRID_THEME_TRANSITION=none to turn the crossfade off.
  readonly property int themeFadeMs: Quickshell.env("HABITGRID_THEME_TRANSITION") === "none" ? 0 : 420

  Behavior on themeBackground { enabled: tokens.themeFadeMs > 0; ColorAnimation { duration: tokens.themeFadeMs; easing.type: Easing.InOutCubic } }
  Behavior on themeForeground { enabled: tokens.themeFadeMs > 0; ColorAnimation { duration: tokens.themeFadeMs; easing.type: Easing.InOutCubic } }
  Behavior on themeAccent { enabled: tokens.themeFadeMs > 0; ColorAnimation { duration: tokens.themeFadeMs; easing.type: Easing.InOutCubic } }
  Behavior on themeTooltipBg { enabled: tokens.themeFadeMs > 0; ColorAnimation { duration: tokens.themeFadeMs; easing.type: Easing.InOutCubic } }
  Behavior on themeTooltipBorder { enabled: tokens.themeFadeMs > 0; ColorAnimation { duration: tokens.themeFadeMs; easing.type: Easing.InOutCubic } }
  Behavior on themeTooltipText { enabled: tokens.themeFadeMs > 0; ColorAnimation { duration: tokens.themeFadeMs; easing.type: Easing.InOutCubic } }
  Behavior on themePopupBg { enabled: tokens.themeFadeMs > 0; ColorAnimation { duration: tokens.themeFadeMs; easing.type: Easing.InOutCubic } }

  // The shell palette flattened to one string, so the handler below fires once
  // per real change and skips redundant repaints with identical colours.
  readonly property string paletteKey: "" + Commons.Color.background + Commons.Color.foreground
    + Commons.Color.accent + Commons.Color.popups.background
    + Commons.Color.tooltip.background + Commons.Color.tooltip.border + Commons.Color.tooltip.text
  property bool _seeded: false

  // The colours above start bound to the shell; the first _apply() replaces
  // those bindings with plain values, and every theme change after copies the
  // new palette across, which the Behaviors above animate.
  Component.onCompleted: { _apply(); _seeded = true }
  onPaletteKeyChanged: if (_seeded) _apply()

  function _apply() {
    themeBackground = Commons.Color.background
    themeForeground = Commons.Color.foreground
    themeAccent = Commons.Color.accent
    themeTooltipBg = Commons.Color.tooltip.background
    themeTooltipBorder = Commons.Color.tooltip.border
    themeTooltipText = Commons.Color.tooltip.text
    themePopupBg = Commons.Color.popups.background
  }

  readonly property bool dark: themeBackground.hslLightness < 0.5

  // ---- Themed surfaces ---------------------------------------------------
  readonly property color bg: themeBackground
  // The card fill the panel paints for itself, matching the shell's popup card
  // exactly so the panel looks unchanged when still, and crossfading with the
  // rest of the panel on a theme change (the shell's own card flips instantly).
  readonly property color panelBg: themePopupBg
  readonly property color surface: elevate(themeBackground, 0.06)
  readonly property color surfaceHover: elevate(themeBackground, 0.11)
  // Pressed sits between the plain and the hovered surface, so a press reads
  // as "pushed back in" rather than as another hover.
  readonly property color surfacePress: elevate(themeBackground, 0.03)
  readonly property color border: elevate(themeBackground, 0.14)

  // ---- Themed text -------------------------------------------------------
  readonly property color textPrimary: themeForeground
  readonly property color textSecondary: alpha(themeForeground, 0.65)
  readonly property color textMuted: alpha(themeForeground, 0.45)

  // ---- Accent ------------------------------------------------------------
  readonly property color accent: themeAccent
  readonly property color accentHover: lighten(themeAccent, 0.08)
  readonly property color accentPress: lighten(themeAccent, -0.08)
  readonly property color accentSubtle: mix(themeBackground, themeAccent, 0.16)
  // Whatever reads on top of an accent fill, whichever way the theme leans.
  readonly property color onAccent: themeAccent.hslLightness > 0.55 ? "#0C0E12" : "#FFFFFF"

  // ---- Tooltip (Omarchy's own tooltip tokens, so it matches the rest of the
  //      shell's tooltips rather than inventing a second look) --------------
  readonly property color tooltipBg: themeTooltipBg
  readonly property color tooltipBorder: themeTooltipBorder
  readonly property color tooltipText: themeTooltipText
  readonly property color tooltipDate: alpha(themeTooltipText, 0.68)

  // ---- The contribution palette ------------------------------------------
  // "github" (the default) keeps the fixed greens: green means done, and the
  // accent is already spoken for by the +1 button, the selected chip and the
  // focus rings. "theme" derives the ramp from the accent instead, and brings
  // two required changes with it -- see design/DESIGN.md §14.
  property string palette: "github"
  readonly property bool themedRamp: palette === "theme"

  readonly property var githubLevels: dark
    ? ["#161B22", "#0E4429", "#006D32", "#26A641", "#39D353"]
    : ["#EBEDF0", "#9BE9A8", "#40C463", "#30A14E", "#216E39"]

  readonly property var levels: themedRamp ? themedRampColors() : githubLevels

  // An explicit lightness spine with a chroma floor. Qt.lighter()/darker()
  // scale HSV value and clip on saturated or near-black accents, which makes
  // the ramp non-monotone on real themes; this cannot.
  function themedRampColors() {
    var accent = themeAccent
    var hue = accent.hslHue
    var saturation = Math.min(0.95, Math.max(accent.hslSaturation, dark ? 0.55 : 0.45))
    var low = dark ? 0.18 : 0.78 // level 1
    var high = dark ? 0.62 : 0.32 // level 4

    var ramp = [mix(themeBackground, themeForeground, dark ? 0.06 : 0.08)]
    for (var step = 0; step < 4; step++) {
      ramp.push(Qt.hsla(hue, saturation, low + (high - low) * step / 3, 1))
    }
    return ramp
  }

  // ---- Controls that have to move out of the ramp's way ------------------
  // In theme mode the grid is already accent-coloured, so the focus ring and
  // the panel's primary action stop being distinguishable unless they change.
  readonly property color focusRing: themedRamp ? textPrimary : accent
  readonly property color buttonFill: themedRamp ? textPrimary : accent
  readonly property color buttonFillHover: themedRamp ? elevate(textPrimary, -0.08) : accentHover
  readonly property color buttonFillPress: themedRamp ? elevate(textPrimary, -0.14) : accentPress
  readonly property color buttonLabel: themedRamp ? bg : onAccent

  readonly property color cellStroke: dark ? Qt.rgba(1, 1, 1, 0.045)
                                           : Qt.rgba(27 / 255, 31 / 255, 35 / 255, 0.06)
  readonly property color cellStrokeHover: dark ? Qt.rgba(230 / 255, 233 / 255, 239 / 255, 0.55)
                                                : Qt.rgba(31 / 255, 35 / 255, 40 / 255, 0.45)

  // ---- Measurements ------------------------------------------------------
  readonly property int cell: Style.space(11)
  readonly property int gap: Style.space(3)
  readonly property int pitch: cell + gap
  readonly property int cellRadius: Style.space(2)
  readonly property int weekdayLane: Style.space(28)
  readonly property int laneGap: Style.space(9)
  readonly property int monthStrip: Style.space(14)
  readonly property int monthGap: Style.space(4)
  readonly property int controlRadius: Style.space(6)
  readonly property int chipHeight: Style.space(26)
  readonly property int buttonHeight: Style.space(30)
  readonly property int maxWeeks: 53
  readonly property int minWeeks: 26

  // ---- Type sizes, mapped onto Omarchy's scale ---------------------------
  readonly property string fontFamily: Style.font.family
  readonly property int fontHeading: Style.font.subtitle // 13: habit name
  readonly property int fontButton: Style.font.body // 12: the +1 label
  readonly property int fontBody: Style.font.bodySmall // 11: chips, tooltip
  readonly property int fontStats: Style.font.caption // 10: the stats line
  readonly property int fontTiny: Math.max(8, Style.font.caption - 1) // 9

  // Motion, in milliseconds. No single animation runs for longer than the
  // longest of these; the change gesture below is the one thing that sequences
  // two of them (design/DESIGN.md §10, as amended by the feedback spec §9).
  readonly property int quick: 120
  readonly property int tooltipFade: 100
  readonly property int meterSlide: 140

  // ---- The change gesture ------------------------------------------------
  // Today's cell and the header count are one event in two places, and they
  // share one clock: the cell reaches its extreme at the same instant the
  // digits swap. See docs/design/desktop-feedback-spec.md §5.1.
  readonly property int gestureOut: 100 // to the extreme / the departure
  readonly property int gestureIn: 150 // home / the arrival

  // How much bigger today's cell gets at the peak of an increment. The phone's
  // 7-day strip swells 1.12 on a ~40dp tile; this grid's cell is 11px, so
  // matching the *perceived* motion means 1.45 (≈5px of growth), not the
  // literal number. Match the vocabulary, not the value.
  readonly property real pulseSwell: 1.45
  // ...and how much smaller at the bottom of a decrement. Defined as the
  // reciprocal so a dip travels exactly as far as a swell.
  readonly property real pulseDip: 1.0 / pulseSwell // 0.69

  // How far the count travels as it leaves and re-enters. Small enough that
  // the digits never visually collide with the habit name above them before
  // opacity reaches 0. 6px at scale 1, the number the spec quotes.
  readonly property int rollTravel: Style.space(6)

  // Presses closer together than this are a held key, not two decisions:
  // absorb them rather than restarting the gesture (the spec's §2.3).
  readonly property int coalesce: 70

  // ---- Helpers -----------------------------------------------------------

  // Move a colour away from the background: lighter on a dark theme, darker on
  // a light one. The spec's "background, +6% lightness" means "6% further from
  // the background", which is downwards on a white theme.
  function elevate(base, amount) {
    return lighten(base, dark ? amount : -amount)
  }

  // Literally lighter (or darker, for a negative amount).
  function lighten(base, amount) {
    return Qt.hsla(base.hslHue, base.hslSaturation,
                   clamp01(base.hslLightness + amount), base.a)
  }

  function mix(from, to, ratio) {
    return Qt.rgba(from.r + (to.r - from.r) * ratio,
                   from.g + (to.g - from.g) * ratio,
                   from.b + (to.b - from.b) * ratio,
                   1)
  }

  function alpha(base, opacity) {
    return Qt.rgba(base.r, base.g, base.b, opacity)
  }

  function levelColor(level) {
    return levels[Math.max(0, Math.min(levels.length - 1, level))]
  }

  function clamp01(value) {
    return Math.max(0, Math.min(1, value))
  }
}
