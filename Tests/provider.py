"""One request. Run alongside the Swift test."""
from http.server import HTTPServer, BaseHTTPRequestHandler
import json

class Test(BaseHTTPRequestHandler):
    def do_POST(self):
        assert self.path == '/v1/chat/completions'
        assert not self.headers.get('Authorization')
        data = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert set(data) == {'messages','model'}
        assert len(data['messages']) == 2
        assert data['messages'][1] == {'role':'user','content':'Check Review'}
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps({'choices':[{'message':{'content':'Check "Review"'}}]}).encode())

HTTPServer(('127.0.0.1',18459),Test).handle_request()
