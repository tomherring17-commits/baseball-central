"""Diagnostic labour monitor; does not modify the Baseball Central feed."""
import argparse, json, re, pathlib, datetime, urllib.request, urllib.parse, sys
from html.parser import HTMLParser

START='2026-12-02T05:01:00+00:00'
SEED='https://www.mlb.com/news/mlb-lockout-begins-december-2-2026'
INDEX=['https://www.mlb.com/news','https://www.mlbplayers.com/press-releases']
HOSTS={'www.mlb.com','www.mlbplayers.com'}
class Page(HTMLParser):
    def __init__(self):
        super().__init__(); self.links=[]; self.meta={}
    def handle_starttag(self,tag,attrs):
        a=dict(attrs)
        if tag=='a' and a.get('href'): self.links.append(a['href'])
        if tag=='meta' and a.get('property'): self.meta[a['property']]=a.get('content','')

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
        print('6 fixture checks passed'); return
    path=pathlib.Path(args.state); state=json.loads(path.read_text()) if path.exists() else seed; events=[]
    print('Initial status:',state['status'], '(saved state)' if path.exists() else '(configured seed; not live verification)')
    successful=0; articles=0
    for index in INDEX:
        try:
            page=fetch(index); links=sorted({urllib.parse.urljoin(index,x).split('?')[0] for x in page.links}); links=[x for x in links if allowed(x) and re.search(r'lockout|collective-bargaining|\bcba\b',x,re.I)][:12]
            successful+=1
            print(f'INDEX OK: {index}; {len(page.links)} links; {len(links)} labour candidates')
            for url in links:
                try:
                    p=fetch(url); e=candidate(p.meta.get('og:title',''),p.meta.get('article:published_time',''),url)
                    articles+=1
                    print('ARTICLE OK:',url)
                    print('  Title:',repr(p.meta.get('og:title','')))
                    print('  Published:',repr(p.meta.get('article:published_time','')))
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
