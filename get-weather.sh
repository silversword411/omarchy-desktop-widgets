#!/usr/bin/env python3
import urllib.request
import urllib.parse
import json
import datetime
import os
import subprocess
import sys
import time
import fcntl

runtime_dir = os.environ.get('XDG_RUNTIME_DIR') or '/tmp'
CACHE_FILE = os.path.join(runtime_dir, f'omarchy_weather_{os.getuid()}.json')
LOCK_FILE = CACHE_FILE + '.lock'
# Shorter than the widgets' own refresh intervals (10-15 min), so each poll
# still gets current data while overlapping polls share one wttr.in request
CACHE_TTL = 300

def lock_cache():
    """Serializes callers so concurrent widgets (clock + weather, one set per
    monitor) wait for the first fetch and reuse it. Held until the process exits."""
    global _lock_fd
    try:
        _lock_fd = open(LOCK_FILE, 'w')
        fcntl.flock(_lock_fd, fcntl.LOCK_EX)
    except Exception:
        pass

def load_cache():
    """One entry per query, so widgets for different places don't evict each
    other: {'entries': {query: {'time', 'result'}}}"""
    try:
        with open(CACHE_FILE, 'r') as f:
            cache = json.load(f)
        entries = cache.get('entries')
        return entries if isinstance(entries, dict) else {}
    except Exception:
        return {}

def read_cache(query, max_age=CACHE_TTL):
    """Cached result for query if younger than max_age (None = any age)."""
    entry = load_cache().get(query)
    if entry and (max_age is None or time.time() - entry.get('time', 0) < max_age):
        return entry.get('result')
    return None

def write_cache(query, result):
    entries = load_cache()
    entries[query] = {'time': time.time(), 'result': result}
    entries = {k: v for k, v in entries.items() if time.time() - v.get('time', 0) < 86400}
    tmp = f"{CACHE_FILE}.{os.getpid()}"
    try:
        with open(tmp, 'w') as f:
            json.dump({'entries': entries}, f)
        os.replace(tmp, CACHE_FILE)
    except Exception:
        try:
            os.remove(tmp)
        except Exception:
            pass

def get_weather_icon(code, is_night):
    # Universal FontAwesome core unicode glyphs (F000-F2FF)
    if code == 113: # Clear / Sunny
        return "\uf186" if is_night else "\uf185" # fa-moon / fa-sun
    elif code in (116, 119, 122): # Partly cloudy / Cloudy / Overcast
        return "\uf0c2" # fa-cloud
    elif code in (143, 248, 260): # Fog / Mist
        return "\uf0c2" # fa-cloud
    elif code in (176, 263, 266, 293, 296, 299, 302, 305, 308, 353, 356, 359): # Rain / Drizzle
        return "\uf0e9" # fa-umbrella
    elif code in (179, 227, 230, 323, 326, 329, 332, 335, 338, 368, 371): # Snow
        return "\uf2dc" # fa-snowflake
    elif code in (200, 386, 389, 392, 395): # Thunderstorm
        return "\uf0e7" # fa-bolt
    else:
        return "\uf186" if is_night else "\uf185"

def solar_hour(lon):
    """The hour of the day at a longitude, by the sun (15 degrees an hour).
    wttr.in does not say the place's time zone; this is within an hour or two
    of its clock, which is enough to tell day from night."""
    now = datetime.datetime.now(datetime.timezone.utc)
    return int((now.hour + now.minute / 60 + lon / 15) % 24)

def location_arg():
    """--location NAME: a place of the widget's own, instead of Omarchy's"""
    args = sys.argv[1:]
    for i, a in enumerate(args):
        if a == '--location' and i + 1 < len(args):
            return args[i + 1].strip()[:80]
        if a.startswith('--location='):
            return a.split('=', 1)[1].strip()[:80]
    return ''


def coords_arg():
    """--coords LAT,LON: the place the Location field resolved, so the forecast
    is for exactly that spot instead of a fresh guess at the name"""
    args = sys.argv[1:]
    raw = ''
    for i, a in enumerate(args):
        if a == '--coords' and i + 1 < len(args):
            raw = args[i + 1]
        elif a.startswith('--coords='):
            raw = a.split('=', 1)[1]
    try:
        lat, lon = (float(x) for x in raw.split(',', 1))
        if -90 <= lat <= 90 and -180 <= lon <= 180:
            return lat, lon
    except Exception:
        pass
    return None, None

def get_weather():
    lat = None
    lon = None
    name = location_arg()
    own_place = bool(name)
    if name:
        lat, lon = coords_arg()

    # 1. Read Omarchy weather settings file
    settings_paths = [
        os.path.expanduser("~/.local/state/omarchy/settings/weather.json"),
        os.path.expanduser("~/.config/omarchy/weather.json")
    ]

    for p in ([] if name else settings_paths):
        if os.path.exists(p):
            try:
                with open(p, "r") as f:
                    data = json.load(f)
                    if data.get("latitude") is not None and data.get("longitude") is not None:
                        lat = data["latitude"]
                        lon = data["longitude"]
                    if data.get("name"):
                        name = data["name"]
                    break
            except Exception:
                pass

    # 2. Fallback to omarchy-weather-location CLI
    if not lat and not name:
        try:
            proc = subprocess.run(["omarchy-weather-location"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=2)
            loc_out = proc.stdout.strip()
            if loc_out:
                name = loc_out
        except Exception:
            pass

    # 3. Form URL with coordinates if available, otherwise name
    if lat is not None and lon is not None:
        query = f"{lat},{lon}"
    elif name:
        query = urllib.parse.quote(name)
    else:
        query = ""

    url = f"https://wttr.in/{query}?format=j1" if query else "https://wttr.in/?format=j1"
    req = urllib.request.Request(url, headers={"User-Agent": "curl/8.0.0"})

    # --refresh (manual refresh) skips the cache but still updates it
    lock_cache()
    if "--refresh" not in sys.argv[1:]:
        cached = read_cache(query)
        if cached is not None:
            print(json.dumps(cached))
            return

    try:
        with urllib.request.urlopen(req, timeout=6) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            curr = data.get("current_condition", [{}])[0]
            temp_f = curr.get("temp_F", "")
            temp_c = curr.get("temp_C", "")
            feels_f = curr.get("FeelsLikeF", temp_f)
            feels_c = curr.get("FeelsLikeC", temp_c)
            humidity = curr.get("humidity", "0")
            wind_mph = curr.get("windspeedMiles", "0")
            wind_kmph = curr.get("windspeedKmph", "0")
            code = int(curr.get("weatherCode", 113))
            desc = curr.get("weatherDesc", [{}])[0].get("value", "").strip()

            hour = datetime.datetime.now().hour
            if own_place:
                # The widget's own place may be in another time zone
                try:
                    hour = solar_hour(float(lon if lon is not None else data["nearest_area"][0]["longitude"]))
                except Exception:
                    pass
            is_night = hour < 6 or hour >= 20
            icon = get_weather_icon(code, is_night)

            # 3-Day Forecast
            forecast = []
            for w in data.get("weather", [])[:3]:
                date_str = w.get("date", "")
                try:
                    dt = datetime.datetime.strptime(date_str, "%Y-%m-%d")
                    day_name = dt.strftime("%a")
                except Exception:
                    day_name = date_str

                max_f = w.get("maxtempF", "")
                min_f = w.get("mintempF", "")
                max_c = w.get("maxtempC", "")
                min_c = w.get("mintempC", "")

                hourly = w.get("hourly", [])
                mid_code = 113
                mid_desc = "Clear"
                if hourly:
                    mid = hourly[len(hourly) // 2]
                    mid_code = int(mid.get("weatherCode", 113))
                    mid_desc = mid.get("weatherDesc", [{}])[0].get("value", "Clear")

                forecast.append({
                    "date": date_str,
                    "day": day_name,
                    "maxF": f"{max_f}°",
                    "minF": f"{min_f}°",
                    "maxC": f"{max_c}°",
                    "minC": f"{min_c}°",
                    "code": mid_code,
                    "desc": mid_desc,
                    "icon": get_weather_icon(mid_code, False)
                })

            result = {
                "status": "ok",
                "location": name or "Local",
                "temp": f"{temp_f}°F" if temp_f else "",
                "tempC": f"{temp_c}°C" if temp_c else "",
                "tempNumF": int(temp_f) if temp_f else 0,
                "tempNumC": int(temp_c) if temp_c else 0,
                "feelsLike": f"{feels_f}°F" if feels_f else "",
                "feelsLikeC": f"{feels_c}°C" if feels_c else "",
                "humidity": f"{humidity}%",
                "wind": f"{wind_mph} mph",
                "windKmph": f"{wind_kmph} km/h",
                "desc": desc,
                "code": code,
                "icon": icon,
                "isNight": is_night,
                "forecast": forecast
            }
            write_cache(query, result)
            print(json.dumps(result))
            return
    except Exception as e:
        pass

    # Fetch failed (offline, timeout): the last real reading, however old, beats
    # the made-up placeholder below. Marked stale so widgets could show it.
    stale = read_cache(query, max_age=None)
    if stale is not None:
        stale = dict(stale)
        stale["stale"] = True
        print(json.dumps(stale))
        return

    hour = datetime.datetime.now().hour
    is_night = hour < 6 or hour >= 20
    print(json.dumps({
        "status": "fallback",
        "location": name or "Local",
        "temp": "72°F",
        "tempC": "22°C",
        "tempNumF": 72,
        "tempNumC": 22,
        "feelsLike": "72°F",
        "feelsLikeC": "22°C",
        "humidity": "45%",
        "wind": "5 mph",
        "windKmph": "8 km/h",
        "desc": "Clear",
        "code": 113,
        "icon": "\uf186" if is_night else "\uf185",
        "isNight": is_night,
        "forecast": []
    }))

if __name__ == "__main__":
    get_weather()
