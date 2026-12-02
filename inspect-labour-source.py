"""Read-only diagnostic: print date-related HTML evidence, never change state."""
import re, urllib.request, json
from html.parser import HTMLParser
URL='https://www.mlbplayers.com/press-releases/mlb-players-stand-united-amid-owners-decision-to-shut-down-baseball'
DATE=re.compile(r'\b(?:20\d\d[-/]\d{1,2}[-/]\d{1,2}|(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:tember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\.?\s+\d{1,2},?\s+20\d\d|\d{1,2}/\d{1,2}/20\d\d)\b',re.I)
KEY=re.compile(r'date|publish|timestamp|created|modified',re.I)
class Probe(HTMLParser):
    def __init__(self):
        super().__init__(); self.rows=[]; self.stack=[]; self.script=False
    def handle_starttag(self,tag,attrs):
        a=dict(attrs)
        if tag=='script': self.script=True
        if tag in ('meta','time') or any(KEY.search(k) or KEY.search(v or '') for k,v in attrs if k in ('class','id','itemprop','property','name','datetime') or k.startswith('data-')):
            if tag=='time' or any(KEY.search(k) or KEY.search(v or '') or DATE.search(v or '') for k,v in attrs):
                self.rows.append(('TAG',self.get_starttag_text()[:700]))
    def handle_endtag(self,tag):
        if tag=='script': self.script=False
    def handle_data(self,data):
        for m in list(DATE.finditer(data))[:12]:
            self.rows.append(('SCRIPT DATE' if self.script else 'TEXT DATE',data[max(0,m.start()-90):m.end()+90].strip()))

def inspect(url):
    with urllib.request.urlopen(urllib.request.Request(url,headers={'User-Agent':'BaseballCentralLabourMonitor/1.0'}),timeout=25) as r:
        raw=r.read(8_000_001); print('HTTP',r.status,'bytes',len(raw),'URL',r.geturl()); print('Last-Modified (not publication):',r.headers.get('Last-Modified'))
    if len(raw)>8_000_000: raise ValueError('Response exceeds inspection limit')
    p=Probe(); p.feed(raw.decode('utf-8','replace'))
    print('Date-related matches:',len(p.rows))
    for kind,value in p.rows[:100]: print(kind,json.dumps(value,ensure_ascii=True))
    if len(p.rows)>100: print('Output truncated')
if __name__=='__main__': inspect(URL)
