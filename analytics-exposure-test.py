import datetime, importlib.util, json
from pathlib import Path
from collections import Counter

def load(name):
    spec=importlib.util.spec_from_file_location(name, Path(__file__).with_name(name+'.py'))
    mod=importlib.util.module_from_spec(spec); spec.loader.exec_module(mod); return mod


def exposure(rows, venues, field):
    weights=Counter(); seen=set()
    for row in rows:
        game=int(row['game']['gamePk'])
        if game in seen: raise ValueError(f'Duplicate game {game}')
        seen.add(game)
        n=int(row['stat'][field])
        if n<0: raise ValueError('Negative exposure')
        if n: weights[venues[game]]+=n
    return weights


def self_test():
    rows=[{'game':{'gamePk':i},'stat':{'plateAppearances':n}} for i,n in [(1,4),(2,3),(3,5)]]
    assert exposure(rows,{1:10,2:20,3:10},'plateAppearances')=={10:9,20:3}
    try: exposure(rows+rows[:1],{1:10,2:20,3:10},'plateAppearances')
    except ValueError: pass
    else: raise AssertionError('Duplicate accepted')
    print('PASS exposure fixtures')


def main():
    self_test(); api=load('analytics-constants'); parks=load('analytics-park-factors')
    # Sample only: Judge, Soto (changed teams across seasons), Cole, Ohtani.
    samples=[(592450,'hitting'),(665742,'hitting'),(543037,'pitching'),(660271,'hitting'),(660271,'pitching')]
    checked=0; failures=[]
    for year in range(2024,datetime.date.today().year+1):
        schedule=api.fetch('schedule',sportId=1,season=year,gameType='R')
        venues={int(g['gamePk']):int(g['venue']['id']) for d in schedule['dates'] for g in d['games'] if g.get('venue',{}).get('id')}
        if not venues: print('NO SCHEDULE',year); continue
        factors={r['venue']:r for r in parks.fetch(year,1)}
        factors.update({r['venue']:r for r in parks.fetch(year,3)})
        for pid,group in samples:
            field='plateAppearances' if group=='hitting' else 'battersFaced'
            params=dict(group=group,season=year,gameType='R',sportIds=1)
            logs=api.fetch(f'people/{pid}/stats',stats='gameLog',**params)
            rows=[r for b in logs['stats'] for r in b['splits']]
            season=api.fetch(f'people/{pid}/stats',stats='season',**params)
            totals=[r for b in season['stats'] for r in b['splits']]
            if not totals and not rows: print('NO PLAYING TIME',year,pid,group); continue
            if len(totals)!=1: raise ValueError(f'Unexpected season totals {year} {pid} {group}')
            expected=int(totals[0]['stat'][field]); weights=exposure(rows,venues,field)
            actual=sum(weights.values()); missing={v:n for v,n in weights.items() if v not in factors}
            print(f'{year} {pid} {group}: {actual}/{expected} {field}; {len(weights)} venues; missing factors={missing}')
            if actual!=expected: failures.append((year,pid,group)); continue
            if actual:
                checked+=1
                if not missing:
                    print('WEIGHTED RUN INDEX:',round(sum(n*factors[v]['runs'] for v,n in weights.items())/actual,3))
                else: print('ADJUSTMENT UNAVAILABLE: incomplete venue coverage')
    if failures or not checked: raise RuntimeError(f'Exposure reconciliation failed: {failures}')
    print(f'PASS SAMPLE EXPOSURE RECONCILIATION: {checked} player-season-role records')

if __name__=='__main__': main()
