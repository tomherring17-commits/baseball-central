import csv, io, math, urllib.request
from urllib.parse import urlencode

def fetch(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent':'BaseballCentral/1.0'}), timeout=90) as r:
        return r.read().decode('utf-8-sig')

def calculate(rows, scoring):
    total = sum(pa for _,pa,rv in rows)
    baseline = sum(rv for _,pa,rv in rows)/total
    return [(pid,pa,100*(1+(rv/pa-baseline)/scoring)) for pid,pa,rv in rows]

def parse(raw, year):
    rows=[]; seen=set(); excluded=0
    reader=csv.DictReader(io.StringIO(raw))
    if not {'year','player_id','pa','runs_all'} <= set(reader.fieldnames or []):
        raise ValueError('Missing required CSV columns')
    for r in reader:
        pid=int(r['player_id']); pa=int(r['pa']); rv=float(r['runs_all'])
        if int(r['year'])!=year or pid in seen or pa<0 or not math.isfinite(rv):
            raise ValueError('Invalid or duplicate player record')
        seen.add(pid)
        if pa==0:
            if rv!=0: raise ValueError('Nonzero run value with zero PA')
            excluded+=1; continue
        rows.append((pid,pa,rv))
    if not rows: raise ValueError('No eligible records')
    return rows,excluded

def fixtures():
    result=calculate([(1,100,10),(2,100,-10)],.1)
    assert result==[(1,100,200.0),(2,100,0.0)]
    result=calculate([(1,100,5),(2,300,15)],.1)
    assert all(v==100 for _,_,v in result)
    rows,n=parse('year,player_id,pa,runs_all\n2025,1,100,5\n2025,2,0,0\n',2025)
    assert rows==[(1,100,5)] and n==1
    print('PASS RC index fixtures')

def main():
    import argparse,json
    p=argparse.ArgumentParser(); p.add_argument('--self-test',action='store_true'); args=p.parse_args()
    fixtures()
    if args.self_test:return
    for year in (2024,2025,2026):
        query=urlencode(dict(year=year,team='',leverage='Neutral',group='Batter',type='All',sub_type='null',min=1,csv='true'))
        rows,excluded=parse(fetch('https://baseballsavant.mlb.com/leaderboard/swing-take?'+query),year)
        q=urlencode(dict(stats='season',group='hitting',season=year,sportIds=1,gameType='R'))
        data=json.loads(fetch('https://statsapi.mlb.com/api/v1/teams/stats?'+q))
        splits=data['stats'][0]['splits']; ids={int(s['team']['id']) for s in splits}
        if len(splits)!=30 or len(ids)!=30: raise ValueError('Incomplete league totals')
        pa=sum(int(s['stat']['plateAppearances']) for s in splits); runs=sum(int(s['stat']['runs']) for s in splits)
        tracked=sum(n for _,n,_ in rows); coverage=tracked/pa
        if not .98<=coverage<=1: raise ValueError(f'Unexpected PA coverage {coverage}')
        scoring=runs/pa; result=calculate(rows,scoring)
        mean=sum(n*v for _,n,v in result)/tracked
        assert math.isclose(mean,100,abs_tol=1e-9)
        print(f'{year}: {len(rows)} players; excluded zero PA={excluded}; coverage={coverage:.4%}; R/PA={scoring:.6f}; weighted mean={mean:.6f}')
        for pid,n,v in result:
            if pid in (592450,665742,660271): print(f'SAMPLE {year} {pid}: tracked PA={n}; BC RC+ prototype (unadjusted)={v:.2f}')
    print('PASS UNADJUSTED RC INDEX DIAGNOSTIC — park adjustment and methodology validation pending')
if __name__=='__main__':main()
