#!/usr/bin/env python3
"""7-day daily forecast for the Weather Graph widget.

Prints one JSON line: daily min/max temperature and precipitation chance and
amount from Open-Meteo (the same service Omarchy's own weather panel uses when
coordinates are configured). Location comes from Omarchy's weather settings.
"""
import datetime
import fcntl
import json
import math
import os
import re
import sys
import time
import urllib.parse
import urllib.request

DAYS = 7
HOURS = 24
BUCKET = 3  # hours per column in the day view
CACHE_TTL = 900
runtime_dir = os.environ.get('XDG_RUNTIME_DIR') or '/tmp'
CACHE_FILE = os.path.join(runtime_dir, f'omarchy_weather_week_{os.getuid()}.json')
LOCK_FILE = CACHE_FILE + '.lock'

SETTINGS_PATHS = [
    os.path.expanduser('~/.local/state/omarchy/settings/weather.json'),
    os.path.expanduser('~/.config/omarchy/weather.json'),
]


def fetch_json(url):
    req = urllib.request.Request(url, headers={'User-Agent': 'curl/8.0.0'})
    with urllib.request.urlopen(req, timeout=8) as resp:
        return json.loads(resp.read(512 * 1024).decode('utf-8'))


def read_location():
    lat = lon = None
    name = ''
    for p in SETTINGS_PATHS:
        try:
            with open(p, 'r') as f:
                data = json.load(f)
        except Exception:
            continue
        try:
            if data.get('latitude') is not None and data.get('longitude') is not None:
                lat = float(data['latitude'])
                lon = float(data['longitude'])
        except Exception:
            lat = lon = None
        name = str(data.get('name') or '')[:80]
        break
    return lat, lon, name


def geocode(name):
    url = ('https://geocoding-api.open-meteo.com/v1/search?count=1&language=en&format=json&name='
           + urllib.parse.quote(name))
    hit = (fetch_json(url).get('results') or [None])[0]
    if not hit:
        return None, None
    return float(hit['latitude']), float(hit['longitude'])


def load_cache():
    """One entry per location, so widgets for different places don't evict
    each other: {'entries': {key: {'time', 'result'}}}"""
    try:
        with open(CACHE_FILE, 'r') as f:
            cache = json.load(f)
        entries = cache.get('entries')
        return entries if isinstance(entries, dict) else {}
    except Exception:
        return {}


def read_cache(key, max_age=CACHE_TTL):
    entry = load_cache().get(key)
    if entry and (max_age is None or time.time() - entry.get('time', 0) < max_age):
        return entry.get('result')
    return None


def write_cache(key, result):
    entries = load_cache()
    entries[key] = {'time': time.time(), 'result': result}
    # Forget locations nobody has asked about for a day
    entries = {k: v for k, v in entries.items() if time.time() - v.get('time', 0) < 86400}
    tmp = f'{CACHE_FILE}.{os.getpid()}'
    try:
        with open(tmp, 'w') as f:
            json.dump({'entries': entries}, f)
        os.replace(tmp, CACHE_FILE)
    except Exception:
        try:
            os.remove(tmp)
        except Exception:
            pass


def num(value, lo, hi):
    """A finite number clamped to [lo, hi], or None."""
    try:
        v = float(value)
    except (TypeError, ValueError):
        return None
    if v != v:
        return None
    return max(lo, min(hi, v))


def build(lat, lon, name):
    params = urllib.parse.urlencode({
        # ~1 km precision is plenty for a forecast
        'latitude': round(lat, 2),
        'longitude': round(lon, 2),
        'daily': 'temperature_2m_max,temperature_2m_min,precipitation_probability_max,precipitation_sum,snowfall_sum,weather_code,sunrise,sunset,wind_speed_10m_max,wind_gusts_10m_max,wind_direction_10m_dominant,apparent_temperature_min',
        'current': 'temperature_2m,apparent_temperature',
        'hourly': 'temperature_2m,precipitation_probability,precipitation,snowfall,wind_speed_10m,wind_gusts_10m,wind_direction_10m,apparent_temperature',
        'temperature_unit': 'fahrenheit',
        'precipitation_unit': 'inch',
        'wind_speed_unit': 'mph',
        'timezone': 'auto',
        'forecast_days': DAYS,
    })
    data = fetch_json('https://api.open-meteo.com/v1/forecast?' + params)
    daily = data.get('daily') or {}
    dates = daily.get('time') or []
    days = []
    for i, date_str in enumerate(dates[:DAYS]):
        def col(key, lo, hi):
            values = daily.get(key) or []
            return num(values[i], lo, hi) if i < len(values) else None

        def stamp(key):
            # Local-time ISO stamp from the API ("2026-12-08T07:12"), or ''
            values = daily.get(key) or []
            v = str(values[i]) if i < len(values) and values[i] else ''
            return v[:16] if re.match(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}', v) else ''
        try:
            dt = datetime.datetime.strptime(str(date_str), '%Y-%m-%d')
        except Exception:
            continue
        hi_f = col('temperature_2m_max', -150, 150)
        lo_f = col('temperature_2m_min', -150, 150)
        if hi_f is None or lo_f is None:
            continue
        days.append({
            'key': dt.strftime('%Y-%m-%d'),
            'maxF': hi_f,
            'minF': min(lo_f, hi_f),
            'precipChance': col('precipitation_probability_max', 0, 100) or 0,
            'precipIn': col('precipitation_sum', 0, 100) or 0,
            # Snow depth (inches of snow, not liquid); precipIn already
            # includes its water equivalent
            'snowIn': col('snowfall_sum', 0, 500) or 0,
            'code': int(col('weather_code', 0, 99) or 0),
            'sunrise': stamp('sunrise'),
            'sunset': stamp('sunset'),
            # Strongest sustained wind and gust of the day, and the direction
            # the wind mostly comes FROM (degrees, 0 = north); None = unknown
            'windMph': col('wind_speed_10m_max', 0, 300),
            'gustMph': col('wind_gusts_10m_max', 0, 300),
            'windDir': col('wind_direction_10m_dominant', 0, 360),
            # Feels-like, and the real temperature it is to be compared with:
            # for a day, the coldest it feels against the low
            'feelsF': col('apparent_temperature_min', -200, 200),
            'feelsRefF': min(lo_f, hi_f),
        })
    if len(days) < 2:
        raise ValueError('forecast too short')

    # Day view: 24 hours in 3-hour columns, each with its own low/high.
    # 'hours' runs from the current hour; 'dayPages' are the calendar days after
    # today, for scrolling ahead.
    hourly = data.get('hourly') or {}
    h_time = [str(t) for t in (hourly.get('time') or [])]

    def columns(first):
        out = []
        for start in range(first, first + HOURS, BUCKET):
            if start + BUCKET > len(h_time):
                break

            def span(key, lo, hi):
                values = (hourly.get(key) or [])[start:start + BUCKET]
                return [v for v in (num(x, lo, hi) for x in values) if v is not None]
            try:
                dt = datetime.datetime.strptime(h_time[start], '%Y-%m-%dT%H:%M')
            except Exception:
                continue
            temps = span('temperature_2m', -150, 150)
            if not temps:
                continue
            # Direction of the column: the hours' wind vectors added up, so a
            # strong hour outweighs a calm one and 350 with 10 averages to north
            feels = span('apparent_temperature', -200, 200)
            speeds = span('wind_speed_10m', 0, 300)
            dirs = span('wind_direction_10m', 0, 360)
            wind_dir = None
            if speeds and len(dirs) == len(speeds):
                east = sum(v * math.sin(math.radians(d)) for v, d in zip(speeds, dirs))
                north = sum(v * math.cos(math.radians(d)) for v, d in zip(speeds, dirs))
                if abs(east) + abs(north) > 1e-6:
                    wind_dir = math.degrees(math.atan2(east, north)) % 360
            out.append({
                'key': dt.strftime('%Y-%m-%dT%H:00'),
                'maxF': max(temps),
                'minF': min(temps),
                'precipChance': max(span('precipitation_probability', 0, 100) or [0]),
                'precipIn': sum(span('precipitation', 0, 100)),
                'snowIn': sum(span('snowfall', 0, 500)),
                'windMph': max(speeds) if speeds else None,
                'gustMph': max(span('wind_gusts_10m', 0, 300) or [0]) if speeds else None,
                'windDir': wind_dir,
                # For a column: the average it feels against the average it is
                'feelsF': sum(feels) / len(feels) if len(feels) == len(temps) else None,
                'feelsRefF': sum(temps) / len(temps),
            })
        return out

    # The forecast's own clock (location time zone), not this machine's
    now_stamp = str((data.get('current') or {}).get('time') or '')[:13] + ':00'
    now_index = h_time.index(now_stamp) if now_stamp in h_time else 0
    hours = columns(now_index)
    day_pages = []
    for day in days[1:]:
        stamp = day['key'] + 'T00:00'
        if stamp not in h_time:
            continue
        cols = columns(h_time.index(stamp))
        if len(cols) >= 2:
            day_pages.append({'key': day['key'], 'points': cols})

    return {
        'status': 'ok',
        'location': name or 'Local',
        'nowF': num((data.get('current') or {}).get('temperature_2m'), -150, 150),
        'nowFeelsF': num((data.get('current') or {}).get('apparent_temperature'), -200, 200),
        'fetched': int(time.time()),
        # Seconds east of UTC at the location, for emit()
        'utcOffset': num(data.get('utc_offset_seconds'), -50400, 50400),
        # Where the forecast is for (as sent, ~1 km), for the map button
        'lat': round(lat, 2),
        'lon': round(lon, 2),
        'days': days,
        'hours': hours,
        'dayPages': day_pages,
    }


def emit(result):
    """Print a forecast with 'today', the date at its location right now. Worked
    out here and not stored, so a cached forecast still names the right day."""
    offset = result.get('utcOffset')
    if isinstance(offset, (int, float)):
        now = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=offset)
        result = dict(result, today=now.strftime('%Y-%m-%d'))
    print(json.dumps(result))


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


def main():
    override = location_arg()
    if override:
        lat, lon = coords_arg()
        name = override
    else:
        lat, lon, name = read_location()
    key = f'v11,{lat},{lon},{name}'

    # Serialize callers: one widget per monitor polls at the same moment
    try:
        lock_fd = open(LOCK_FILE, 'w')
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
    except Exception:
        lock_fd = None

    if '--refresh' not in sys.argv[1:]:
        cached = read_cache(key)
        if cached is not None:
            emit(cached)
            return

    try:
        if lat is None or lon is None:
            if not name:
                print(json.dumps({'status': 'error', 'error': 'no-location'}))
                return
            lat, lon = geocode(name)
            if lat is None:
                print(json.dumps({'status': 'error', 'error': 'no-location'}))
                return
        result = build(lat, lon, name)
        write_cache(key, result)
        emit(result)
        return
    except Exception:
        pass

    # Offline or timed out: the last real forecast beats nothing
    stale = read_cache(key, max_age=None)
    if stale is not None:
        stale = dict(stale)
        stale['stale'] = True
        emit(stale)
        return
    print(json.dumps({'status': 'error', 'error': 'fetch-failed'}))


if __name__ == '__main__':
    main()
