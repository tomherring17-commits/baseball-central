"""Publish official Savant percentiles, retaining verified season datasets."""
import csv, datetime as dt, io, json, os, pathlib, tempfile, urllib.request

COMMON = 'xwoba xba xslg xiso xobp brl brl_percent exit_velocity max_ev hard_hit_percent k_percent bb_percent whiff_percent chase_percent arm_strength'.split()
METRICS = {'batter': COMMON + 'sprint_speed oaa bat_speed squared_up_rate swing_length'.split(), 'pitcher': COMMON + 'xera fb_velocity fb_spin curve_spin'.split()}

def parse(raw, year, group):
    reader = csv.DictReader(io.StringIO(raw))
    fields = reader.fieldnames or []
    if not {'player_id','year', *METRICS[group]}.issubset(fields) or len(fields)!=len(set(fields)):
        raise ValueError('Unexpected CSV columns')
    players = {}
    for row in reader:
        if None in row or any(v is None for v in row.values()): raise ValueError('Malformed row')
        pid = str(int(row['player_id']))
        if int(pid)<=0 or pid in players or int(row['year'])!=year: raise ValueError('Invalid player or season')
        values = {}
        for key in METRICS[group]:
            raw_value = row[key].strip()
            if not raw_value: continue
            value = int(raw_value)
            if not 0<=value<=100: raise ValueError('Invalid percentile')
            values[key] = value
        players[pid] = values
    if not players or not any(players.values()): raise ValueError('Empty rankings')
    return players

def atomic(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(json.dumps(data, separators=(',',':'), allow_nan=False).encode()); tmp=f.name
    os.replace(tmp,path)

def main():
    backup = pathlib.Path(os.environ['RUNNER_TEMP'])/'baseball-backup'/'percentiles.json'
    output = pathlib.Path('site/percentiles.json')
    data = json.loads(backup.read_text()) if backup.exists() else {'schema':1,'datasets':{}}
    if data['schema']!=1 or not isinstance(data['datasets'],dict): raise ValueError('Invalid saved percentile feed')
    datasets = data['datasets']
    if datasets: atomic(output,data)
    year = dt.datetime.now(dt.timezone.utc).year
    for season in range(2024,year+1):
        for group in METRICS:
            key=f'{season}|{group}'
            old=datasets.get(key)
            if old and season<year-1: continue
            try:
                url=f'https://baseballsavant.mlb.com/leaderboard/percentile-rankings?type={group}&year={season}&csv=true'
                with urllib.request.urlopen(urllib.request.Request(url,headers={'User-Agent':'Mozilla/5.0'}),timeout=15) as r:
                    raw=r.read(8_000_001)
                if len(raw)>8_000_000: raise ValueError('Response too large')
                players=parse(raw.decode('utf-8-sig'),season,group)
                if old and (not set(old['players']).issubset(players) or any(not set(v).issubset(players[p]) for p,v in old['players'].items())):
                    raise ValueError('Previously available rankings missing')
                datasets[key]={'season':season,'group':group,'fetched':dt.datetime.now(dt.timezone.utc).isoformat(),'players':players}
                print(f'PERCENTILES FRESH: {key}: {len(players)} players')
            except Exception as exc:
                print(f'::warning::PERCENTILES {"RETAINED" if old else "UNAVAILABLE"}: {key}: {exc}')
    if not datasets: raise ValueError('No verified percentile datasets')
    atomic(output,data); atomic(backup,data)
    print(f'PERCENTILE VALIDATION PASSED: {len(datasets)} datasets')

if __name__=='__main__': main()
