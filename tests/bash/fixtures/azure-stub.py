#!/usr/bin/env python3
"""Local stand-in for Azure IMDS and ARM, used by azure-idle-reporter-test.bats.

Usage: azure-stub.py <dir>. Writes the listening port to <dir>/port and every
ARM request to <dir>/requests.log (one JSON object per line). Creating
<dir>/fail-imds, <dir>/fail-arm-merge or <dir>/fail-arm-delete makes those
calls return HTTP 500.
"""

import http.server
import json
import os
import sys

STATE_DIR = sys.argv[1]
RESOURCE_ID = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.Compute/virtualMachines/vm-test"


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def failing(self, name):
        return os.path.exists(os.path.join(STATE_DIR, "fail-" + name))

    def send(self, code, body, content_type="application/json"):
        data = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.headers.get("Metadata") != "true" or self.failing("imds"):
            return self.send(500, "{}")
        if self.path.startswith("/metadata/identity/oauth2/token"):
            return self.send(200, json.dumps({"access_token": "test-token"}))
        if self.path.startswith("/metadata/instance/compute/resourceId"):
            return self.send(200, RESOURCE_ID, "text/plain")
        return self.send(404, "{}")

    def do_PATCH(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(length).decode())
        with open(os.path.join(STATE_DIR, "requests.log"), "a", encoding="utf-8") as log:
            log.write(json.dumps({"path": self.path, "auth": self.headers.get("Authorization"), "body": body}) + "\n")
        if self.failing("arm-" + body.get("operation", "").lower()):
            return self.send(500, "{}")
        return self.send(200, json.dumps({"properties": {"tags": body["properties"]["tags"]}}))


server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(os.path.join(STATE_DIR, "port"), "w", encoding="utf-8") as port_file:
    port_file.write(str(server.server_address[1]))
server.serve_forever()
