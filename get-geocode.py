#!/usr/bin/env python3
"""Place suggestions for the weather widgets' Location field.

    get-geocode.py "par"  ->  {"status": "ok", "results": [{name, region,
                               country, lat, lon, label}, ...]}

Open-Meteo's geocoder, up to 6 matches. Errors are reported, never raised, so
the field can show them.
"""
import json
import sys
import urllib.parse
import urllib.request


def main():
    query = ' '.join(sys.argv[1:]).strip()[:80]
    if len(query) < 2:
        print(json.dumps({'status': 'ok', 'query': query, 'results': []}))
        return
    url = ('https://geocoding-api.open-meteo.com/v1/search?count=6&language=en&format=json&name='
           + urllib.parse.quote(query))
    try:
        req = urllib.request.Request(url, headers={'User-Agent': 'curl/8.0.0'})
        with urllib.request.urlopen(req, timeout=6) as resp:
            data = json.loads(resp.read(256 * 1024).decode('utf-8'))
    except Exception:
        print(json.dumps({'status': 'error', 'query': query, 'error': 'fetch-failed'}))
        return
    results = []
    for hit in data.get('results') or []:
        try:
            lat, lon = float(hit['latitude']), float(hit['longitude'])
        except Exception:
            continue
        name = str(hit.get('name') or '').strip()[:60]
        region = str(hit.get('admin1') or '').strip()[:60]
        country = str(hit.get('country') or '').strip()[:60]
        if not name:
            continue
        label = ', '.join(p for p in (name, region, country) if p)
        results.append({'name': name, 'region': region, 'country': country,
                        'lat': round(lat, 4), 'lon': round(lon, 4), 'label': label})
    print(json.dumps({'status': 'ok', 'query': query, 'results': results}))


if __name__ == '__main__':
    main()
