import argparse, collections, concurrent.futures, datetime, json, time, urllib.request
BASE='https://statsapi.mlb.com/api/v1/'
def get(path):
    for attempt in range(3):
        try:
            with urllib.request.urlopen(BASE+path, timeout=60) as r: return json.load(r)
        except Exception:
            if attempt==2: raise
            time.sleep(2**attempt)
EVENTS={'walk','hit_by_pitch','single','double','triple','home_run'}
def extract(plays):
    halves=collections.defaultdict(list)
    for p in plays:
        a=p['about']; halves[(a['inning'],a['halfInning'])].append(p)
    rows=[]
    for half in halves.values():
        if half[-1]['count']['outs']!=3: continue # exclude censored walk-off halves
        bases=set(); outs=0; score=0; temp=[]
        for p in half:
            before=(outs,sum(1<<(b-1) for b in bases)); result=p['result']; event=result['eventType']
            # Runner movements include the batter and existing runners. Apply simultaneously.
            movements=p.get('runners',[]); ends={}; starts=set(); runs=0
            for r in movements:
                m=r['movement']; start=m.get('start'); end=m.get('end'); rid=r['details']['runner']['id']
                if start in ('1B','2B','3B'): starts.add(int(start[0]))
                if not m.get('isOut') and end in ('1B','2B','3B'): ends[rid]=int(end[0])
                else: ends.pop(rid,None)
                if r['details'].get('isScoringEvent'): runs+=1
            bases=(bases-starts)|set(ends.values()); outs=p['count']['outs']; score+=runs
            after=(outs,sum(1<<(b-1) for b in bases))
            temp.append((before,after,runs,event,score-runs))
        # Check total runs against scoreboard changes before using this half.
        key='awayScore' if half[0]['about']['halfInning']=='top' else 'homeScore'
        # first play scoreboard includes runs scored on that play
        expected=half[-1]['result'][key]-half[0]['result'][key]+temp[0][2]
        if score!=expected: raise ValueError('Half inning run reconciliation failed')
        rows.extend((b,a,r,e,score-prev) for b,a,r,e,prev in temp)
    return rows

def calculate(rows):
    sums=collections.Counter(); counts=collections.Counter()
    for b,a,r,e,remaining in rows: sums[b]+=remaining; counts[b]+=1
    re={s:sums[s]/n for s,n in counts.items()}
    values=collections.defaultdict(list)
    for b,a,r,e,_ in rows:
        if a[0]==3: end=0
        elif a not in re: continue
        else: end=re[a]
        values[e].append(r+end-re[b])
    out=values['field_out']+values['strikeout']
    if not out: raise ValueError('No ordinary outs')
    baseline=sum(out)/len(out)
    weights={e:sum(values[e])/len(values[e])-baseline for e in sorted(EVENTS) if values[e]}
    return re,weights,{e:len(values[e]) for e in sorted(EVENTS)}

def fixture():
    def play(outs,event,runners,score): return {'about':{'inning':1,'halfInning':'top'},'count':{'outs':outs},'result':{'eventType':event,'awayScore':score},'runners':runners}
    def runner(i,start,end,run=False): return {'movement':{'start':start,'end':end,'isOut':False},'details':{'runner':{'id':i},'isScoringEvent':run}}
    rows=extract([play(0,'single',[runner(1,None,'1B')],0),play(0,'home_run',[runner(1,'1B','score',True),runner(2,None,'score',True)],2),play(1,'field_out',[],2),play(2,'strikeout',[],2),play(3,'field_out',[],2)])
    assert rows[0]==((0,0),(0,1),0,'single',2)
    assert rows[1]==((0,1),(0,0),2,'home_run',2)
    assert rows[-1][4]==0
    print('PASS run expectancy extraction fixture')

def main():
    p=argparse.ArgumentParser(); p.add_argument('--season',type=int,default=datetime.date.today().year-1); p.add_argument('--games',type=int,default=150); p.add_argument('--self-test',action='store_true'); args=p.parse_args(); fixture()
    if args.self_test:return
    schedule=get(f'schedule?sportId=1&season={args.season}&gameType=R')
    ids=list(dict.fromkeys(g['gamePk'] for d in schedule['dates'] for g in d['games'] if g['status']['abstractGameState']=='Final'))
    if not ids: raise ValueError('No completed games')
    n=min(args.games,len(ids)); assert n>0
    selected=[ids[i*len(ids)//n] for i in range(n)]
    def load(pk): return extract(get(f'game/{pk}/playByPlay')['allPlays'])
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool: rows=[r for batch in pool.map(load,selected) for r in batch]
    re,w,c=calculate(rows)
    print(f'SEASON {args.season}: {n}/{len(ids)} games; {len(rows)} plays; {len(re)}/24 states')
    for state,value in sorted(re.items()): print('RUN EXPECTANCY',state,round(value,4))
    for e in sorted(EVENTS): print('EVENT',e,'count',c[e],'unscaled weight',round(w.get(e,0),4))
    if len(re)!=24 or set(w)!=EVENTS or min(c.values())<10: raise ValueError('Insufficient sample coverage')
    print('PASS RUN EXPECTANCY SAMPLE — diagnostic only')
if __name__=='__main__':main()
