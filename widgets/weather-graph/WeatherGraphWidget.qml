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
  // "week": 7 daily columns. "day": the next 24 hours in 3-hour columns.
  property string view: "week"
  property bool showFreezeLine: true
  // Row of wind arrows between the temperatures and the rain bars
  property bool showWind: true
  // Rain / snow bars, their percentages and the amounts under the labels.
  // Hidden, the temperature graph takes their room.
  property bool showPrecip: true
  // Feels-like: a dashed line, drawn when any column on screen is feelsGapF
  // or more off the real temperature, and "feels" beside the current temperature
  property bool showFeels: true
  readonly property real feelsGapF: 3

  // Whether a column's feels-like is far enough off to matter
  function feelsOff(pt) {
    return pt.hasFeels && Math.abs(pt.feelsF - pt.feelsRefF) >= wg.feelsGapF
  }
  // The line is all or nothing: one column far enough off draws it through
  // every column, so it never breaks where it comes close to the real value
  readonly property bool feelsDrawn: {
    if (!showFeels) return false
    for (var i = 0; i < points.length; i++) if (feelsOff(points[i])) return true
    return false
  }
  function feelsShown(pt) { return wg.feelsDrawn && pt.hasFeels }
  // A place of this widget's own ("" = Omarchy's weather panel location),
  // with the coordinates the Location field resolved it to
  property string location: ""
  property real locationLat: NaN
  property real locationLon: NaN
  readonly property bool hasCoords: isFinite(locationLat) && isFinite(locationLon)

  function setLocation(label, lat, lon) {
    label = String(label || "").trim().slice(0, 80)
    var la = (label && typeof lat === "number" && isFinite(lat)) ? lat : NaN
    var lo = (label && typeof lon === "number" && isFinite(lon)) ? lon : NaN
    if (label === location && ((isNaN(la) && isNaN(locationLat)) || la === locationLat) && ((isNaN(lo) && isNaN(locationLon)) || lo === locationLon)) return
    location = label
    locationLat = la
    locationLon = lo
    saveSettings({ location: label, locationLat: isNaN(la) ? null : la, locationLon: isNaN(lo) ? null : lo })
    fetchWeather(true)
  }

  function toggleUnits() {
    useCelsius = !useCelsius
    saveSetting("useCelsius", useCelsius)
  }

  function setView(v) {
    if (v === view) return
    dayOffset = 0
    view = v
    saveSetting("view", v)
  }

  function applySavedSettings() {
    var c = getSetting("useCelsius", undefined)
    if (c !== undefined) useCelsius = Boolean(c)
    view = getSetting("view", "week") === "day" ? "day" : "week"
    showFreezeLine = Boolean(getSetting("showFreezeLine", true))
    showWind = Boolean(getSetting("showWind", true))
    showPrecip = Boolean(getSetting("showPrecip", true))
    showFeels = Boolean(getSetting("showFeels", true))
    var loc = String(getSetting("location", "") || "").trim().slice(0, 80)
    var la = Number(getSetting("locationLat", NaN)), lo = Number(getSetting("locationLon", NaN))
    if (!loc || !isFinite(la) || !isFinite(lo)) { la = NaN; lo = NaN }
    if (loc !== location || !((isNaN(la) && isNaN(locationLat)) || la === locationLat) || !((isNaN(lo) && isNaN(locationLon)) || lo === locationLon)) {
      location = loc
      locationLat = la
      locationLon = lo
      // Settings arrive after the first poll has started; that poll was for
      // the wrong place, so follow it with one for this one. Not forced: the
      // scripts cache per place, and the copies on other monitors share it.
      if (loading) pendingFetch = true
      else fetchWeather()
    }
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
  // Day view, page 0: the next 24 hours from now
  property var hours: []
  // Day view, pages 1..n: the calendar days after today, [{ key: date, points }]
  property var dayPages: []
  // Which day-view page is showing; the mouse wheel moves it
  property int dayOffset: 0
  readonly property bool dayView: view === "day" && hours.length >= 2
  readonly property var dayPoints: (dayOffset > 0 && dayOffset <= dayPages.length) ? dayPages[dayOffset - 1].points : hours
  // The columns on screen
  readonly property var points: dayView ? dayPoints : days
  // Key of the column that holds the present moment ("" when it is off screen)
  readonly property string nowKey: !dayView ? todayKey : (dayOffset === 0 && hours.length > 0 ? hours[0].key : "")

  function scrollDays(step) {
    if (!dayView) return
    dayOffset = Math.max(0, Math.min(dayPages.length, dayOffset + step))
  }

  // Minutes from midnight of the stamp's own date, as hours and minutes
  function stampParts(key) {
    var m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/.exec(key)
    return m ? { date: m[1] + "-" + m[2] + "-" + m[3], mins: Number(m[4]) * 60 + Number(m[5]) } : null
  }

  // Dawn and dusk inside the day-view window: [{ hours (from the first
  // column's start), kind: "dawn" | "dusk", mins }]. The columns are 3-hour
  // buckets, so column i starts hours = 3 * i.
  readonly property var sunMarks: {
    if (!dayView || dayPoints.length < 2) return []
    var first = stampParts(dayPoints[0].key)
    if (!first) return []
    var span = dayPoints.length * 3
    var firstDay = new Date(Number(first.date.slice(0, 4)), Number(first.date.slice(5, 7)) - 1, Number(first.date.slice(8, 10)))
    var marks = []
    for (var i = 0; i < days.length; i++) {
      var d = days[i]
      var kinds = [["dawn", d.sunrise], ["dusk", d.sunset]]
      for (var k = 0; k < kinds.length; k++) {
        var p = stampParts(kinds[k][1])
        if (!p) continue
        var dt = new Date(Number(p.date.slice(0, 4)), Number(p.date.slice(5, 7)) - 1, Number(p.date.slice(8, 10)))
        var dayDiff = Math.round((dt - firstDay) / 86400000)
        var hours = dayDiff * 24 + (p.mins - first.mins) / 60
        // Columns are drawn at their centres, so the chart's right edge is
        // half a column (1.5 h) short of the window's end
        if (hours >= 0 && hours <= span - 1.5) marks.push({ hours: hours, kind: kinds[k][0], mins: p.mins })
      }
    }
    return marks
  }

  // Name of the day the day view shows
  readonly property string dayTitle: {
    if (!dayView || dayOffset > dayPages.length) return ""
    if (dayOffset === 0) return "Today"
    if (dayOffset === 1) return "Tomorrow"
    var parts = dayPages[dayOffset - 1].key.split("-")
    var dt = new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]))
    return dt.toLocaleDateString(Qt.locale(Commons.I18n.formatLocale), "ddd MMM d")
  }
  property string locationName: ""
  // Today's date where the forecast is for ("" when the script did not say)
  property string forecastToday: ""
  // Where the forecast is for, for the map button (NaN = unknown)
  property real mapLat: NaN
  property real mapLon: NaN
  readonly property bool hasMap: isFinite(mapLat) && isFinite(mapLon)

  // Animated rain and wind map of the place, in the browser
  function openMap() {
    if (!hasMap) return
    var at = mapLat.toFixed(2) + "," + mapLon.toFixed(2)
    Quickshell.execDetached(["xdg-open", "https://www.windy.com/?rain," + at + ",8"])
  }
  property real nowF: NaN
  property bool hasNow: false
  property real nowFeelsF: NaN
  // Shown beside the current temperature only when the rounded numbers differ
  readonly property bool nowFeelsDiffers: showFeels && hasNow && isFinite(nowFeelsF) && tempText(nowFeelsF) !== tempText(nowF)
  property bool stale: false
  property bool loading: false
  property string errorCode: ""

  readonly property string scriptPath: {
    var u = Qt.resolvedUrl("get-weather-week.py").toString()
    return decodeURIComponent(u.replace(/^file:\/\//, ""))
  }

  property bool pendingForce: false
  // A plain (cached) fetch to run when the current poll exits
  property bool pendingFetch: false
  // The place the running poll asked about; its answer is dropped when the
  // widget's place has changed since
  readonly property string placeKey: location + "|" + locationLat + "|" + locationLon
  property string polledPlace: ""
  // The forecast on screen is the old place's. Dropped at once, so a fetch
  // that fails for the new place shows its error and not the old town's data.
  onPlaceKeyChanged: {
    dayPages = []
    hours = []
    days = []
    locationName = ""
    forecastToday = ""
    mapLat = NaN
    mapLon = NaN
    hasNow = false
    nowF = NaN
    nowFeelsF = NaN
    stale = false
    errorCode = ""
  }
  function fetchWeather(force) {
    if (weekProc.running) {
      if (force) pendingForce = true
      return
    }
    polledPlace = placeKey
    loading = true
    var args = [wg.scriptPath]
    if (wg.location) {
      args.push("--location", wg.location)
      if (wg.hasCoords) args.push("--coords", wg.locationLat + "," + wg.locationLon)
    }
    if (force) args.push("--refresh")
    weekProc.command = args
    weekProc.running = true
  }

  function finite(v) { return typeof v === "number" && isFinite(v) }

  // Validated copy of a list of columns from the script
  function parsePoints(arr, keyPattern, limit) {
    var list = []
    if (!Array.isArray(arr)) return list
    for (var i = 0; i < arr.length && list.length < limit; i++) {
      var d = arr[i]
      if (!d || !keyPattern.test(String(d.key))) continue
      if (!finite(d.maxF) || !finite(d.minF)) continue
      var stamp = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/
      list.push({
        key: String(d.key),
        maxF: d.maxF,
        minF: Math.min(d.minF, d.maxF),
        precipChance: finite(d.precipChance) ? Math.max(0, Math.min(100, d.precipChance)) : 0,
        precipIn: finite(d.precipIn) ? Math.max(0, d.precipIn) : 0,
        snowIn: finite(d.snowIn) ? Math.max(0, d.snowIn) : 0,
        // Wind: -1 = not reported. windDir is where it blows FROM, in degrees.
        windMph: finite(d.windMph) ? Math.max(0, Math.min(300, d.windMph)) : -1,
        gustMph: finite(d.gustMph) ? Math.max(0, Math.min(300, d.gustMph)) : -1,
        windDir: finite(d.windDir) ? ((d.windDir % 360) + 360) % 360 : -1,
        // Feels-like, and the real temperature it is compared with
        hasFeels: finite(d.feelsF) && finite(d.feelsRefF),
        feelsF: finite(d.feelsF) ? Math.max(-200, Math.min(200, d.feelsF)) : 0,
        feelsRefF: finite(d.feelsRefF) ? d.feelsRefF : 0,
        // Daily entries only: local-time stamps of dawn and dusk
        sunrise: stamp.test(String(d.sunrise)) ? String(d.sunrise) : "",
        sunset: stamp.test(String(d.sunset)) ? String(d.sunset) : ""
      })
    }
    return list
  }

  function applyForecast(data) {
    if (!data || data.status !== "ok") {
      // Keep the last good forecast on screen; only an empty widget shows the error
      wg.errorCode = (data && typeof data.error === "string") ? data.error.slice(0, 32) : "fetch-failed"
      return
    }
    var list = parsePoints(data.days, /^\d{4}-\d{2}-\d{2}$/, 7)
    if (list.length < 2) {
      wg.errorCode = "fetch-failed"
      return
    }
    wg.errorCode = ""
    wg.days = list
    wg.hours = parsePoints(data.hours, /^\d{4}-\d{2}-\d{2}T\d{2}:00$/, 8)
    var pages = []
    if (Array.isArray(data.dayPages)) {
      for (var i = 0; i < data.dayPages.length && pages.length < 6; i++) {
        var page = data.dayPages[i]
        if (!page || !/^\d{4}-\d{2}-\d{2}$/.test(String(page.key))) continue
        var cols = parsePoints(page.points, /^\d{4}-\d{2}-\d{2}T\d{2}:00$/, 8)
        if (cols.length >= 2) pages.push({ key: String(page.key), points: cols })
      }
    }
    wg.dayPages = pages
    if (wg.dayOffset > pages.length) wg.dayOffset = pages.length
    wg.locationName = String(data.location || "").slice(0, 80)
    var okMap = finite(data.lat) && finite(data.lon) && Math.abs(data.lat) <= 90 && Math.abs(data.lon) <= 180
    wg.mapLat = okMap ? data.lat : NaN
    wg.mapLon = okMap ? data.lon : NaN
    wg.forecastToday = /^\d{4}-\d{2}-\d{2}$/.test(String(data.today)) ? String(data.today) : ""
    wg.hasNow = finite(data.nowF)
    wg.nowF = wg.hasNow ? data.nowF : NaN
    wg.nowFeelsF = finite(data.nowFeelsF) ? data.nowFeelsF : NaN
    wg.stale = Boolean(data.stale)
  }

  Process {
    id: weekProc
    running: false
    stdout: SplitParser {
      onRead: function(line) {
        var str = String(line).trim()
        if (!str) return
        if (wg.polledPlace !== wg.placeKey) return
        try {
          wg.applyForecast(JSON.parse(str))
        } catch (e) {
          console.warn("[WeatherGraphWidget] Parse error:", e)
        }
      }
    }
    onExited: {
      wg.loading = false
      var forced = wg.pendingForce
      if (forced || wg.pendingFetch) {
        wg.pendingForce = false
        wg.pendingFetch = false
        wg.fetchWeather(forced)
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
    // The day keys are dates at the forecast's location, which this machine's
    // clock does not know; its own date is only the fallback.
    if (wg.forecastToday) return wg.forecastToday
    // Re-evaluated with every new forecast
    var _ = wg.days
    var now = new Date()
    function p(n) { return (n < 10 ? "0" : "") + n }
    return now.getFullYear() + "-" + p(now.getMonth() + 1) + "-" + p(now.getDate())
  }

  function pointLabel(key) {
    if (key === wg.nowKey) return wg.dayView ? "Now" : "Today"
    var loc = Qt.locale(Commons.I18n.formatLocale)
    var m = /^(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}))?/.exec(key)
    if (!m) return ""
    if (m[4] === undefined) {
      return new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3])).toLocaleDateString(loc, "ddd")
    }
    var dt = new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]), Number(m[4]))
    var twelveHour = /a/i.test(loc.timeFormat(Locale.ShortFormat))
    return dt.toLocaleTimeString(loc, twelveHour ? "h AP" : "HH:00")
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
  readonly property color snowColor: "#dbeafe"

  // Mostly snow: its water equivalent (about a tenth of the depth) is at
  // least half of all the precipitation in the column
  function isSnow(pt) {
    return pt.snowIn >= 0.1 && pt.snowIn / 10 >= pt.precipIn / 2
  }

  // Snow depth: inches, or cm with metric units
  function snowText(inches) {
    if (wg.useCelsius) {
      var cm = inches * 2.54
      if (cm < 0.1) return ""
      return (cm < 10 ? cm.toFixed(1) : Math.round(cm)) + " cm"
    }
    if (inches < 0.05) return ""
    return (inches < 10 ? inches.toFixed(1) : Math.round(inches)) + "\""
  }

  // Wind speed in the units in use: mph, or km/h with metric units
  function windSpeedText(mph) {
    return wg.useCelsius ? Math.round(mph * 1.609344) + " km/h" : Math.round(mph) + " mph"
  }

  readonly property var compassNames: ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]

  // "NW wind 12 mph, gusts 21 mph"
  function windTip(pt) {
    var from = pt.windDir >= 0 ? wg.compassNames[Math.round(pt.windDir / 45) % 8] + " wind " : "Wind "
    var text = from + wg.windSpeedText(pt.windMph)
    if (pt.gustMph > pt.windMph + 1) text += ", gusts " + wg.windSpeedText(pt.gustMph)
    return text
  }

  // Freezing line: drawn (unless switched off) when the low on screen is at or
  // below freezeNearF, i.e. within 10°F of freezing (a drawn feels-like counts)
  readonly property real freezeF: 32
  readonly property real freezeNearF: 42
  readonly property color freezeColor: "#8fd0ff"
  readonly property color dawnColor: "#ffb347"
  readonly property color duskColor: "#b197fc"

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
          wg.toggleUnits()
        }
      }
      MenuRow {
        glyph: "\uf2dc"
        label: wg.showFreezeLine ? "Hide Freezing Line" : "Show Freezing Line"
        onTriggered: {
          wg.contextMenuOpen = false
          wg.showFreezeLine = !wg.showFreezeLine
          wg.saveSetting("showFreezeLine", wg.showFreezeLine)
        }
      }
      // The header's Day / Week switch is dropped on a narrow card
      MenuRow {
        glyph: "\uf073"
        label: wg.dayView ? "Week View" : "Day View"
        onTriggered: {
          wg.contextMenuOpen = false
          wg.setView(wg.dayView ? "week" : "day")
        }
      }
      MenuRow {
        glyph: "\uf2c9"
        label: wg.showFeels ? "Hide Feels Like" : "Show Feels Like"
        onTriggered: {
          wg.contextMenuOpen = false
          wg.showFeels = !wg.showFeels
          wg.saveSetting("showFeels", wg.showFeels)
        }
      }
      MenuRow {
        glyph: "\uf124"
        label: wg.showWind ? "Hide Wind" : "Show Wind"
        onTriggered: {
          wg.contextMenuOpen = false
          wg.showWind = !wg.showWind
          wg.saveSetting("showWind", wg.showWind)
        }
      }
      MenuRow {
        glyph: "\uf0e9"
        label: wg.showPrecip ? "Hide Precipitation" : "Show Precipitation"
        onTriggered: {
          wg.contextMenuOpen = false
          wg.showPrecip = !wg.showPrecip
          wg.saveSetting("showPrecip", wg.showPrecip)
        }
      }
      MenuRow {
        visible: wg.hasMap
        glyph: "\uf279"
        label: "Open Weather Map in Browser"
        onTriggered: {
          wg.contextMenuOpen = false
          wg.openMap()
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
      MenuLocationField {
        card: wg
        value: wg.location
        onCommitted: function(label, lat, lon) { wg.setLocation(label, lat, lon) }
      }
    }
  }

  // Unlocked (move) mode: the header shows remove and move buttons
  readonly property bool unlocked: Boolean(rootRef && rootRef.layoutEditMode)

  // One tooltip for the card: a hover sets what it says and where it sits
  // (card coordinates, top-left of the box); it appears after a short delay.
  property string tipText: ""
  property real tipX: 0
  property real tipY: 0

  // The item whose hover the tooltip answers. Moving straight from one target
  // to the next can report the new hover before the old one ends; that late
  // hide must not cancel the new target's tooltip.
  property var tipOwner: null

  function showTip(text, x, y, owner) {
    tipOwner = owner || null
    tipText = text
    tipX = Math.max(4, Math.min(wg.width - locationTooltip.width - 4, x))
    tipY = Math.max(4, Math.min(wg.height - locationTooltip.height - 4, y))
    tipTimer.restart()
  }
  function hideTip(owner) {
    if (owner && tipOwner !== owner) return
    tipOwner = null
    tipTimer.stop()
    tipTimer.shown = false
  }

  // The place name in the header: the full label and whether it is this
  // widget's own place or Omarchy's
  readonly property string locationTip: {
    var where = wg.locationName || "Weather"
    if (!wg.location) return where + "\nOmarchy's weather location"
    var coords = wg.hasCoords ? ("\n" + wg.locationLat.toFixed(2) + ", " + wg.locationLon.toFixed(2)) : ""
    return where + "\nThis widget's own location" + coords
  }

  // "7:29 AM" / "07:29" for a minute of the day, in the locale's clock style
  function clockText(mins) {
    var loc = Qt.locale(Commons.I18n.formatLocale)
    var twelveHour = /a/i.test(loc.timeFormat(Locale.ShortFormat))
    var dt = new Date(2000, 0, 1, Math.floor(mins / 60), mins % 60)
    return dt.toLocaleTimeString(loc, twelveHour ? "h:mm AP" : "HH:mm")
  }

  Rectangle {
    id: locationTooltip
    visible: opacity > 0
    opacity: tipTimer.shown ? 1 : 0
    z: 50
    x: wg.tipX
    y: wg.tipY
    width: tipLabel.implicitWidth + 20
    height: tipLabel.implicitHeight + 12
    radius: 8
    color: Commons.Color.tooltip.background
    border.width: 1
    border.color: Commons.Color.tooltip.border
    Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }

    Text {
      id: tipLabel
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: wg.tipText
      font.family: Style.font.family
      font.pixelSize: 10
      lineHeight: 1.25
      color: Commons.Color.tooltip.text
    }

    Timer {
      id: tipTimer
      property bool shown: false
      interval: 450
      onTriggered: shown = true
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
      id: headerRow
      Layout.fillWidth: true
      // Never wider than the card: a row that asks for more would widen the
      // whole column and push the chart's right side out of the card
      Layout.minimumWidth: 0
      spacing: Style.space(8)

      // What fits beside the parts that always show (pin, place name, day
      // title, temperature, and the remove and move buttons while unlocked).
      // The extras take the room that is left, most useful first.
      readonly property var fits: {
        var gap = spacing
        var used = 12 + gap + Math.min(36, Math.ceil(headerTitle.implicitWidth)) + gap   // pin, place name, spacer
        if (wg.dayTitle !== "") used += dayTitleMetrics.advanceWidth + gap
        if (staleText.visible) used += staleText.implicitWidth + gap
        if (wg.hasNow) used += nowTempText.implicitWidth + 10 + gap
        if (wg.unlocked) used += 2 * (22 + gap)
        var room = width
        var out = { view: false, feels: false, map: false, current: false }
        if (used + viewSwitch.implicitWidth + gap <= room) { out.view = true; used += viewSwitch.implicitWidth + gap }
        if (wg.nowFeelsDiffers && used + nowFeelsText.implicitWidth + 5 <= room) { out.feels = true; used += nowFeelsText.implicitWidth + 5 }
        if (wg.hasMap && used + 20 + gap <= room) { out.map = true; used += 20 + gap }
        if (wg.hasNow && used + currentLabel.implicitWidth + gap <= room) out.current = true
        return out
      }

      Text {
        textFormat: Text.PlainText
        text: "\uf041"
        font.family: Style.font.family
        font.pixelSize: 12
        color: Commons.Color.accent
      }
      Text {
        id: headerTitle
        // Shrinks and elides first, so the date beside it always keeps its room
        Layout.fillWidth: true
        Layout.maximumWidth: Math.ceil(implicitWidth)
        Layout.minimumWidth: 24
        textFormat: Text.PlainText
        text: wg.locationName || "Weather"
        font.family: Style.font.family
        font.pixelSize: 13
        font.weight: Font.DemiBold
        color: Commons.Color.foreground
        elide: Text.ElideRight

        // Hovering the (often elided) place name shows where the forecast is for
        HoverHandler {
          id: titleHover
          cursorShape: Qt.WhatsThisCursor
          onHoveredChanged: {
            if (hovered) {
              var pos = headerTitle.mapToItem(wg, 0, headerTitle.height + 4)
              wg.showTip(wg.locationTip, pos.x, pos.y, headerTitle)
            } else {
              wg.hideTip(headerTitle)
            }
          }
        }
      }
      // Map button: opens an animated weather map of the place
      Rectangle {
        id: mapButton
        visible: headerRow.fits.map
        implicitWidth: 20
        implicitHeight: 22
        radius: 6
        color: mapHover.hovered ? wg.fgTint(0.12) : "transparent"

        Text {
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: "\uf279"
          font.family: Style.font.family
          font.pixelSize: 12
          color: mapHover.hovered ? Commons.Color.accent : wg.fgTint(0.7)
        }
        HoverHandler {
          id: mapHover
          cursorShape: Qt.PointingHandCursor
          onHoveredChanged: {
            if (hovered) {
              var pos = mapButton.mapToItem(wg, 0, mapButton.height + 4)
              wg.showTip("Open animated weather map", pos.x, pos.y, mapButton)
            } else {
              wg.hideTip(mapButton)
            }
          }
        }
        TapHandler {
          onTapped: {
            wg.hideTip()
            wg.openMap()
          }
        }
      }
      // Day a scrolled-ahead page shows; never elided
      // The day title at its widest (with the separator it shows when the
      // map button is hidden). Measured apart from the Text, whose own width
      // depends on what `fits` decides.
      TextMetrics {
        id: dayTitleMetrics
        font: dayTitleText.font
        text: "·  " + wg.dayTitle
      }
      Text {
        id: dayTitleText
        visible: wg.dayTitle !== ""
        textFormat: Text.PlainText
        // The map button beside it separates it from the place name
        text: (mapButton.visible ? "" : "·  ") + wg.dayTitle
        font.family: Style.font.family
        font.pixelSize: 13
        font.weight: Font.DemiBold
        color: Commons.Color.foreground
      }
      Item { Layout.fillWidth: true }
      // Day / Week slider
      Rectangle {
        id: viewSwitch
        // Dropped when the card is too narrow; the right-click menu still switches
        visible: headerRow.fits.view
        readonly property real segW: 44
        implicitWidth: segW * 2 + 4
        implicitHeight: 22
        radius: height / 2
        color: wg.fgTint(0.07)
        border.width: 1
        border.color: wg.fgTint(0.10)

        Rectangle {
          x: 2 + (wg.view === "day" ? 0 : viewSwitch.segW)
          y: 2
          width: viewSwitch.segW
          height: parent.height - 4
          radius: height / 2
          color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.35)
          Behavior on x { NumberAnimation { duration: Style.duration(150); easing.type: Easing.OutCubic } }
        }

        Repeater {
          model: [{ id: "day", label: "Day" }, { id: "week", label: "Week" }]

          Item {
            id: seg
            required property var modelData
            required property int index
            x: 2 + viewSwitch.segW * index
            width: viewSwitch.segW
            height: viewSwitch.height

            Text {
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: seg.modelData.label
              font.family: Style.font.family
              font.pixelSize: 10
              font.weight: wg.view === seg.modelData.id ? Font.Bold : Font.Normal
              color: wg.view === seg.modelData.id ? Commons.Color.foreground : wg.fgTint(0.6)
            }
            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.PointingHandCursor
              onClicked: wg.setView(seg.modelData.id)
            }
          }
        }
      }

      Text {
        id: staleText
        visible: wg.stale
        textFormat: Text.PlainText
        text: "offline"
        font.family: Style.font.family
        font.pixelSize: 10
        color: wg.fgTint(0.5)
      }
      Text {
        id: currentLabel
        visible: headerRow.fits.current
        textFormat: Text.PlainText
        text: "Current"
        font.family: Style.font.family
        font.pixelSize: 11
        color: wg.fgTint(0.6)
      }
      // Clicking the temperature flips °F / °C. The feels-like reading sits
      // inside the button, so it is part of what the click converts.
      Rectangle {
        visible: wg.hasNow
        implicitWidth: nowTempRow.implicitWidth + 10
        implicitHeight: 22
        radius: 6
        color: nowTempMouse.containsMouse ? wg.fgTint(0.10) : "transparent"

        Row {
          id: nowTempRow
          anchors.centerIn: parent
          spacing: 5

          Text {
            id: nowTempText
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: wg.hasNow ? wg.tempText(wg.nowF) + (wg.useCelsius ? "C" : "F") : ""
            font.family: Style.font.family
            font.pixelSize: 13
            font.weight: Font.Bold
            color: wg.hasNow ? wg.tempColor(wg.nowF) : Commons.Color.foreground
          }
          Text {
            id: nowFeelsText
            visible: headerRow.fits.feels
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: wg.nowFeelsDiffers ? "feels " + wg.tempText(wg.nowFeelsF) : ""
            font.family: Style.font.family
            font.pixelSize: 11
            color: wg.nowFeelsDiffers ? wg.tempColor(wg.nowFeelsF) : Commons.Color.foreground
          }
        }
        MouseArea {
          id: nowTempMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: wg.toggleUnits()
        }
      }
      // Unlocked (move) mode: take the widget off this monitor's desktop
      Rectangle {
        visible: wg.unlocked
        implicitWidth: 22
        implicitHeight: 22
        radius: 11
        color: closeGraphMouse.containsMouse ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.35) : wg.fgTint(0.08)
        border.color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.5)
        border.width: 1

        Text {
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: "\uf00d"
          font.family: Style.font.family
          font.pixelSize: 10
          color: Commons.Color.urgent
        }

        MouseArea {
          id: closeGraphMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: {
            if (wg.rootRef && wg.rootRef.toggleWidgetEnabled) {
              wg.rootRef.toggleWidgetEnabled(wg.widgetId, false, wg.monitorName)
            }
          }
        }
      }
      // Unlocked (move) mode: drag the widget by this grip
      Rectangle {
        visible: wg.unlocked
        implicitWidth: 22
        implicitHeight: 22
        radius: 11
        color: graphGripArea.containsMouse ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.35) : wg.fgTint(0.08)
        border.color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.5)
        border.width: 1

        Text {
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: "\uf0b2"
          font.family: Style.font.family
          font.pixelSize: 10
          color: Commons.Color.accent
        }

        MouseArea {
          id: graphGripArea
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.SizeAllCursor
          drag.target: wg.targetItem
          drag.axis: Drag.XAndYAxis
          drag.minimumX: 10
          drag.maximumX: Math.max(10, wg.screenWidth - wg.width - 10)
          drag.minimumY: 10
          drag.maximumY: Math.max(10, wg.screenHeight - wg.height - 10)

          onPressed: wg.customGripDragging = true
          onReleased: function() {
            wg.customGripDragging = false
            var maxX = Math.max(10, wg.screenWidth - wg.width - 10)
            var maxY = Math.max(10, wg.screenHeight - wg.height - 10)
            var snappedX = Math.max(10, Math.min(maxX, wg.snapVal(wg.targetItem.x)))
            var snappedY = Math.max(10, Math.min(maxY, wg.snapVal(wg.targetItem.y)))
            wg.targetItem.x = snappedX
            wg.targetItem.y = snappedY
            if (wg.rootRef && wg.rootRef.saveWidgetPos) {
              wg.rootRef.saveWidgetPos(wg.widgetId, snappedX, snappedY, wg.snapVal(wg.width), wg.snapVal(wg.height), wg.monitorName)
            }
          }
          onCanceled: wg.customGripDragging = false
        }
      }
    }

    Item {
      id: chart
      Layout.fillWidth: true
      Layout.fillHeight: true

      readonly property int n: wg.points.length
      readonly property real colW: n > 0 ? width / n : width
      readonly property real labelH: 14
      readonly property bool showAmounts: wg.showPrecip && height >= 170
      readonly property real footerH: labelH + (showAmounts ? 13 : 0) + 2

      // Temperature band region
      readonly property real tempTop: labelH + 4
      readonly property real tempBottom: wg.showPrecip
        ? Math.round(height * 0.52)
        // No bars: the graph runs down to the wind row (or the day labels)
        : Math.round(barBottom - 4 - (windH > 0 ? windH + 3 : 0) - labelH - 6)
      // Precipitation bar region
      // Wind arrows get a row of their own under the low temperatures
      readonly property real windH: wg.showWind ? 16 : 0
      // Thin rule between the temperature graph and the wind / rain area
      readonly property real dividerY: tempBottom + labelH + 6
      readonly property real windY: dividerY + 3
      readonly property real barTop: dividerY + 4 + 13 + 3 + windH
      readonly property real barBottom: height - footerH - 2
      readonly property real barMaxH: Math.max(6, barBottom - barTop)

      readonly property real tLo: {
        var v = Infinity
        for (var i = 0; i < wg.points.length; i++) {
          v = Math.min(v, wg.points[i].minF)
          if (wg.feelsShown(wg.points[i])) v = Math.min(v, wg.points[i].feelsF)
        }
        if (!isFinite(v)) return 0
        // In a cool spell the scale reaches down to freezing so its line shows
        return (wg.showFreezeLine && v <= wg.freezeNearF) ? Math.min(v, wg.freezeF) : v
      }
      readonly property bool showFreeze: wg.showFreezeLine && n >= 2 && tLo <= wg.freezeF && tHi >= wg.freezeF
      readonly property real freezeY: yFor(wg.freezeF)
      readonly property real tHi: {
        var v = -Infinity
        for (var i = 0; i < wg.points.length; i++) {
          v = Math.max(v, wg.points[i].maxF)
          if (wg.feelsShown(wg.points[i])) v = Math.max(v, wg.points[i].feelsF)
        }
        // A flat week still gets a visible band
        return isFinite(v) ? Math.max(v, tLo + 8) : 1
      }

      // Day view: the wheel steps through the days ahead (down = later)
      WheelHandler {
        enabled: wg.dayView
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        property real pending: 0
        onWheel: function(event) {
          var d = Math.abs(event.angleDelta.y) >= Math.abs(event.angleDelta.x) ? event.angleDelta.y : -event.angleDelta.x
          pending += d
          while (pending <= -120) { pending += 120; wg.scrollDays(1) }
          while (pending >= 120) { pending -= 120; wg.scrollDays(-1) }
          event.accepted = true
        }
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
        visible: chart.n > 0 && wg.points[0].key === wg.nowKey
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
          function onPointsChanged() { band.requestPaint() }
          function onShowFreezeLineChanged() { band.requestPaint() }
          function onShowFeelsChanged() { band.requestPaint() }
        }
        // The band is drawn from the chart's layout, which moves without the
        // canvas resizing when the wind row or the bars are shown or hidden
        Connections {
          target: chart
          function onTempTopChanged() { band.requestPaint() }
          function onTempBottomChanged() { band.requestPaint() }
          function onTLoChanged() { band.requestPaint() }
          function onTHiChanged() { band.requestPaint() }
          function onColWChanged() { band.requestPaint() }
          function onShowFreezeChanged() { band.requestPaint() }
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
            hi.push({ x: chart.xFor(i), y: chart.yFor(wg.points[i].maxF) })
            lo.push({ x: chart.xFor(i), y: chart.yFor(wg.points[i].minF) })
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

          // Feels-like: a dashed line through every column that reports it (a
          // lone column gets a dash); see feelsDrawn
          if (ctx.setLineDash) ctx.setLineDash([3, 3])
          ctx.lineWidth = 1.5
          ctx.globalAlpha = 0.9
          var run = []
          for (var k = 0; k <= count; k++) {
            if (k < count && wg.feelsShown(wg.points[k])) {
              run.push({ x: chart.xFor(k), y: chart.yFor(wg.points[k].feelsF) })
              continue
            }
            if (run.length === 1) {
              var half = chart.colW * 0.3
              run = [{ x: run[0].x - half, y: run[0].y }, { x: run[0].x + half, y: run[0].y }]
            }
            if (run.length >= 2) {
              ctx.beginPath()
              ctx.moveTo(run[0].x, run[0].y)
              curveThrough(ctx, run)
              ctx.stroke()
            }
            run = []
          }
          if (ctx.setLineDash) ctx.setLineDash([])
          ctx.globalAlpha = 1

          // Freezing: dotted line across the full width
          if (chart.showFreeze) {
            var fy = Math.round(chart.freezeY)
            ctx.globalAlpha = 0.85
            ctx.fillStyle = wg.freezeColor.toString()
            for (var dx = 0; dx + 3 <= width; dx += 7) ctx.fillRect(dx, fy - 1, 3, 2)
            ctx.globalAlpha = 1
          }
        }
      }

      // Freezing line label
      Text {
        visible: chart.showFreeze
        x: 2
        y: chart.freezeY - height - 2
        textFormat: Text.PlainText
        text: "\uf2dc " + wg.tempText(wg.freezeF)
        font.family: Style.font.family
        font.pixelSize: 9
        color: wg.freezeColor
      }

      // Wind row label: a blowing cloud at the left edge
      Text {
        visible: wg.showWind && chart.n > 0
        x: 0
        y: chart.windY + (chart.windH - height) / 2
        textFormat: Text.PlainText
        text: "\u{F059E}"
        font.family: Style.font.family
        font.pixelSize: 16
        color: wg.fgTint(0.55)
      }

      // Dawn / dusk: a vertical line down the chart with a sun or moon on top
      Repeater {
        model: wg.sunMarks

        Item {
          id: sunMark
          required property var modelData
          readonly property bool dawn: modelData.kind === "dawn"
          readonly property color tint: dawn ? wg.dawnColor : wg.duskColor
          // Columns are drawn at their centres (xFor), so a time between two
          // column starts sits between their points, not their edges
          x: Math.round(chart.xFor(modelData.hours / 3))
          y: 0
          width: 1
          height: chart.barBottom

          Rectangle {
            x: 0
            y: chart.labelH
            width: 1
            height: chart.barBottom - chart.labelH
            color: sunMark.tint
            opacity: 0.5
          }
          Text {
            id: sunGlyph
            anchors.horizontalCenter: parent.horizontalCenter
            y: 0
            textFormat: Text.PlainText
            text: sunMark.dawn ? "\uf185" : "\uf186"
            font.family: Style.font.family
            font.pixelSize: 9
            color: sunMark.tint

            // A little more than the glyph to hit, for the tooltip
            HoverHandler {
              margin: 4
              onHoveredChanged: {
                if (hovered) {
                  var label = (sunMark.dawn ? "Sunrise " : "Sunset ") + wg.clockText(sunMark.modelData.mins)
                  var pos = sunGlyph.mapToItem(wg, 0, sunGlyph.height + 6)
                  wg.showTip(label, pos.x - 10, pos.y, sunGlyph)
                } else {
                  wg.hideTip(sunGlyph)
                }
              }
            }
          }
        }
      }

      // Day view: arrows at the edges show that the wheel (or a click) moves a day
      Repeater {
        model: [{ dir: -1, glyph: "\uf053" }, { dir: 1, glyph: "\uf054" }]

        Rectangle {
          id: pageArrow
          required property var modelData
          visible: wg.dayView && (modelData.dir < 0 ? wg.dayOffset > 0 : wg.dayOffset < wg.dayPages.length)
          x: modelData.dir < 0 ? 2 : chart.width - width - 2
          y: Math.round((chart.tempTop + chart.tempBottom) / 2 - height / 2)
          width: 18; height: 18; radius: 9
          color: arrowMouse.containsMouse ? wg.fgTint(0.18) : wg.fgTint(0.08)
          z: 3

          Text {
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: pageArrow.modelData.glyph
            font.family: Style.font.family
            font.pixelSize: 9
            color: wg.fgTint(0.8)
          }
          MouseArea {
            id: arrowMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: wg.scrollDays(pageArrow.modelData.dir)
          }
        }
      }

      // Divider under the temperature graph (the baseline does that job when
      // neither wind nor precipitation sits between them)
      Rectangle {
        visible: chart.n > 0 && (wg.showPrecip || wg.showWind)
        x: 0
        y: chart.dividerY
        width: chart.width
        height: 1
        color: wg.fgTint(0.12)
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
        model: wg.points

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
          readonly property bool snow: wg.isSnow(modelData)
          readonly property color wetColor: snow ? wg.snowColor : wg.rainColor
          readonly property bool isNow: modelData.key === wg.nowKey
          readonly property real feelsY: chart.yFor(modelData.feelsF)
          readonly property bool feelsBelowLow: wg.feelsShown(modelData) && feelsY > loY - 2 && feelsY < loY + 22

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
          // Always under its own dot. Where the feels-like line runs through
          // here, a backing in the card's colour lets the line pass behind.
          Rectangle {
            visible: dayCol.feelsBelowLow
            z: 1
            anchors.centerIn: lowLabel
            width: lowLabel.implicitWidth + 6
            height: lowLabel.implicitHeight
            radius: 3
            color: Commons.Color.bar.background
          }
          Text {
            id: lowLabel
            z: 1
            anchors.horizontalCenter: parent.horizontalCenter
            y: dayCol.loY + 5
            textFormat: Text.PlainText
            text: wg.tempText(dayCol.modelData.minF)
            font.family: Style.font.family
            font.pixelSize: 11
            color: wg.fgTint(0.7)
          }

          // Feels-like: a hollow dot on the dashed line; hover for the number
          Rectangle {
            id: feelsDot
            visible: wg.feelsShown(dayCol.modelData)
            anchors.horizontalCenter: parent.horizontalCenter
            y: chart.yFor(dayCol.modelData.feelsF) - height / 2
            width: 6; height: 6; radius: 3
            color: Commons.Color.background
            border.width: 1.5
            border.color: wg.tempColor(dayCol.modelData.feelsF)

            HoverHandler {
              margin: 5
              onHoveredChanged: {
                if (hovered) {
                  var pos = feelsDot.mapToItem(wg, 0, feelsDot.height + 6)
                  wg.showTip("Feels like " + wg.tempText(dayCol.modelData.feelsF), pos.x - 10, pos.y, feelsDot)
                } else {
                  wg.hideTip(feelsDot)
                }
              }
            }
          }

          // Current temperature, placed on the same scale
          Rectangle {
            visible: dayCol.isNow && wg.hasNow
            anchors.horizontalCenter: parent.horizontalCenter
            y: chart.yFor(Math.max(chart.tLo, Math.min(chart.tHi, wg.hasNow ? wg.nowF : chart.tLo))) - height / 2
            z: 2
            width: 12; height: 12; radius: 6
            color: Commons.Color.foreground
            border.width: 2
            border.color: Commons.Color.background
          }

          // Wind: the arrow points the way the air is moving (a north wind
          // points down) and grows and brightens with speed
          Item {
            id: windMark
            visible: wg.showWind && dayCol.modelData.windMph >= 0
            anchors.horizontalCenter: parent.horizontalCenter
            y: chart.windY
            width: 16
            height: chart.windH
            // 0 at calm, 1 from 25 mph up
            readonly property real strength: Math.max(0, Math.min(1, dayCol.modelData.windMph / 25))
            readonly property bool calm: dayCol.modelData.windMph < 1 || dayCol.modelData.windDir < 0

            Text {
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: windMark.calm ? "\uf111" : "\uf062"
              rotation: windMark.calm ? 0 : dayCol.modelData.windDir + 180
              font.family: Style.font.family
              font.pixelSize: windMark.calm ? 4 : Math.round(8 + 5 * windMark.strength)
              color: wg.fgTint(0.35 + 0.6 * windMark.strength)
            }

            HoverHandler {
              margin: 3
              onHoveredChanged: {
                if (hovered) {
                  var pos = windMark.mapToItem(wg, 0, windMark.height + 4)
                  wg.showTip(wg.windTip(dayCol.modelData), pos.x - 10, pos.y, windMark)
                } else {
                  wg.hideTip(windMark)
                }
              }
            }
          }

          // Chance of precipitation
          Rectangle {
            id: bar
            visible: wg.showPrecip
            anchors.horizontalCenter: parent.horizontalCenter
            y: chart.barBottom - height
            width: Math.max(8, Math.min(34, chart.colW * 0.42))
            height: dayCol.wet ? Math.max(2, dayCol.barH) : 0
            radius: Math.min(4, height / 2)
            color: dayCol.wetColor
            opacity: 0.45 + 0.5 * dayCol.modelData.precipChance / 100
          }
          Text {
            visible: wg.showPrecip
            anchors.horizontalCenter: parent.horizontalCenter
            y: bar.y - height - 2
            textFormat: Text.PlainText
            text: Math.round(dayCol.modelData.precipChance) + "%"
            font.family: Style.font.family
            font.pixelSize: 10
            font.weight: dayCol.wet ? Font.DemiBold : Font.Normal
            color: dayCol.wet ? dayCol.wetColor : wg.fgTint(0.35)
          }

          // Day + expected amount
          Text {
            anchors.horizontalCenter: parent.horizontalCenter
            y: chart.barBottom + 4
            textFormat: Text.PlainText
            text: wg.pointLabel(dayCol.modelData.key)
            font.family: Style.font.family
            font.pixelSize: 11
            font.weight: dayCol.isNow ? Font.Bold : Font.Normal
            color: dayCol.isNow ? Commons.Color.foreground : wg.fgTint(0.75)
          }
          Text {
            visible: chart.showAmounts
            anchors.horizontalCenter: parent.horizontalCenter
            y: chart.barBottom + 4 + chart.labelH
            textFormat: Text.PlainText
            // Snow days show the snow depth with a flake; rain days the rainfall
            text: dayCol.snow ? "\uf2dc " + wg.snowText(dayCol.modelData.snowIn) : wg.amountText(dayCol.modelData.precipIn)
            font.family: Style.font.family
            font.pixelSize: 9
            color: dayCol.snow ? wg.snowColor : wg.fgTint(0.5)
          }
        }
      }
    }
  }
}
