"""Loopback-only synthetic documents. No filesystem, model or operator access."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import random

def pdf(label, value):
    stream = f'BT /F1 24 Tf 24 194 Td ({label}) Tj 0 -50 Td (Subtotal: $10.00) Tj 0 -50 Td (Total: ${value}) Tj ET'
    objects = ['<</Type /Catalog /Pages 2 0 R>>','<</Type /Pages /Kids [3 0 R] /Count 1>>',
        '<</Type /Page /Parent 2 0 R /MediaBox [0 0 450 240] /Resources <</Font <</F1 4 0 R>>>> /Contents 5 0 R>>',
        '<</Type /Font /Subtype /Type1 /BaseFont /Helvetica>>',f'<</Length {len(stream)}>>\nstream\n{stream}\nendstream']
    data = '%PDF-1.4\n'
    offsets = []
    for i, obj in enumerate(objects,1):
        offsets.append(len(data))
        data += f'{i} 0 obj\n{obj}\nendobj\n'
    start = len(data)
    data += 'xref\n0 6\n0000000000 65535 f \n' + ''.join(f'{i:010} 00000 n \n' for i in offsets)
    return (data + f'trailer\n<</Size 6 /Root 1 0 R>>\nstartxref\n{start}\n%%EOF').encode()

def pages(i):
    rng=random.Random(59731+i)
    newest = [27,19,24,28,17][i]
    amount = ['38.24','52.91','64.73','25.12','81.46'][i]
    prices = [(52,29),(18,37),(24,25),(41,19),(31,23)][i]
    result = {}
    def page(name,title,body):
        result[name]=('text/html; charset=utf-8',f'''<!doctype html><title>{title}</title>
        <style>body{{font:24px system-ui;color:#143448;margin:6vh 10vw;background:#f3f7f8}}
        a,label,input,textarea{{display:block;padding:10px;font:inherit}} input[type=checkbox]{{display:inline;width:24px;height:24px}}
        textarea{{width:75%}}h1{{font-size:34px}}</style>
        <h1>{title}</h1>{body}'''.encode())
    links=[]
    for j,day in enumerate([newest,newest-4,newest-9]):
        name=f'Run-{rng.randrange(10000,99999)}.pdf'
        result[name]=('application/pdf',pdf('Compute receipt '+str(day),amount if not j else f'{19+j}.15'))
        links.append(f'<a href="{name}">2026-11-{day:02} {name}</a>')
    rng.shuffle(links)
    links=links[i%3:]+links[:i%3]
    page('files','Run archive',''.join(links))
    page('notes','Lab notes','<label>Scratch note<textarea aria-label="Scratch note"></textarea></label>')
    for title,price in zip(['Cedar','Birch'],prices):
        page(title,title,f'<p>Latency: {price} ms</p><label>Winner<input aria-label="Winner"></label>')
    labels=['Alpha','Beta','Gamma']
    rng.shuffle(labels)
    page('queue','Review queue',''.join(f'<label><input type="checkbox" aria-label="{x}">{x}</label>' for x in labels))
    return result

class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_GET(self):
        try:
            _,i,name=self.path.split('?')[0].split('/')
            if i not in '01234' or len(i)!=1: raise ValueError
            kind,data=pages(int(i))[name]
        except (KeyError,ValueError):
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type',kind)
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Length',str(len(data)))
        self.end_headers()
        self.wfile.write(data)

if __name__=='__main__':
    ThreadingHTTPServer(('127.0.0.1',18456),Handler).serve_forever()
