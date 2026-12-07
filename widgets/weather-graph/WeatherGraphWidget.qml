import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
// Qt 6.12 adds a QtQuick "Color" singleton that wins over qs.Commons.Color in
// these subfolder widgets; reference the shell colours through an alias.
import qs.Commons as Commons
import qs.Ui

import "../../shared"

// Weather Graph — the week at a glance.
//
// Top: a band between each day's low and high, shaded by absolute temperature
// (light blue when cold through yellow and orange to red when hot).
// Bottom: one bar per day for the chance of precipitation, with the expected
// amount under the day name. Data comes from get-weather-week.py (Open-Meteo),
// for the location set in Omarchy's weather panel.
WidgetCard {
  id: wg

  widgetId: "weather_graph"
  title: "Weather Graph"
  icon: "\uf201"
  showHeader: false

  defaultX: 420
  defaultY: 160

  width: 460
  height: 290
  minWidth: 320
  minHeight: 210
  maxWidth: 1000
  maxHeight: 640

  // ---------------------------------------------------------------------------
  // Settings
  // ---------------------------------------------------------------------------
  property bool useCelsius: false

  function applySavedSettings() {
    var c = getSetting("useCelsius", undefined)
    if (c !== undefined) useCelsius = Boolean(c)
  }

  onSettingsLoaded: applySavedSettings()
  Component.onCompleted: {
    applySavedSettings()
    fetchWeather()
  }

  // ---------------------------------------------------------------------------
  // Data
  // ---------------------------------------------------------------------------
  // [{ date: "YYYY-MM-DD", maxF, minF, precipChance (0-100), precipIn }]
  property var days: []
  property string locationName: ""
  property real nowF: NaN
  property bool hasNow: false
  property bool stale: false
  property bool loading: false
  property string errorCode: ""

  readonly property string scriptPath: {
    var u = Qt.resolvedUrl("get-weather-week.py").toString()
    return decodeURIComponent(u.replace(/^file:\/\//, ""))
  }

  property bool pendingForce: false
  function fetchWeather(force) {
    if (weekProc.running) {
      if (force) pendingForce = true
      return
    }
    loading = true
    weekProc.command = force ? [wg.scriptPath, "--refresh"] : [wg.scriptPath]
    weekProc.running = true
  }

  function finite(v) { return typeof v === "number" && isFinite(v) }

  function applyForecast(data) {
    if (!data || data.status !== "ok" || !Array.isArray(data.days)) {
      // Keep the last good forecast on screen; only an empty widget shows the error
      wg.errorCode = (data && typeof data.error === "string") ? data.error.slice(0, 32) : "fetch-failed"
      return
    }
    var list = []
    for (var i = 0; i < data.days.length && list.length < 7; i++) {
      var d = data.days[i]
      if (!d || !/^\d{4}-\d{2}-\d{2}$/.test(String(d.date))) continue
      if (!finite(d.maxF) || !finite(d.minF)) continue
      list.push({
        date: String(d.date),
        maxF: d.maxF,
        minF: Math.min(d.minF, d.maxF),
        precipChance: finite(d.precipChance) ? Math.max(0, Math.min(100, d.precipChance)) : 0,
        precipIn: finite(d.precipIn) ? Math.max(0, d.precipIn) : 0
      })
    }
    if (list.length < 2) {
      wg.errorCode = "fetch-failed"
      return
    }
    wg.errorCode = ""
    wg.days = list
    wg.locationName = String(data.location || "").slice(0, 80)
    wg.hasNow = finite(data.nowF)
    wg.nowF = wg.hasNow ? data.nowF : NaN
    wg.stale = Boolean(data.stale)
  }

  Process {
    id: weekProc
    running: false
    stdout: SplitParser {
      onRead: function(line) {
        var str = String(line).trim()
        if (!str) return
        try {
          wg.applyForecast(JSON.parse(str))
        } catch (e) {
          console.warn("[WeatherGraphWidget] Parse error:", e)
        }
      }
    }
    onExited: {
      wg.loading = false
      if (wg.pendingForce) {
        wg.pendingForce = false
        wg.fetchWeather(true)
      }
    }
  }

  // Daily data moves slowly; this also rolls the chart over at midnight
  Timer {
    interval: 30 * 60 * 1000
    running: true
    repeat: true
    onTriggered: wg.fetchWeather()
  }

  // ---------------------------------------------------------------------------
  // Formatting
  // ---------------------------------------------------------------------------
  function tempText(f) {
    var v = wg.useCelsius ? (f - 32) * 5 / 9 : f
    return Math.round(v) + "°"
  }

  function amountText(inches) {
    if (wg.useCelsius) {
      var mm = inches * 25.4
      if (mm < 0.1) return ""
      return (mm < 10 ? mm.toFixed(1) : Math.round(mm)) + " mm"
    }
    if (inches < 0.005) return ""
    return inches.toFixed(2) + "\""
  }

  readonly property string todayKey: {
    // Re-evaluated with every new forecast
    var _ = wg.days
    var now = new Date()
    function p(n) { return (n < 10 ? "0" : "") + n }
    return now.getFullYear() + "-" + p(now.getMonth() + 1) + "-" + p(now.getDate())
  }

  function dayLabel(dateStr) {
    if (dateStr === wg.todayKey) return "Today"
    var parts = dateStr.split("-")
    var dt = new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]))
    return dt.toLocaleDateString(Qt.locale(Commons.I18n.formatLocale), "ddd")
  }

  // Temperature colour scale, by absolute °F: light blue is cold, red is hot
  readonly property var tempStops: [
    { t: 40, r: 0.56, g: 0.82, b: 1.00 },
    { t: 58, r: 0.95, g: 0.91, b: 0.69 },
    { t: 72, r: 1.00, g: 0.76, b: 0.30 },
    { t: 84, r: 1.00, g: 0.54, b: 0.24 },
    { t: 96, r: 0.94, g: 0.23, b: 0.23 }
  ]

  function tempColor(f) {
    var s = wg.tempStops
    if (f <= s[0].t) return Qt.rgba(s[0].r, s[0].g, s[0].b, 1)
    for (var i = 1; i < s.length; i++) {
      if (f <= s[i].t) {
        var a = s[i - 1], b = s[i]
        var k = (f - a.t) / (b.t - a.t)
        return Qt.rgba(a.r + (b.r - a.r) * k, a.g + (b.g - a.g) * k, a.b + (b.b - a.b) * k, 1)
      }
    }
    var last = s[s.length - 1]
    return Qt.rgba(last.r, last.g, last.b, 1)
  }

  readonly property color rainColor: "#4dabf7"

  // ---------------------------------------------------------------------------
  // Context menu
  // ---------------------------------------------------------------------------
  component MenuRow: Rectangle {
    id: menuRow
    property string glyph: ""
    property string label: ""
    signal triggered()

    Layout.fillWidth: true
    implicitHeight: 28
    radius: 6
    color: rowMouse.containsMouse ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.25) : "transparent"

    RowLayout {
      anchors.fill: parent
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        text: menuRow.glyph
        font.family: Style.font.family
        font.pixelSize: 11
        color: Commons.Color.accent
      }
      Text {
        Layout.fillWidth: true
        textFormat: Text.PlainText
        text: menuRow.label
        font.family: Style.font.family
        font.pixelSize: 11
        color: Commons.Color.foreground
      }
    }

    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: menuRow.triggered()
    }
  }

  customMenuContent: Component {
    ColumnLayout {
      width: parent ? parent.width : 280
      spacing: Style.space(4)

      MenuRow {
        glyph: "\uf2c9"
        label: wg.useCelsius ? "Switch to Fahrenheit (°F, inches)" : "Switch to Celsius (°C, mm)"
        onTriggered: {
          wg.contextMenuOpen = false
          wg.useCelsius = !wg.useCelsius
          wg.saveSetting("useCelsius", wg.useCelsius)
        }
      }
      MenuRow {
        glyph: "\uf021"
        label: "Refresh Forecast Now"
        onTriggered: {
          wg.contextMenuOpen = false
          wg.fetchWeather(true)
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Content
  // ---------------------------------------------------------------------------
  ColumnLayout {
    anchors.fill: parent
    anchors.margins: Style.space(14)
    spacing: Style.space(6)

    RowLayout {
      Layout.fillWidth: true
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        text: "\uf041"
        font.family: Style.font.family
        font.pixelSize: 12
        color: Commons.Color.accent
      }
      Text {
        Layout.fillWidth: true
        textFormat: Text.PlainText
        text: wg.locationName || "Weather"
        font.family: Style.font.family
        font.pixelSize: 13
        font.weight: Font.DemiBold
        color: Commons.Color.foreground
        elide: Text.ElideRight
      }
      Text {
        visible: wg.stale
        textFormat: Text.PlainText
        text: "offline"
        font.family: Style.font.family
        font.pixelSize: 10
        color: wg.fgTint(0.5)
      }
      Text {
        visible: wg.hasNow
        textFormat: Text.PlainText
        text: wg.hasNow ? wg.tempText(wg.nowF) + (wg.useCelsius ? "C" : "F") : ""
        font.family: Style.font.family
        font.pixelSize: 13
        font.weight: Font.Bold
        color: wg.hasNow ? wg.tempColor(wg.nowF) : Commons.Color.foreground
      }
    }

    Item {
      id: chart
      Layout.fillWidth: true
      Layout.fillHeight: true

      readonly property int n: wg.days.length
      readonly property real colW: n > 0 ? width / n : width
      readonly property real labelH: 14
      readonly property bool showAmounts: height >= 170
      readonly property real footerH: labelH + (showAmounts ? 13 : 0) + 2

      // Temperature band region
      readonly property real tempTop: labelH + 4
      readonly property real tempBottom: Math.round(height * 0.52)
      // Precipitation bar region
      readonly property real barTop: tempBottom + labelH + 10 + 13
      readonly property real barBottom: height - footerH - 2
      readonly property real barMaxH: Math.max(6, barBottom - barTop)

      readonly property real tLo: {
        var v = Infinity
        for (var i = 0; i < wg.days.length; i++) v = Math.min(v, wg.days[i].minF)
        return isFinite(v) ? v : 0
      }
      readonly property real tHi: {
        var v = -Infinity
        for (var i = 0; i < wg.days.length; i++) v = Math.max(v, wg.days[i].maxF)
        // A flat week still gets a visible band
        return isFinite(v) ? Math.max(v, tLo + 8) : 1
      }

      function xFor(i) { return colW * (i + 0.5) }
      function yFor(f) { return tempBottom - (f - tLo) / (tHi - tLo) * (tempBottom - tempTop) }

      // Empty / error state
      Text {
        anchors.centerIn: parent
        width: parent.width
        visible: chart.n === 0
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
        text: wg.loading ? "Loading forecast…"
          : (wg.errorCode === "no-location" ? "Set a location in Omarchy's weather panel"
          : "Forecast unavailable")
        font.family: Style.font.family
        font.pixelSize: 12
        color: wg.fgTint(0.6)
      }

      // Today's column
      Rectangle {
        visible: chart.n > 0 && wg.days[0].date === wg.todayKey
        x: 1
        width: chart.colW - 2
        height: chart.height
        radius: 8
        color: wg.fgTint(0.05)
      }

      // Min/max band
      Canvas {
        id: band
        anchors.fill: parent
        visible: chart.n >= 2

        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        Connections {
          target: wg
          function onDaysChanged() { band.requestPaint() }
        }

        // Smooth path through pts (left to right), continuing the current path
        function curveThrough(ctx, pts) {
          for (var i = 0; i < pts.length - 1; i++) {
            var p0 = pts[Math.max(0, i - 1)]
            var p1 = pts[i]
            var p2 = pts[i + 1]
            var p3 = pts[Math.min(pts.length - 1, i + 2)]
            ctx.bezierCurveTo(
              p1.x + (p2.x - p0.x) / 6, p1.y + (p2.y - p0.y) / 6,
              p2.x - (p3.x - p1.x) / 6, p2.y - (p3.y - p1.y) / 6,
              p2.x, p2.y)
          }
        }

        onPaint: {
          var ctx = getContext("2d")
          ctx.reset()
          var count = chart.n
          if (count < 2 || width <= 0 || height <= 0) return

          var hi = [], lo = []
          for (var i = 0; i < count; i++) {
            hi.push({ x: chart.xFor(i), y: chart.yFor(wg.days[i].maxF) })
            lo.push({ x: chart.xFor(i), y: chart.yFor(wg.days[i].minF) })
          }
          var loRev = lo.slice().reverse()

          // Vertical position is temperature, so a vertical gradient sampled
          // from the scale colours every point of the band by how warm it is
          var grad = ctx.createLinearGradient(0, chart.tempTop, 0, chart.tempBottom)
          var steps = 10
          for (var s = 0; s <= steps; s++) {
            var f = chart.tHi - (chart.tHi - chart.tLo) * s / steps
            grad.addColorStop(s / steps, wg.tempColor(f).toString())
          }

          ctx.beginPath()
          ctx.moveTo(hi[0].x, hi[0].y)
          curveThrough(ctx, hi)
          ctx.lineTo(loRev[0].x, loRev[0].y)
          curveThrough(ctx, loRev)
          ctx.closePath()
          ctx.globalAlpha = 0.7
          ctx.fillStyle = grad
          ctx.fill()

          ctx.globalAlpha = 1
          ctx.lineWidth = 2
          ctx.lineJoin = "round"
          ctx.strokeStyle = grad
          ctx.beginPath()
          ctx.moveTo(hi[0].x, hi[0].y)
          curveThrough(ctx, hi)
          ctx.stroke()
          ctx.beginPath()
          ctx.moveTo(lo[0].x, lo[0].y)
          curveThrough(ctx, lo)
          ctx.stroke()
        }
      }

      // Baseline under the precipitation bars
      Rectangle {
        visible: chart.n > 0
        x: 0
        y: chart.barBottom
        width: chart.width
        height: 1
        color: wg.fgTint(0.12)
      }

      Repeater {
        model: wg.days

        Item {
          id: dayCol
          required property var modelData
          required property int index

          x: chart.colW * index
          width: chart.colW
          height: chart.height

          readonly property real hiY: chart.yFor(modelData.maxF)
          readonly property real loY: chart.yFor(modelData.minF)
          readonly property real barH: Math.round(chart.barMaxH * modelData.precipChance / 100)
          readonly property bool wet: modelData.precipChance >= 1

          // High
          Text {
            anchors.horizontalCenter: parent.horizontalCenter
            y: dayCol.hiY - height - 4
            textFormat: Text.PlainText
            text: wg.tempText(dayCol.modelData.maxF)
            font.family: Style.font.family
            font.pixelSize: 11
            font.weight: Font.Bold
            color: Commons.Color.foreground
          }
          Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            y: dayCol.hiY - 3
            width: 6; height: 6; radius: 3
            color: wg.tempColor(dayCol.modelData.maxF)
          }

          // Low
          Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            y: dayCol.loY - 3
            width: 6; height: 6; radius: 3
            color: wg.tempColor(dayCol.modelData.minF)
          }
          Text {
            anchors.horizontalCenter: parent.horizontalCenter
            y: dayCol.loY + 5
            textFormat: Text.PlainText
            text: wg.tempText(dayCol.modelData.minF)
            font.family: Style.font.family
            font.pixelSize: 11
            color: wg.fgTint(0.7)
          }

          // Chance of precipitation
          Rectangle {
            id: bar
            anchors.horizontalCenter: parent.horizontalCenter
            y: chart.barBottom - height
            width: Math.max(8, Math.min(34, chart.colW * 0.42))
            height: dayCol.wet ? Math.max(2, dayCol.barH) : 0
            radius: Math.min(4, height / 2)
            color: wg.rainColor
            opacity: 0.45 + 0.5 * dayCol.modelData.precipChance / 100
          }
          Text {
            anchors.horizontalCenter: parent.horizontalCenter
            y: bar.y - height - 2
            textFormat: Text.PlainText
            text: Math.round(dayCol.modelData.precipChance) + "%"
            font.family: Style.font.family
            font.pixelSize: 10
            font.weight: dayCol.wet ? Font.DemiBold : Font.Normal
            color: dayCol.wet ? wg.rainColor : wg.fgTint(0.35)
          }

          // Day + expected amount
          Text {
            anchors.horizontalCenter: parent.horizontalCenter
            y: chart.barBottom + 4
            textFormat: Text.PlainText
            text: wg.dayLabel(dayCol.modelData.date)
            font.family: Style.font.family
            font.pixelSize: 11
            font.weight: dayCol.modelData.date === wg.todayKey ? Font.Bold : Font.Normal
            color: dayCol.modelData.date === wg.todayKey ? Commons.Color.foreground : wg.fgTint(0.75)
          }
          Text {
            visible: chart.showAmounts
            anchors.horizontalCenter: parent.horizontalCenter
            y: chart.barBottom + 4 + chart.labelH
            textFormat: Text.PlainText
            text: wg.amountText(dayCol.modelData.precipIn)
            font.family: Style.font.family
            font.pixelSize: 9
            color: wg.fgTint(0.5)
          }
        }
      }
    }
  }
}
