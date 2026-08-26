import QtQuick
import qs.Commons

// The panel's one inline editor: a chip you type into. There are exactly three
// ways out and there must never be a fourth -- Enter accepts, Escape cancels,
// and losing focus says so -- so the panel can never be left with a field that
// owns the keyboard but nothing else.
//
// What losing focus *means* is the owner's, not this field's. Every owner of a
// single field maps it to cancel, which is the rule this field used to enforce
// on its own; the edit state, which has two of these side by side, maps it to
// "a transfer if the sibling field took the keyboard, cancel otherwise" -- so
// clicking the other chip is the same gesture as arrowing to it, and neither
// of them throws away what has been typed.
//
// It is a chip, deliberately: the thing being named will *be* a chip, and the
// panel has no second idiom for "a small labelled control" (DESIGN §6.2). The
// same chip, narrowed and started on the digits already there, is what `e`
// edits a goal in, and a full-width one above it is what `e` renames a habit
// in -- a second widget for four characters of number, or a third for a name,
// would be another set of focus rules to get wrong.
//
// No habit knowledge lives here -- not even the `| goal` the placeholder
// advertises. The panel decides what the text means and what to do with it
// (Panel.qml `parseHabitInput` -> `habitgrid add`, `commitEdit` ->
// `habitgrid rename` and `habitgrid goal`).
Rectangle {
  id: field

  // Named paletteName, not palette: Item already has a `palette` property.
  property string paletteName: "github"
  // The placeholder is the whole syntax lesson: `water | 8` is a habit with a
  // goal, and it teaches that in the one moment the field is empty and there
  // is nothing else to read. Cheaper than a second line of footer hint, and
  // gone the instant it is not needed.
  property string placeholder: "new habit | goal"
  // A name has to fit a chip and a markdown bullet; nothing longer is a habit
  // name, it is a sentence. The 16 above 48 are the goal the line may also be
  // carrying, so adding one never eats into the name. A field opened on a goal
  // alone sets its own, much shorter, limit.
  property alias maximumLength: input.maximumLength
  property alias name: input.text
  readonly property bool editing: input.activeFocus
  // Set only where a second field stands beside this one. Off, the correction
  // keys stay the text cursor's, which is what every single-field owner wants.
  property bool navigable: false

  signal accepted(string name)
  signal cancelled
  signal focusLost
  // -1 up, +1 down. Which way is the owner's business: with exactly two fields
  // both directions toggle, so no arrow press is ever dead.
  signal navigateRequested(int direction)

  // Open the field, with the caret already in it. `initial` is what it starts
  // out holding -- nothing when there is nothing yet, and the value being
  // changed when there is. Prefilled text starts selected, so the first digit
  // typed replaces the old goal instead of appending to it, and Enter on an
  // untouched field is still "leave it as it is".
  function begin(initial) {
    input.text = initial === undefined ? "" : String(initial)
    field.takeFocus()
  }

  // Hand this field the keyboard without touching what it holds: what begin()
  // does after the seeding, and what a transfer between two open fields does
  // instead of it. Arriving on a field selects its text for begin()'s reason.
  function takeFocus() {
    input.forceActiveFocus()
    if (input.text !== "") input.selectAll()
  }

  DesignTokens {
    id: tokens
    palette: field.paletteName
  }

  implicitWidth: Style.space(170)
  implicitHeight: tokens.chipHeight
  height: implicitHeight
  radius: tokens.controlRadius
  color: tokens.surface
  border.width: 1
  // Which chip holds the keyboard is said the way the chip row says
  // "selected": the focus colour -- accent, or textPrimary when the accent is
  // busy being the grid's ramp (DESIGN §14.3) -- against the plain border a
  // field that is editable but unfocused wears. A field that only exists while
  // focused never renders the second half of this.
  border.color: input.activeFocus ? tokens.focusRing : tokens.border

  // On a transfer the ring fades off one chip and onto the other, which is the
  // whole of the motion this state has.
  Behavior on border.color {
    ColorAnimation { duration: tokens.quick; easing.type: Easing.OutQuad }
  }

  TextInput {
    id: input
    anchors.fill: parent
    anchors.leftMargin: Style.space(10)
    anchors.rightMargin: Style.space(10)
    verticalAlignment: TextInput.AlignVCenter
    color: tokens.textPrimary
    selectionColor: tokens.accentSubtle
    selectedTextColor: tokens.textPrimary
    selectByMouse: true
    clip: true
    maximumLength: 64
    font.family: tokens.fontFamily
    font.pixelSize: tokens.fontBody

    onAccepted: field.accepted(input.text)
    Keys.onEscapePressed: function (event) {
      event.accepted = true
      field.cancelled()
    }
    // Up, Down, Tab and Shift+Tab all cross to the other field; left and right
    // never do, because they are the caret's. Tab is safe to take: while a
    // field is open the panel's key catcher is blocked, so it was never
    // reaching panel switching anyway.
    Keys.onPressed: function (event) {
      if (!field.navigable) return
      if (event.key === Qt.Key_Up || event.key === Qt.Key_Backtab) {
        event.accepted = true
        field.navigateRequested(-1)
      } else if (event.key === Qt.Key_Down || event.key === Qt.Key_Tab) {
        event.accepted = true
        field.navigateRequested(1)
      }
    }
    // Clicking a chip, or anything else that takes the keyboard. What that
    // means is the owner's call -- see the header.
    onActiveFocusChanged: if (!activeFocus) field.focusLost()

    Text {
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      visible: input.text === ""
      text: field.placeholder
      color: tokens.textMuted
      font.family: tokens.fontFamily
      font.pixelSize: tokens.fontBody
    }
  }
}
