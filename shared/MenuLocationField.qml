import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons

// A "Location" row for a weather widget's right-click menu. Empty means the
// widget follows the place set in Omarchy's weather panel; a chosen place is
// the widget's own, so a second copy can show another town.
//
// Typing looks places up (get-geocode.py, Open-Meteo) and lists matches under
// the field; clicking one, or Enter for the first match, commits it with its
// coordinates. Text that matches nothing is not committed and says so.
ColumnLayout {
  id: field

  // The WidgetCard this menu belongs to (for rootRef and the theme tints)
  required property var card
  // The committed place's label ("" = Omarchy's location)
  property string value: ""
  signal committed(string label, real lat, real lon)

  Layout.fillWidth: true
  spacing: Style.space(3)

  property var suggestions: []
  // The text the suggestions answer. They stay listed while a newer lookup is
  // pending, so Enter must not take one of them for different text.
  property string suggestionsFor: ""
  // "" | "searching" | "none" | "error"
  property string status: ""
  property bool commitOnResult: false

  readonly property string scriptPath: {
    var u = Qt.resolvedUrl("../get-geocode.py").toString()
    return decodeURIComponent(u.replace(/^file:\/\//, ""))
  }

  readonly property bool hasFocus: locationInput.activeFocus

  // Typing on the desktop layer needs the window to ask for keyboard focus,
  // and it must name this monitor's window: raising every monitor's window
  // makes Hyprland focus one of the others, which clears the grab again and
  // costs a second click. Released when the field loses focus or the menu
  // closes.
  onHasFocusChanged: {
    if (card && card.rootRef && "keyboardFocusRequested" in card.rootRef) {
      if (hasFocus) {
        if ("keyboardFocusWindow" in card.rootRef) card.rootRef.keyboardFocusWindow = field.QsWindow.window
        card.rootRef.keyboardFocusRequested = true
      } else {
        if (card.rootRef.keyboardFocusRequested) card.rootRef.keyboardFocusRequested = false
        if ("keyboardFocusWindow" in card.rootRef) card.rootRef.keyboardFocusWindow = null
      }
    }
    if (!hasFocus) {
      // Leaving the field without picking: show the committed place again
      locationInput.text = field.value
      field.clearSearch()
    }
  }
  Connections {
    target: field.card
    ignoreUnknownSignals: true
    function onContextMenuOpenChanged() {
      if (!field.card.contextMenuOpen) locationInput.focus = false
    }
  }
  // The grab can go without the field losing focus (the compositor clears it
  // when another window is clicked, the window's Escape shortcut drops it).
  // Give up focus then, so the next click asks for the grab again.
  Connections {
    target: (field.card && field.card.rootRef && "keyboardFocusRequested" in field.card.rootRef) ? field.card.rootRef : null
    ignoreUnknownSignals: true
    function onKeyboardFocusRequestedChanged() {
      if (!field.card.rootRef.keyboardFocusRequested && locationInput.activeFocus) locationInput.focus = false
    }
  }
  onValueChanged: if (!locationInput.activeFocus) locationInput.text = value

  function clearSearch() {
    searchTimer.stop()
    suggestions = []
    suggestionsFor = ""
    status = ""
    commitOnResult = false
  }

  function search() {
    var q = locationInput.text.trim()
    if (q.length < 2) {
      suggestions = []
      status = ""
      return
    }
    if (geocodeProc.running) {
      // The newest text wins once this lookup returns
      searchTimer.restart()
      return
    }
    status = "searching"
    geocodeProc.command = [field.scriptPath, q]
    geocodeProc.running = true
  }

  function pick(place) {
    clearSearch()
    locationInput.text = place.label
    field.committed(place.label, place.lat, place.lon)
    locationInput.focus = false
  }

  // Enter: the first match, or look the text up and take the first match
  function submit() {
    var q = locationInput.text.trim()
    if (q === "") {
      clearSearch()
      field.committed("", NaN, NaN)
      locationInput.focus = false
      return
    }
    if (q === field.value) { locationInput.focus = false; return }
    if (suggestions.length > 0 && suggestionsFor === q) { pick(suggestions[0]); return }
    commitOnResult = true
    searchTimer.stop()
    search()
  }

  Timer {
    id: searchTimer
    interval: 350
    onTriggered: field.search()
  }

  Process {
    id: geocodeProc
    running: false
    stdout: SplitParser {
      onRead: function(line) {
        var str = String(line).trim()
        if (!str) return
        var data = null
        try { data = JSON.parse(str) } catch (e) { data = null }
        // Stale answer (a failure too) for text that has since changed: a new
        // lookup is queued, and a pending Enter waits for that one
        if (data && typeof data.query === "string" && data.query !== locationInput.text.trim()) return
        if (!data || data.status !== "ok" || !Array.isArray(data.results)) {
          field.suggestions = []
          field.status = "error"
          field.commitOnResult = false
          return
        }
        field.suggestions = data.results.slice(0, 6)
        field.suggestionsFor = data.query
        field.status = field.suggestions.length ? "" : "none"
        if (field.commitOnResult) {
          field.commitOnResult = false
          if (field.suggestions.length) field.pick(field.suggestions[0])
        }
      }
    }
    onExited: if (field.status === "searching") field.status = "error"
  }

  Text {
    Layout.leftMargin: Style.space(10)
    textFormat: Text.PlainText
    text: "LOCATION"
    font.family: Style.font.family
    font.pixelSize: 9
    font.weight: Font.Bold
    color: Qt.rgba(Commons.Color.foreground.r, Commons.Color.foreground.g, Commons.Color.foreground.b, 0.45)
  }

  Rectangle {
    Layout.fillWidth: true
    Layout.leftMargin: Style.space(6)
    Layout.rightMargin: Style.space(6)
    implicitHeight: 30
    radius: 6
    color: field.card ? field.card.wellColor : "transparent"
    border.width: 1
    border.color: field.status === "none" || field.status === "error" ? Commons.Color.urgent
      : (locationInput.activeFocus ? Commons.Color.accent : Qt.rgba(Commons.Color.foreground.r, Commons.Color.foreground.g, Commons.Color.foreground.b, 0.15))

    MouseArea {
      anchors.fill: parent
      z: -1
      cursorShape: Qt.IBeamCursor
      onClicked: locationInput.forceActiveFocus()
    }

    RowLayout {
      anchors.fill: parent
      anchors.leftMargin: 8
      anchors.rightMargin: 6
      spacing: 6

      Text {
        textFormat: Text.PlainText
        text: field.status === "searching" ? "" : ""
        font.family: Style.font.family
        font.pixelSize: 11
        color: Commons.Color.accent
      }

      TextInput {
        id: locationInput
        Layout.fillWidth: true
        font.family: Style.font.family
        font.pixelSize: 11
        color: Commons.Color.foreground
        clip: true
        selectByMouse: true
        activeFocusOnTab: true
        maximumLength: 80
        text: field.value
        onTextChanged: {
          if (!activeFocus) return
          field.commitOnResult = false
          field.status = ""
          if (text.trim() === field.value || text.trim().length < 2) field.suggestions = []
          else searchTimer.restart()
        }
        onAccepted: field.submit()
        // Escape drops the search before the window shortcut closes anything
        Keys.onShortcutOverride: function(event) {
          event.accepted = (event.key === Qt.Key_Escape && (field.suggestions.length > 0 || text !== field.value))
        }
        Keys.onEscapePressed: function(event) {
          text = field.value
          field.clearSearch()
          event.accepted = true
        }

        Text {
          anchors.fill: parent
          verticalAlignment: Text.AlignVCenter
          visible: !locationInput.text && !locationInput.activeFocus
          textFormat: Text.PlainText
          text: "Omarchy's location — type a city for another"
          font.family: Style.font.family
          font.pixelSize: 10
          color: Qt.rgba(Commons.Color.foreground.r, Commons.Color.foreground.g, Commons.Color.foreground.b, 0.35)
          elide: Text.ElideRight
        }
      }

      // Back to Omarchy's location
      Rectangle {
        visible: locationInput.text !== ""
        Layout.preferredWidth: 18; Layout.preferredHeight: 18; radius: 9
        color: clearMouse.containsMouse ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.3) : "transparent"
        Text {
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: ""
          font.family: Style.font.family
          font.pixelSize: 9
          color: Qt.rgba(Commons.Color.foreground.r, Commons.Color.foreground.g, Commons.Color.foreground.b, 0.6)
        }
        MouseArea {
          id: clearMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: {
            locationInput.text = ""
            field.clearSearch()
            field.committed("", NaN, NaN)
          }
        }
      }
    }
  }

  // What the lookup said
  Text {
    visible: field.status === "none" || field.status === "error" || field.status === "searching"
    Layout.leftMargin: Style.space(10)
    Layout.rightMargin: Style.space(10)
    Layout.fillWidth: true
    textFormat: Text.PlainText
    text: field.status === "searching" ? "Looking up places…"
      : (field.status === "error" ? "Place lookup failed — check the connection"
      : "No place matches \"" + locationInput.text.trim() + "\"")
    font.family: Style.font.family
    font.pixelSize: 9
    color: field.status === "searching" ? Qt.rgba(Commons.Color.foreground.r, Commons.Color.foreground.g, Commons.Color.foreground.b, 0.5) : Commons.Color.urgent
    elide: Text.ElideRight
  }

  // Matches: click one, or Enter for the first
  Repeater {
    model: field.suggestions

    Rectangle {
      id: suggestionRow
      required property var modelData
      required property int index
      Layout.fillWidth: true
      Layout.leftMargin: Style.space(6)
      Layout.rightMargin: Style.space(6)
      implicitHeight: 26
      radius: 6
      color: suggestionMouse.containsMouse ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.25)
        : (index === 0 ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.10) : "transparent")

      RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 8
        anchors.rightMargin: 8
        spacing: 6

        Text {
          textFormat: Text.PlainText
          text: suggestionRow.modelData.name
          font.family: Style.font.family
          font.pixelSize: 11
          font.weight: suggestionRow.index === 0 ? Font.DemiBold : Font.Normal
          color: Commons.Color.foreground
          elide: Text.ElideRight
          Layout.maximumWidth: parent.width * 0.55
        }
        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: [suggestionRow.modelData.region, suggestionRow.modelData.country].filter(function(p) { return p }).join(", ")
          font.family: Style.font.family
          font.pixelSize: 10
          color: Qt.rgba(Commons.Color.foreground.r, Commons.Color.foreground.g, Commons.Color.foreground.b, 0.55)
          elide: Text.ElideRight
        }
      }

      MouseArea {
        id: suggestionMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: field.pick(suggestionRow.modelData)
      }
    }
  }
}
