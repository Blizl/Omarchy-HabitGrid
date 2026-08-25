import QtQuick
import qs.Commons

// The panel's one inline editor: a chip you type into. Enter accepts, Escape
// backs out, and losing focus is the same as Escape -- there is no third way
// to leave, so the panel can never be left with a field that owns the keyboard
// but nothing else.
//
// It is a chip, deliberately: the thing being named will *be* a chip, and the
// panel has no second idiom for "a small labelled control" (DESIGN §6.2). The
// same chip, narrowed and started on the digits already there, is what `e`
// edits a goal in -- a second widget for four characters of number would be a
// second set of focus rules to get wrong.
//
// No habit knowledge lives here -- not even the `| goal` the placeholder
// advertises. The panel decides what the text means and what to do with it
// (Panel.qml `parseHabitInput` -> `habitgrid add`, `commitGoal` ->
// `habitgrid goal`).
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

  signal accepted(string name)
  signal cancelled

  // Open the field, with the caret already in it. `initial` is what it starts
  // out holding -- nothing when there is nothing yet, and the value being
  // changed when there is. Prefilled text starts selected, so the first digit
  // typed replaces the old goal instead of appending to it, and Enter on an
  // untouched field is still "leave it as it is".
  function begin(initial) {
    input.text = initial === undefined ? "" : String(initial)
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
  // The field only exists while it holds the keyboard, so it always wears the
  // focus colour -- accent, or textPrimary when the accent is busy being the
  // grid's ramp (DESIGN §14.3).
  border.color: tokens.focusRing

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
    // Clicking a chip, or anything else that takes the keyboard, ends the add
    // rather than leaving a live-looking field behind.
    onActiveFocusChanged: if (!activeFocus) field.cancelled()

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
