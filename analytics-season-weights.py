import argparse, collections, concurrent.futures, importlib.util, json, pathlib, statistics
spec=importlib.util.spec_from_file_location('diagnostic', pathlib.Path(__file__).with_name('analytics-run-expectancy.py'))
old=importlib.util.module_from_spec(spec); spec.loader.exec_module(old)
EVENTS=sorted(old.EVENTS)

def extract(plays):
    halves=collections.defaultdict(list)
    for p in plays: halves[(p['about']['inning'],p['about']['halfInning'])].append(p)
    scores={'homeScore':0,'awayScore':0}; rows=[]; excluded=collections.Counter()
    for (inning,side),half in halves.items():
        key='awayScore' if side=='top' else 'homeScore'
        initial=scores[key]; final=half[-1]['result'][key]
        scores.update({k:half[-1]['result'][k] for k in scores})
        if inning>9 or half[-1]['count']['outs']!=3:
            excluded['extra_or_incomplete']+=1; continue
        bases={}; outs=0; score=initial; temp=[]
        for p in half:
            before=(outs,sum(1<<(b-1) for b in bases.values()))
            moves=p.get('runners',[]); runs=p['result'][key]-score
            if runs<0 or runs!=sum(bool(r['details'].get('isScoringEvent')) for r in moves): raise ValueError('Scoring mismatch')
            prior=bases.copy()
            for r in moves:
                m=r['movement']; rid=r['details']['runner']['id']; end=m.get('end')
                start=m.get("originBase") or m.get("start")
                if start in ("1B","2B","3B"):
                    for occupant in prior:
                        if prior[occupant]==int(start[0]) and bases.get(occupant)==prior[occupant]: bases.pop(occupant,None)
                bases.pop(rid,None)
                if not m.get('isOut') and end in ('1B','2B','3B'): bases[rid]=int(end[0])
            new=p['count']['outs']
            if not outs<=new<=3 or (new<3 and len(set(bases.values()))!=len(bases)):
                raise ValueError('Invalid base/out state: '+json.dumps({'inning':inning,'side':side,'atBatIndex':p['about'].get('atBatIndex'),'event':p['result'].get('eventType'),'before':before,'newOuts':new,'bases':bases,'runners':moves,'matchup':p.get('matchup',{})}))
            if new==3: bases.clear()
            # Cross-check against MLB post-play occupancy when supplied.
            matchup=p.get('matchup',{})
            if new<3 and any(k in matchup for k in ('postOnFirst','postOnSecond','postOnThird')):
                post={matchup[k]['id']:i for i,k in enumerate(('postOnFirst','postOnSecond','postOnThird'),1) if matchup.get(k)}
                if sorted(post.values()) != sorted(bases.values()):
                    raise ValueError('Post-play occupancy mismatch: ' + json.dumps({
                        'inning': inning, 'side': side,
                        'atBatIndex': p['about'].get('atBatIndex'),
                        'event': p['result'].get('eventType'),
                        'before': before, 'priorBases': prior,
                        'calculatedBases': bases, 'reportedBases': post,
                        'outs': new, 'runners': moves,
                        'playEvents': p.get('playEvents', [])
                    }))
                bases = post
            after=(new,sum(1<<(b-1) for b in bases.values())); temp.append((before,after,runs,p['result']['eventType'],final-score)); score+=runs; outs=new
        if score!=final: raise ValueError('Half score mismatch')
        rows.extend(temp)
    return rows,excluded

def substitution_fixture():
    def move(rid,start,end,out=False):
        return {'movement':{'originBase':start,'start':start,'end':end,'isOut':out},'details':{'runner':{'id':rid},'isScoringEvent':False}}
    def play(outs,event,moves,post=None):
        return {'about':{'inning':8,'halfInning':'bottom'},'count':{'outs':outs},'result':{'eventType':event,'homeScore':0,'awayScore':0},'runners':moves,'matchup':{'postOnFirst':{'id':post}} if post else {}}
    rows,_=extract([play(0,'single',[move(660766,None,'1B')],660766),play(1,'strikeout',[],660766),play(2,'force_out',[move(671117,'1B',None,True),move(671277,None,'1B')],671277),play(3,'field_out',[])])
    assert rows[2][:2]==((1,1),(2,1))
    print('PASS pinch-runner substitution fixture')
    rows,_=extract([play(0,'single',[move(671277,None,'1B')],671277),play(1,'strikeout',[],671277),play(2,'field_out',[],683083),play(3,'force_out',[move(683083,'1B',None,True)])])
    assert rows[2][:2]==((1,1),(2,1))
    print('PASS stationary runner identity change fixture')
    bad=play(1,'field_out',[],683083)
    bad['matchup']={'postOnSecond':{'id':683083}}
    try:
        extract([play(0,'single',[move(671277,None,'1B')],671277),bad,play(3,'field_out',[])])
    except ValueError as e:
        assert 'Post-play occupancy mismatch' in str(e)
    else:
        raise AssertionError('Genuine occupancy mismatch accepted')
    print('PASS genuine occupancy mismatch rejection fixture')

def scale(weights,h,obp):
    counts={'walk':h['baseOnBalls']-h['intentionalWalks'],'hit_by_pitch':h['hitByPitch'],'single':h['hits']-h['doubles']-h['triples']-h['homeRuns'],'double':h['doubles'],'triple':h['triples'],'home_run':h['homeRuns']}
    den=h['atBats']+counts['walk']+h['hitByPitch']+h['sacFlies']; raw=sum(weights[e]*counts[e] for e in EVENTS)/den
    factor=obp/raw
    return factor,{e:weights[e]*factor for e in EVENTS}

def main():
    p=argparse.ArgumentParser(); p.add_argument('--self-test',action='store_true'); p.add_argument('--constants'); p.add_argument('--diagnose-game',type=int); p.add_argument('--cache',default='run-weight-cache-v4'); p.add_argument('--output',default='season-weights.json'); a=p.parse_args(); old.fixture(); substitution_fixture()
    if a.self_test: return
    if a.diagnose_game:
        rows,excluded=extract(old.get(f'game/{a.diagnose_game}/playByPlay')['allPlays'])
        print('PASS GAME DIAGNOSTIC',a.diagnose_game,len(rows),dict(excluded)); return
    if not a.constants: p.error('--constants required')
    constants=json.loads(pathlib.Path(a.constants).read_text())['seasons']; cache=pathlib.Path(a.cache); cache.mkdir(exist_ok=True); output={}
    for year,season in sorted(constants.items()):
        schedule=old.get(f'schedule?sportId=1&season={year}&gameType=R'); ids=sorted({g['gamePk'] for d in schedule['dates'] for g in d['games'] if g['status']['abstractGameState']=='Final'})
        if not ids: raise ValueError('No final games '+year)
        def load(pk):
            path=cache/f'{pk}.json'
            if path.exists(): return json.loads(path.read_text())
            try: rows,excluded=extract(old.get(f'game/{pk}/playByPlay')['allPlays'])
            except Exception as e: raise ValueError(f'Game {pk}: {e}') from e
            data=[rows,dict(excluded)]; tmp=path.with_suffix('.tmp'); tmp.write_text(json.dumps(data,separators=(',',':'))); tmp.replace(path); return data
        rows=[]; excluded=collections.Counter()
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            for i,(batch,skip) in enumerate(pool.map(load,ids),1):
                rows.extend((tuple(b),tuple(c),r,e,n) for b,c,r,e,n in batch); excluded.update(skip)
                if i%250==0: print(year,i,'/',len(ids),flush=True)
        re,w,c=old.calculate(rows)
        if len(re)!=24 or set(w)!=set(EVENTS) or min(c.values())<100: raise ValueError('Insufficient coverage')
        factor,scaled=scale(w,season['MLB']['hitting'],season['MLB']['obp'])
        output[year]={'games':len(ids),'plays':len(rows),'excludedHalves':dict(excluded),'runExpectancy':{f'{o}:{b}':v for (o,b),v in re.items()},'eventCounts':c,'unscaledWeights':w,'weights':scaled,'wobaScale':factor,'leagueWoba':season['MLB']['obp']}
        print(year,'GAMES',len(ids),'PLAYS',len(rows),'EXCLUDED',dict(excluded),'SCALE',factor,flush=True)
        print('WEIGHTS',json.dumps(scaled),flush=True)
    pathlib.Path(a.output).write_text(json.dumps({'schema':1,'method':'BC diagnostic ordinary-out baseline; regulation completed halves; MLB OBP scaling','seasons':output},indent=2,allow_nan=False))
    print('PASS FULL-SEASON WEIGHT DIAGNOSTIC')
if __name__=='__main__': main()
