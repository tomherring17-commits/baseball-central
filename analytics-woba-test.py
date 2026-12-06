import csv, io, math, time, urllib.request, json
from datetime import datetime, timezone
from pathlib import Path

def fetch(url):
    for attempt in range(3):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent':'BaseballCentral/1.0'}), timeout=60) as r:
                return r.read().decode('utf-8-sig')
        except Exception:
            if attempt == 2: raise
            time.sleep(2**attempt)

def parse(raw, year):
    reader = csv.DictReader(io.StringIO(raw))
    fields = set(reader.fieldnames or [])
    required = {'player_id','year','pa','woba','est_woba'}
    if not required <= fields: raise ValueError(f'Unexpected CSV columns: {sorted(fields)}')
    records = {}
    for row in reader:
        pid = int(row['player_id']); pa = int(row['pa'])
        if int(row['year']) != year or pid <= 0 or pa < 0 or pid in records: raise ValueError(f'Invalid or duplicate record: {pid}')
        rec = {'pa':pa}
        for key in ('woba','est_woba'):
            value = row[key].strip()
            v = None if value in ('','--','NA','null') else float(value)
            if v is not None and (not math.isfinite(v) or not 0 <= v <= 3): raise ValueError(f'Invalid {key}: {pid}')
            rec[key] = v
        records[pid] = rec
    if not records: raise ValueError('Empty CSV')
    return records

def fixture():
    raw='player_id,year,pa,woba,est_woba\n1,2025,10,.300,\n2,2025,5,0,.250\n'
    r=parse(raw,2025)
    assert r[1]['est_woba'] is None and r[2]['woba']==0
    try: parse(raw+'1,2025,10,.300,.300\n',2025)
    except ValueError: pass
    else: raise AssertionError('Duplicate accepted')
    print('PASS CSV validation fixtures')

def main():
    fixture()
    output={}
    for year in range(2024,2027):
        url=f'https://baseballsavant.mlb.com/leaderboard/expected_statistics?type=batter&year={year}&position=&team=&min=1&csv=true'
        records=parse(fetch(url),year)
        teams=json.loads(fetch(f'https://statsapi.mlb.com/api/v1/teams/stats?stats=season&group=hitting&season={year}&sportIds=1&gameType=R'))['stats'][0]['splits']
        if len({t['team']['id'] for t in teams})!=30: raise ValueError('Incomplete team totals')
        total=sum(int(t['stat']['plateAppearances']) for t in teams)
        pa=sum(r['pa'] for r in records.values()); covered=sum(r['pa'] for r in records.values() if r['woba'] is not None)
        if total<=0 or pa>total: raise ValueError(f'Unexpected PA totals {pa}/{total}')
        print(f'{year}: {len(records)} players; CSV PA {pa}/{total}; wOBA PA coverage {covered/total:.2%}; missing wOBA {sum(r["woba"] is None for r in records.values())}; missing xwOBA {sum(r["est_woba"] is None for r in records.values())}',flush=True)
        for pid in (592450,665742,660271): print(f'SAMPLE {year} {pid}: {records.get(pid)}')
        output[year]={'source':url,'leaguePA':total,'csvPA':pa,'wobaPA':covered,'players':records}
    Path('woba-diagnostic.json').write_text(json.dumps(output,indent=2,allow_nan=False))
    print('PASS WOBA RETRIEVAL DIAGNOSTIC — coverage review required')

if __name__=='__main__':
    import sys
    if '--self-test' in sys.argv: fixture()
    else: main()
