import csv, io, math, statistics, urllib.parse, importlib.util
from datetime import date
from pathlib import Path
spec=importlib.util.spec_from_file_location('woba',Path(__file__).with_name('analytics-woba-test.py'))
woba=importlib.util.module_from_spec(spec); spec.loader.exec_module(woba)
EVENTS=('walk','hit_by_pitch','single','double','triple','home_run','field_out','strikeout')
def summarize(raw):
    reader=csv.DictReader(io.StringIO(raw)); required={'events','woba_value','woba_denom','delta_run_exp'}
    if not required <= set(reader.fieldnames or []): raise ValueError('Missing columns: '+str(required-set(reader.fieldnames or [])))
    groups={e:[] for e in EVENTS}
    for r in reader:
        e=r['events']
        if e not in groups or r['woba_denom']!='1': continue
        try: w,d=float(r['woba_value']),float(r['delta_run_exp'])
        except (ValueError,TypeError): continue
        if math.isfinite(w) and math.isfinite(d): groups[e].append((w,d))
    return groups

def fixture():
    g=summarize('events,woba_value,woba_denom,delta_run_exp\nsingle,0.9,1,0.4\nwalk,0.7,1,0.2\nwalk,0.7,0,0.2\n')
    assert g['single']==[(.9,.4)] and len(g['walk'])==1
    print('PASS processed event CSV fixture')

def main():
    fixture()
    for year in range(2024,date.today().year+1):
        groups={e:[] for e in EVENTS}
        for month in (5,7,9):
            start=date(year,month,1); end=date(year,month,3)
            if end>=date.today(): continue
            q={'all':'true','type':'details','game_date_gt':str(start),'game_date_lt':str(end),'hfGT':'R|','player_type':'batter'}
            url='https://baseballsavant.mlb.com/statcast_search/csv?'+urllib.parse.urlencode(q)
            part=summarize(woba.fetch(url))
            for e in EVENTS: groups[e].extend(part[e])
        print('SEASON',year,flush=True)
        for e, rows in groups.items():
            if rows: print(e,'count',len(rows),'published weights',sorted(set(w for w,d in rows)),'mean terminal pitch run delta',round(statistics.mean(d for w,d in rows),5),flush=True)
            else: print(e,'NO DATA',flush=True)
        if not all(groups.values()): print('REVIEW incomplete sample',flush=True)
    print('PASS PROCESSED EVENT DIAGNOSTIC — scale not established')
if __name__=='__main__':
    import sys
    if '--self-test' in sys.argv: fixture()
    else: main()
