"""Diagnostic labour monitor; does not modify the Baseball Central feed."""
import argparse, json, re, pathlib, datetime, urllib.request, urllib.parse, sys
from html.parser import HTMLParser

START='2026-12-02T05:01:00+00:00'
SEED='https://www.mlb.com/news/mlb-lockout-begins-december-2-2026'
INDEX=['https://www.mlb.com/news','https://www.mlbplayers.com/press-releases']
HOSTS={'www.mlb.com','www.mlbplayers.com'}
class Page(HTMLParser):
    def __init__(self):
        super().__init__(); self.links=[]; self.meta={}; self.anchor=None; self.ld=None; self.structured=[]; self.times=[]; self.visible=[]; self.scripts=[]; self.script=None
    def handle_starttag(self,tag,attrs):
        a=dict(attrs)
        if tag=='a' and a.get('href'): self.anchor=[a['href'], a.get('aria-label','')+' '+a.get('title','')]
        if tag=='meta':
            for key in ('property','name','itemprop'):
                if a.get(key): self.meta[a[key].lower()]=a.get('content','')
        if tag=='script': self.script=[]
        if tag=='script' and a.get('type','').lower()=='application/ld+json': self.ld=[]
        if tag=='time' and a.get('datetime') and a.get('itemprop','').lower()=='datepublished': self.times.append(a['datetime'])
    def handle_data(self,data):
        if self.script is not None: self.script.append(data)
        else: self.visible.append(data)
        if self.anchor is not None: self.anchor[1]+=' '+data
        if self.ld is not None: self.ld.append(data)
    def handle_endtag(self,tag):
        if tag=='a' and self.anchor is not None: self.links.append(tuple(self.anchor)); self.anchor=None
        if tag=='script' and self.script is not None:
            self.scripts.append(''.join(self.script)); self.script=None
        if tag=='script' and self.ld is not None:
            try: self.structured.append(json.loads(''.join(self.ld)))
            except ValueError: pass
            self.ld=None
    def article(self,url=None):
        def nodes(v):
            if isinstance(v,list):
                for x in v: yield from nodes(x)
            elif isinstance(v,dict):
                yield v
                if '@graph' in v: yield from nodes(v['@graph'])
        title=self.meta.get('og:title',''); dates=[]
        for k in ('article:published_time','datepublished','date','pubdate','publishdate','parsely-pub-date','sailthru.date','publication_date'):
            if self.meta.get(k): dates.append((k,self.meta[k]))
        for root in self.structured:
            for n in nodes(root):
                types=n.get('@type',[]); types=[types] if isinstance(types,str) else types
                if any(t in ('Article','NewsArticle','BlogPosting','ReportageNewsArticle') for t in types):
                    if not title and isinstance(n.get('headline'),str): title=n['headline']
                    if isinstance(n.get('datePublished'),str): dates.append(('JSON-LD',n['datePublished']))
        dates.extend(('time',d) for d in self.times)
        if url and urllib.parse.urlparse(url).hostname=='www.mlbplayers.com':
            dates.extend(wix_dates(self.scripts,url,title))
        # Explicitly labelled publication dates only; never infer from copyright or navigation.
        for m in re.finditer(r"\bPublished(?: on)?\s*:?\s*([A-Za-z]+ \d{1,2},? \d{4})", ' '.join(self.visible), re.I):
            for fmt in ('%B %d, %Y','%B %d %Y','%b %d, %Y','%b %d %Y'):
                try:
                    dates.append(('labelled publication date',datetime.datetime.strptime(m.group(1),fmt).date().isoformat())); break
                except ValueError: pass
        valid=[]; days=[]
        for source,d in dates:
            try:
                if re.fullmatch(r'\d{4}-\d{2}-\d{2}',d):
                    days.append((source,datetime.date.fromisoformat(d))); continue
                dt=datetime.datetime.fromisoformat(d.replace('Z','+00:00'))
                if dt.tzinfo is not None: valid.append((source,dt))
            except ValueError: pass
        if valid and len({d for _,d in valid})==1: return title,valid[0][1].isoformat(),valid[0][0]
        if not valid and days and len({d for _,d in days})==1: return title,days[0][1].isoformat(),days[0][0]+' (date only)'
        return title,'','conflicting dates' if valid or days else 'no explicit publication date'

def wix_dates(scripts,url,title):
    def norm(t):
        return re.sub(r'[^a-z0-9]+',' ',re.sub(r'\s*\|\s*MLBPA\s*$','',t,flags=re.I).lower()).strip()
    def path(t):
        u=urllib.parse.urlparse(urllib.parse.urljoin(url,t))
        return u.path.rstrip('/') if u.hostname=='www.mlbplayers.com' else ''
    records=[]; decoder=json.JSONDecoder()
    for script in scripts:
        # Wix may embed JSON directly or inside a JSON-escaped string.
        for raw in (script,script.replace(r'\"','"').replace(r'\/','/')):
            for m in re.finditer(r'"PressReleases"\s*:\s*(?=\{)',raw):
                try: collection,_=decoder.raw_decode(raw[m.end():])
                except ValueError: continue
                for rec in collection.values():
                    if not isinstance(rec,dict): continue
                    strings=[v for v in rec.values() if isinstance(v,str)]
                    match=any(path(v)==path(url) for v in strings if v.startswith(('/press-releases/','https://'))) or bool(title and any(norm(v)==norm(title) for v in strings))
                    if not match: continue
                    # releaseDate is editorial; _publishDate may be CMS bookkeeping.
                    d=rec.get('releaseDate')
                    if isinstance(d,str) and re.fullmatch(r'\d{4}-\d{2}-\d{2}',d): records.append(('Wix matched releaseDate',d))
    return list(set(records))

def discover(index,page):
    found={}
    for href,label in page.links:
        url=urllib.parse.urljoin(index,href).split('?')[0].split('#')[0]
        if not allowed(url) or url.rstrip('/')==index.rstrip('/'): continue
        if urllib.parse.urlparse(url).hostname!=urllib.parse.urlparse(index).hostname: continue
        path=urllib.parse.urlparse(url).path
        if not (path.startswith('/news/') or path.startswith('/press-releases/') or path.startswith('/post/')): continue
        if re.search(r'lockout|collective[ -]bargaining|\bcba\b|work[ -]stoppage|shut[ -]down|ratif|labor agreement|labour agreement|new agreement',path+' '+label,re.I): found[url]=label
    return list(found)[:24]

def fetch(url):
    if not allowed(url): raise ValueError('Unapproved URL')
    with urllib.request.urlopen(urllib.request.Request(url,headers={'User-Agent':'BaseballCentralLabourMonitor/1.0'}),timeout=15) as r:
        if not allowed(r.geturl()): raise ValueError('Unapproved redirect')
        raw=r.read(8000001)
        if len(raw)>8000000: raise ValueError('HTML exceeds diagnostic limit')
        p=Page(); p.feed(raw.decode('utf-8','replace')); return p

def allowed(url):
    p=urllib.parse.urlparse(url); return p.scheme=='https' and p.hostname in HOSTS

def candidate(title,date,url,now=None,lockout_start=START):
    if not allowed(url): return None
    now=now or datetime.datetime.now(datetime.timezone.utc)
    try:
        if re.fullmatch(r'\d{4}-\d{2}-\d{2}',date):
            midnight=datetime.datetime.combine(datetime.date.fromisoformat(date),datetime.time(),datetime.timezone.utc)
            dt=midnight-datetime.timedelta(hours=14)
            latest=midnight+datetime.timedelta(days=1,hours=12)
            if latest>now: return None
        else: dt=datetime.datetime.fromisoformat(date.replace('Z','+00:00'))
        if dt.tzinfo is None or dt<=datetime.datetime.fromisoformat(lockout_start) or dt>now: return None
    except (ValueError,AttributeError): return None
    t=re.sub(r'\s*\|\s*(?:mlbpa|mlb(?:\.com)?)\s*$','',title.lower()).strip().rstrip('.')
    if re.search(r'\b(could|may|might|would|hope|expected|reportedly|if|proposal|talks|tentative)\b|\?',t): return None
    if re.fullmatch(r'(?:the )?(?:mlb |baseball )?lockout (?:has ended|ends|is over)',t) or re.fullmatch(r'mlb (?:ends|lifts) (?:the |its )?lockout',t):
        return {'status':'recovery','timestamp':dt.isoformat(),'source':url,'title':title,'publication':date,'timestamp_kind':'lower_bound' if len(date)==10 else 'exact'}
    return None

def update(state,events):
    # Require agreement from both official publishers; never infer from silence.
    fresh=[e for e in events if e and datetime.datetime.fromisoformat(e['timestamp'])>datetime.datetime.fromisoformat(state['timestamp'])]
    if state['status']=='lockout' and len({urllib.parse.urlparse(e['source']).hostname for e in fresh})==2:
        newest=max(fresh,key=lambda e:datetime.datetime.fromisoformat(e['timestamp']))
        return dict(newest,evidence=fresh,lockout_start=state.get("lockout_start",state["timestamp"]))
    return state

def main():
    a=argparse.ArgumentParser(); a.add_argument('--state',default='labour-status.json'); a.add_argument('--self-test',action='store_true'); args=a.parse_args()
    seed={'status':'lockout','timestamp':START,'source':SEED,'lockout_start':START}
    if args.self_test:
        d='2026-12-03T10:00:00+00:00'
        # Fixed future-independent fixtures for transition tests.
        e={'status':'recovery','timestamp':d,'source':INDEX[0]}; f=dict(e,source=INDEX[1]); assert update(seed,[])==seed; assert update(seed,[e])==seed; assert update(seed,[e,f])['status']=='recovery'; assert update(seed,[dict(e,timestamp=START),f])==seed
        assert candidate('MLB lockout could end',d,INDEX[0]) is None; assert candidate('MLB lockout ends',START,INDEX[0]) is None
        page=Page(); page.feed('<script type="application/ld+json">{"@type":"NewsArticle","headline":"MLB lockout ends","datePublished":"2026-12-03T10:00:00Z"}</script>'); assert page.article()==('MLB lockout ends',d,'JSON-LD')
        page=Page(); page.feed('<meta name="parsely-pub-date" content="2026-12-03T10:00:00Z">'); assert page.article()[1]==d
        page=Page(); page.feed('<a href="/press-releases/players-statement">Players statement on work stoppage</a>'); assert len(discover(INDEX[1],page))==1
        page=Page(); page.feed('<meta name="datePublished" content="2026-12-03">'); assert page.article()[1]=='2026-12-03'
        page=Page(); page.feed('<meta name="datePublished" content="2026-12-03T10:00:00Z"><meta name="pubdate" content="2026-12-04T10:00:00Z">'); assert page.article()[1]==''
        now=datetime.datetime(2026,12,6,tzinfo=datetime.timezone.utc)
        assert candidate('MLB lockout ends | MLBPA','2026-12-03',INDEX[1],now)['timestamp_kind']=='lower_bound'
        assert candidate('MLB lockout ends','2026-12-02',INDEX[1],now) is None
        assert candidate('MLB lockout ends','2026-12-06',INDEX[1],now) is None
        page=Page(); page.feed('<p>Published on December 3, 2026</p>'); assert page.article()[1]=='2026-12-03'
        url=INDEX[1]+'/example'; title='MLB lockout ends | MLBPA'
        cms={'PressReleases':{'old':{'title':'Unrelated','releaseDate':'2025-01-01'},'new':{'title':'MLB lockout ends','releaseDate':'2026-12-03','_publishDate':{'$date':'2025-01-01T00:00:00Z'}}}}
        raw=json.dumps(cms)
        assert wix_dates([raw],url,title)==[('Wix matched releaseDate','2026-12-03')]
        assert wix_dates([raw],url,'Different title')==[]
        assert wix_dates([raw.replace('"',r'\"')],url,title)==[('Wix matched releaseDate','2026-12-03')]
        cms['PressReleases']['new']['title']='Other'; cms['PressReleases']['new']['url']='/press-releases/example'
        assert wix_dates([json.dumps(cms)],url,title)==[('Wix matched releaseDate','2026-12-03')]
        print('19 fixture checks passed'); return
    path=pathlib.Path(args.state); state=json.loads(path.read_text()) if path.exists() else seed; events=[]
    # Migrate legacy state for the configured dispute only.
    state.setdefault('lockout_start',state['timestamp'] if state['status']=='lockout' else START)
    start=datetime.datetime.fromisoformat(state['lockout_start'])
    stamp=datetime.datetime.fromisoformat(state['timestamp'])
    if start.tzinfo is None or start>stamp or (state['status']=='lockout' and start!=stamp): raise ValueError('Invalid lockout start')
    print('Initial status:',state['status'], '(saved state)' if path.exists() else '(configured seed; not live verification)')
    successful=0; articles=0
    for index in INDEX:
        try:
            page=fetch(index); links=discover(index,page)
            successful+=1
            print(f'INDEX OK: {index}; {len(page.links)} links; {len(links)} labour candidates')
            for url in links:
                try:
                    p=fetch(url); title,date,date_source=p.article(url); e=candidate(title,date,url,lockout_start=state['lockout_start'])
                    articles+=1
                    print('ARTICLE OK:',url)
                    print('  Title:',repr(title))
                    print('  Published:',repr(date), '('+date_source+')')
                    if e:
                        events.append(e); print('  ACCEPTED: recovery candidate')
                    else: print('  REJECTED: missing/invalid date, stale evidence or no exact recovery headline')
                except Exception as exc: print('Article unavailable:',url,str(exc))
        except Exception as exc: print('Index unavailable:',index,str(exc))
    previous=state; state=update(state,events)
    print(f'DIAGNOSTICS: {successful}/{len(INDEX)} indexes accessible; {articles} articles retrieved; {len(events)} accepted candidates')
    print('STATUS CHANGED: corroborated recovery' if state!=previous else 'STATUS RETAINED: no corroborated newer recovery evidence; not fresh verification')
    path.parent.mkdir(parents=True,exist_ok=True); tmp=path.with_suffix('.tmp'); tmp.write_text(json.dumps(state,indent=2)+'\n'); tmp.replace(path); print(json.dumps(state,indent=2))
if __name__=='__main__': main()
