import datetime
import html as html_lib
from collections import Counter
import json
import re
import urllib.request
import urllib.parse

TEAMS = set(range(108, 122)) | set(range(133, 148)) | {158}


def extract(html, year, rolling):
    decoder = json.JSONDecoder()
    rows = {}
    rejected = Counter()
    candidates = 0
    # Decode individual JSON objects without assuming a JS variable name.
    html = html_lib.unescape(html)
    for match in re.finditer(r'\{\s*"', html):
        try:
            row, _ = decoder.raw_decode(html, match.start())
        except ValueError:
            continue
        if not isinstance(row, dict) or 'venue_id' not in row:
            continue
        candidates += 1
        if candidates == 1:
            print('FIRST VENUE OBJECT:', json.dumps(row), flush=True)
        try:
            if int(row['key_year']) != year:
                rejected['season mismatch'] += 1
                continue
            # Savant supplies year_range; other rolling fields may be
            # metadata rather than the requested window length.
            label = str(row.get('year_range', '')).strip()
            years = [int(v) for v in re.findall(r'\b(?:19|20)\d{2}\b', label)]
            expected = [year] if rolling == 1 else [year - rolling + 1, year]
            if years != expected:
                rejected[f'year_range mismatch: {label!r}; expected {expected}'] += 1
                continue
            if row['key_bat_side'].lower() != 'all' or int(row['sport_id']) != 1:
                rejected['side or sport mismatch'] += 1
                continue
            venue, team = int(row['venue_id']), int(row['main_team_id'])
            runs, woba, pa = float(row['index_runs']), float(row['index_woba']), int(row['n_pa'])
            if team not in TEAMS or not (0 < runs < 300 and 0 < woba < 300 and pa > 0):
                rejected['invalid team or values'] += 1
                continue
            record = dict(venue=venue, team=team, name=row['venue_name'], runs=runs, woba=woba, pa=pa)
            if venue in rows and rows[venue] != record:
                raise RuntimeError(f'Conflicting venue {venue}')
            rows[venue] = record
        except (ValueError, KeyError, TypeError) as exc:
            rejected[f'{type(exc).__name__}: {exc}'] += 1
    print('VENUE CANDIDATES:', candidates)
    print('REJECTION REASONS:', dict(rejected))
    return list(rows.values())


def fetch(year, rolling):
    url = 'https://baseballsavant.mlb.com/leaderboard/statcast-park-factors?' + urllib.parse.urlencode(dict(type='year', year=year, batSide='', stat='index_wOBA', condition='All', rolling=rolling))
    req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
    with urllib.request.urlopen(req, timeout=60) as response:
        return extract(response.read().decode('utf-8'), year, rolling)


def main():
    failures = []
    for year in range(2024, datetime.date.today().year + 1):
        coverage = set()
        for rolling in (3, 1):
            rows = fetch(year, rolling)
            teams = {r['team'] for r in rows}
            coverage |= teams
            print(f'{year} WINDOW={rolling}: {len(rows)} venues, {len(teams)}/30 teams')
            print('MISSING TEAM IDS:', sorted(TEAMS - teams))
            for r in sorted(rows, key=lambda r: r['team']):
                print(r)
        print(f'COMBINED COVERAGE {year}: {len(coverage)}/30')
        print('UNRESOLVED TEAM IDS:', sorted(TEAMS - coverage))
        if not coverage:
            failures.append(year)
    if failures:
        raise RuntimeError(f'No valid park factors for {failures}')
    print('PARK FACTOR EXTRACTION COMPLETE — coverage review required')

if __name__ == '__main__':
    main()
