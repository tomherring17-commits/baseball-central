import datetime
import json
import re
import urllib.request
import urllib.parse

TEAMS = set(range(108, 122)) | set(range(133, 148)) | {158}


def extract(html, year, rolling):
    decoder = json.JSONDecoder()
    rows = {}
    for match in re.finditer(r'\{\s*"', html):
        try:
            row, _ = decoder.raw_decode(html, match.start())
            if not isinstance(row, dict) or not {'venue_id', 'main_team_id', 'index_runs', 'index_woba', 'key_year'} <= row.keys():
                continue
            if int(row['key_year']) != year or int(row.get('key_rolling', row.get('rolling', 0))) != rolling:
                continue
            if row.get('key_bat_side') != 'All' or int(row.get('sport_id', 0)) != 1:
                continue
            venue, team = int(row['venue_id']), int(row['main_team_id'])
            runs, woba, pa = float(row['index_runs']), float(row['index_woba']), int(row['n_pa'])
            if team not in TEAMS or not (0 < runs < 300 and 0 < woba < 300 and pa > 0):
                continue
            record = dict(venue=venue, team=team, name=row['venue_name'], runs=runs, woba=woba, pa=pa)
            if venue in rows and rows[venue] != record:
                raise RuntimeError(f'Conflicting venue {venue}')
            rows[venue] = record
        except (ValueError, KeyError, TypeError):
            continue
    return list(rows.values())


def fetch(year, rolling):
    url = 'https://baseballsavant.mlb.com/leaderboard/statcast-park-factors?' + urllib.parse.urlencode(dict(type='year', year=year, batSide='', stat='index_wOBA', condition='All', rolling=rolling))
    req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
    with urllib.request.urlopen(req, timeout=60) as response:
        return extract(response.read().decode('utf-8'), year, rolling)


def main():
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
            raise RuntimeError(f'No valid park factors for {year}')
    print('PARK FACTOR EXTRACTION COMPLETE — coverage review required')

if __name__ == '__main__':
    main()
