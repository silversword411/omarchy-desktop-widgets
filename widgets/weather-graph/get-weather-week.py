#!/usr/bin/env python3
"""7-day daily forecast for the Weather Graph widget.

Prints one JSON line: daily min/max temperature and precipitation chance and
amount from Open-Meteo (the same service Omarchy's own weather panel uses when
coordinates are configured). Location comes from Omarchy's weather settings.
"""
import datetime
import fcntl
import json
import os
import sys
import time
import urllib.parse
import urllib.request

DAYS = 7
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


def read_cache(key, max_age=CACHE_TTL):
    try:
        with open(CACHE_FILE, 'r') as f:
            cache = json.load(f)
        if cache.get('key') == key and (max_age is None or time.time() - cache.get('time', 0) < max_age):
            return cache.get('result')
    except Exception:
        pass
    return None


def write_cache(key, result):
    tmp = f'{CACHE_FILE}.{os.getpid()}'
    try:
        with open(tmp, 'w') as f:
            json.dump({'key': key, 'time': time.time(), 'result': result}, f)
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
        'daily': 'temperature_2m_max,temperature_2m_min,precipitation_probability_max,precipitation_sum,weather_code',
        'current': 'temperature_2m',
        'temperature_unit': 'fahrenheit',
        'precipitation_unit': 'inch',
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
        try:
            dt = datetime.datetime.strptime(str(date_str), '%Y-%m-%d')
        except Exception:
            continue
        hi_f = col('temperature_2m_max', -150, 150)
        lo_f = col('temperature_2m_min', -150, 150)
        if hi_f is None or lo_f is None:
            continue
        days.append({
            'date': dt.strftime('%Y-%m-%d'),
            'maxF': hi_f,
            'minF': min(lo_f, hi_f),
            'precipChance': col('precipitation_probability_max', 0, 100) or 0,
            'precipIn': col('precipitation_sum', 0, 100) or 0,
            'code': int(col('weather_code', 0, 99) or 0),
        })
    if len(days) < 2:
        raise ValueError('forecast too short')
    return {
        'status': 'ok',
        'location': name or 'Local',
        'nowF': num((data.get('current') or {}).get('temperature_2m'), -150, 150),
        'fetched': int(time.time()),
        'days': days,
    }


def main():
    lat, lon, name = read_location()
    key = f'{lat},{lon},{name}'

    # Serialize callers: one widget per monitor polls at the same moment
    try:
        lock_fd = open(LOCK_FILE, 'w')
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
    except Exception:
        lock_fd = None

    if '--refresh' not in sys.argv[1:]:
        cached = read_cache(key)
        if cached is not None:
            print(json.dumps(cached))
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
        print(json.dumps(result))
        return
    except Exception:
        pass

    # Offline or timed out: the last real forecast beats nothing
    stale = read_cache(key, max_age=None)
    if stale is not None:
        stale = dict(stale)
        stale['stale'] = True
        print(json.dumps(stale))
        return
    print(json.dumps({'status': 'error', 'error': 'fetch-failed'}))


if __name__ == '__main__':
    main()
