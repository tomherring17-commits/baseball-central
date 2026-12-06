import math, importlib.util, json
from pathlib import Path
from urllib.parse import urlencode

def load(name):
    spec=importlib.util.spec_from_file_location(name,Path(__file__).with_name(name+'.py'))
    mod=importlib.util.module_from_spec(spec); spec.loader.exec_module(mod); return mod

def adjust(raw, park):
    return None if park is None else raw-(park-100)

def fixtures():
    assert adjust(150,110)==140
    assert adjust(150,90)==160
    assert adjust(100,100)==100
    assert adjust(100,None) is None
    print('PASS provisional park correction fixtures')

def main():
    fixtures()
    rc=load('analytics-rc-test'); exp=load('analytics-exposure-test')
    api=load('analytics-constants'); parks=load('analytics-park-factors')
    rc.fixtures(); exp.self_test()
    checked=0
    for year in (2024,2025,2026):
        q=urlencode(dict(year=year,team='',leverage='Neutral',group='Batter',type='All',sub_type='null',min=1,csv='true'))
        rows,_=rc.parse(rc.fetch('https://baseballsavant.mlb.com/leaderboard/swing-take?'+q),year)
        data=api.fetch('teams/stats',stats='season',group='hitting',season=year,sportIds=1,gameType='R')
        splits=data['stats'][0]['splits']
        if len(splits)!=30 or len({s['team']['id'] for s in splits})!=30: raise ValueError('Incomplete league totals')
        pa=sum(int(s['stat']['plateAppearances']) for s in splits)
        runs=sum(int(s['stat']['runs']) for s in splits)
        tracked=sum(n for _,n,_ in rows)
        if not .98<=tracked/pa<=1: raise ValueError('Unexpected coverage')
        ratings={pid:(n,v) for pid,n,v in rc.calculate(rows,runs/pa)}
        assert math.isclose(sum(n*v for n,v in ratings.values())/tracked,100,abs_tol=1e-9)
        schedule=api.fetch('schedule',sportId=1,season=year,gameType='R')
        venues={int(g['gamePk']):int(g['venue']['id']) for d in schedule['dates'] for g in d['games'] if g.get('venue',{}).get('id')}
        factors={r['venue']:r for r in parks.fetch(year,1)}
        factors.update({r['venue']:r for r in parks.fetch(year,3)})
        for pid in (592450,665742,660271):
            n,raw=ratings[pid]
            params=dict(group='hitting',season=year,gameType='R',sportIds=1)
            logs=api.fetch(f'people/{pid}/stats',stats='gameLog',**params)
            totals=api.fetch(f'people/{pid}/stats',stats='season',**params)
            season=[r for b in totals['stats'] for r in b['splits']]
            if len(season)!=1: raise ValueError(f'Unexpected season totals {year} {pid}')
            official=int(season[0]['stat']['plateAppearances'])
            weights=exp.exposure([r for b in logs['stats'] for r in b['splits']],venues,'plateAppearances')
            if sum(weights.values())!=official or not 0<n<=official: raise ValueError(f'PA mismatch {year} {pid}')
            park,status,missing=exp.adjusted_index(weights,factors)
            print(json.dumps(dict(year=year,player=pid,trackedPA=n,officialPA=official,raw=raw,park=park,status=status,missingPA=missing,provisional=adjust(raw,park))))
            checked+=1
    print(f'PASS SAMPLE PARK CORRECTION DIAGNOSTIC: {checked} records; methodology and league-wide normalisation pending')

if __name__=='__main__':
    import sys
    if sys.argv[1:]==['--self-test']: fixtures()
    else: main()
