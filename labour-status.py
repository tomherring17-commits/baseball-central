"""Diagnostic labour monitor; does not modify the Baseball Central feed."""
import argparse, json, re, pathlib, datetime, urllib.request, urllib.parse, sys
from html.parser import HTMLParser

START='2026-12-02T05:01:00+00:00'
SEED='https://www.mlb.com/news/mlb-lockout-begins-december-2-2026'
INDEX=['https://www.mlb.com/news','https://www.mlbplayers.com/press-releases']
HOSTS={'www.mlb.com','www.mlbplayers.com'}
class Page(HTMLParser):
    def __init__(self):
        super().__init__(); self.links=[]; self.meta={}; self.anchor=None; self.ld=None; self.structured=[]; self.times=[]
    def handle_starttag(self,tag,attrs):
        a=dict(attrs)
        if tag=='a' and a.get('href'): self.anchor=[a['href'], a.get('aria-label','')+' '+a.get('title','')]
        if tag=='meta':
            for key in ('property','name','itemprop'):
                if a.get(key): self.meta[a[key].lower()]=a.get('content','')
        if tag=='script' and a.get('type','').lower()=='application/ld+json': self.ld=[]
        if tag=='time' and a.get('datetime') and a.get('itemprop','').lower()=='datepublished': self.times.append(a['datetime'])
    def handle_data(self,data):
        if self.anchor is not None: self.anchor[1]+=' '+data
        if self.ld is not None: self.ld.append(data)
    def handle_endtag(self,tag):
        if tag=='a' and self.anchor is not None: self.links.append(tuple(self.anchor)); self.anchor=None
        if tag=='script' and self.ld is not None:
            try: self.structured.append(json.loads(''.join(self.ld)))
            except ValueError: pass
            self.ld=None
    def article(self):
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
        valid=[]
        for source,d in dates:
            try:
                dt=datetime.datetime.fromisoformat(d.replace('Z','+00:00'))
                if dt.tzinfo is not None: valid.append((source,dt))
            except ValueError: pass
        if valid and len({d for _,d in valid})==1: return title,valid[0][1].isoformat(),valid[0][0]
        return title,'','conflicting dates' if valid else 'no timezone-aware publication date'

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
        p=Page(); p.feed(r.read(2000000).decode('utf-8','replace')); return p

def allowed(url):
    p=urllib.parse.urlparse(url); return p.scheme=='https' and p.hostname in HOSTS

def candidate(title,date,url):
    if not allowed(url): return None
    try:
        dt=datetime.datetime.fromisoformat(date.replace('Z','+00:00'))
        if dt.tzinfo is None or dt<=datetime.datetime.fromisoformat(START) or dt>datetime.datetime.now(datetime.timezone.utc): return None
    except (ValueError,AttributeError): return None
    t=title.lower().strip().rstrip('.')
    if re.search(r'\b(could|may|might|would|hope|expected|reportedly|if|proposal|talks|tentative)\b|\?',t): return None
    if re.fullmatch(r'(?:the )?(?:mlb |baseball )?lockout (?:has ended|ends|is over)',t) or re.fullmatch(r'mlb (?:ends|lifts) (?:the |its )?lockout',t):
        return {'status':'recovery','timestamp':dt.isoformat(),'source':url,'title':title}
    return None

def update(state,events):
    # Require agreement from both official publishers; never infer from silence.
    fresh=[e for e in events if e and datetime.datetime.fromisoformat(e['timestamp'])>datetime.datetime.fromisoformat(state['timestamp'])]
    if state['status']=='lockout' and len({urllib.parse.urlparse(e['source']).hostname for e in fresh})==2:
        newest=max(fresh,key=lambda e:datetime.datetime.fromisoformat(e['timestamp']))
        return dict(newest,evidence=fresh)
    return state

def main():
    a=argparse.ArgumentParser(); a.add_argument('--state',default='labour-status.json'); a.add_argument('--self-test',action='store_true'); args=a.parse_args()
    seed={'status':'lockout','timestamp':START,'source':SEED}
    if args.self_test:
        d='2026-12-03T10:00:00+00:00'
        # Fixed future-independent fixtures for transition tests.
        e={'status':'recovery','timestamp':d,'source':INDEX[0]}; f=dict(e,source=INDEX[1]); assert update(seed,[])==seed; assert update(seed,[e])==seed; assert update(seed,[e,f])['status']=='recovery'; assert update(seed,[dict(e,timestamp=START),f])==seed
        assert candidate('MLB lockout could end',d,INDEX[0]) is None; assert candidate('MLB lockout ends',START,INDEX[0]) is None
        page=Page(); page.feed('<script type="application/ld+json">{"@type":"NewsArticle","headline":"MLB lockout ends","datePublished":"2026-12-03T10:00:00Z"}</script>'); assert page.article()==('MLB lockout ends',d,'JSON-LD')
        page=Page(); page.feed('<meta name="parsely-pub-date" content="2026-12-03T10:00:00Z">'); assert page.article()[1]==d
        page=Page(); page.feed('<a href="/press-releases/players-statement">Players statement on work stoppage</a>'); assert len(discover(INDEX[1],page))==1
        page=Page(); page.feed('<meta name="datePublished" content="2026-12-03">'); assert page.article()[1]==''
        page=Page(); page.feed('<meta name="datePublished" content="2026-12-03T10:00:00Z"><meta name="pubdate" content="2026-12-04T10:00:00Z">'); assert page.article()[1]==''
        print('11 fixture checks passed'); return
    path=pathlib.Path(args.state); state=json.loads(path.read_text()) if path.exists() else seed; events=[]
    print('Initial status:',state['status'], '(saved state)' if path.exists() else '(configured seed; not live verification)')
    successful=0; articles=0
    for index in INDEX:
        try:
            page=fetch(index); links=discover(index,page)
            successful+=1
            print(f'INDEX OK: {index}; {len(page.links)} links; {len(links)} labour candidates')
            for url in links:
                try:
                    p=fetch(url); title,date,date_source=p.article(); e=candidate(title,date,url)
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
