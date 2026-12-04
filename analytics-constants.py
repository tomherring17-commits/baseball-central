import datetime, json, urllib.request, urllib.parse, pathlib, argparse

IDS=set(range(108,122))|set(range(133,148))|{158}
H='plateAppearances atBats hits doubles triples homeRuns baseOnBalls intentionalWalks hitByPitch sacFlies strikeOuts runs totalBases'.split()
P='earnedRuns homeRuns baseOnBalls hitByPitch strikeOuts outs'.split()
def fetch(path, **params):
    url='https://statsapi.mlb.com/api/v1/'+path+'?'+urllib.parse.urlencode(params)
    with urllib.request.urlopen(url,timeout=45) as r: return json.load(r)
def totals(rows, fields):
    result={f:0 for f in fields}
    for row in rows:
        for f in fields:
            v=int(row[f])
            if v<0: raise ValueError('Negative '+f)
            result[f]+=v
    return result
def calculate(h,p):
    ab=h['atBats']; hits=h['hits']; pa=h['plateAppearances']; bb=h['baseOnBalls']; hp=h['hitByPitch']; sf=h['sacFlies']; hr=h['homeRuns']; ip=p['outs']/3
    if min(ab,pa,ip,ab-h['strikeOuts']-hr+sf)<=0: raise ValueError('Insufficient playing time')
    era=9*p['earnedRuns']/ip
    return dict(era=era,fipConstant=era-(13*p['homeRuns']+3*(p['baseOnBalls']+p['hitByPitch'])-2*p['strikeOuts'])/ip,obp=(hits+bb+hp)/(ab+bb+hp+sf),slg=h['totalBases']/ab,avg=hits/ab,iso=(h['totalBases']-hits)/ab,babip=(hits-hr)/(ab-h['strikeOuts']-hr+sf),runsPerPA=h['runs']/pa,hitting=h,pitching=p)
def season_data(year):
    clubs=fetch('teams',sportId=1,season=year)['teams']
    leagues={c['id']:c['league']['id'] for c in clubs if c['id'] in IDS}
    if set(leagues)!=IDS or any(list(leagues.values()).count(l)!=15 for l in (103,104)): raise ValueError('Invalid league membership')
    groups={}
    for group in ('hitting','pitching'):
        rows=[r for b in fetch('teams/stats',stats='season',group=group,season=year,sportIds=1,gameType='R')['stats'] for r in b['splits']]
        if not rows: return None
        if len(rows)!=30 or {r['team']['id'] for r in rows}!=IDS: raise ValueError('Incomplete '+group)
        groups[group]={r['team']['id']:r['stat'] for r in rows}
    h=totals(groups['hitting'].values(),H); p=totals(groups['pitching'].values(),P)
    if not h['plateAppearances'] and not p['outs']: return None
    for f in ('homeRuns','baseOnBalls','hitByPitch','strikeOuts'):
        if h[f]!=p[f]: raise ValueError('MLB totals disagree: '+f)
    result={'MLB':calculate(h,p)}
    for label,l in [('AL',103),('NL',104)]:
        ids=[i for i in leagues if leagues[i]==l]
        result[label]=calculate(totals([groups['hitting'][i] for i in ids],H),totals([groups['pitching'][i] for i in ids],P))
    return result

def main():
    parser=argparse.ArgumentParser(); parser.add_argument('--output',default='analytics-constants.json'); parser.add_argument('--start',type=int,default=2024); args=parser.parse_args()
    seasons={}
    for year in range(args.start,datetime.datetime.now(datetime.timezone.utc).year+1):
        data=season_data(year)
        if data is None:
            print(f'NO DATA: {year}'); continue
        seasons[str(year)]=data
        for label,v in data.items(): print(f'{year} {label}: ERA={v["era"]:.3f} FIP CONSTANT={v["fipConstant"]:.4f} OBP={v["obp"]:.3f} SLG={v["slg"]:.3f} R/PA={v["runsPerPA"]:.5f}')
    if not seasons: raise ValueError('No verified seasons')
    pathlib.Path(args.output).write_text(json.dumps({'schema':1,'seasons':seasons},allow_nan=False,indent=2)+'\n')
    print(f'PASS SEASONAL CONSTANTS: {len(seasons)} seasons')
if __name__=='__main__': main()
