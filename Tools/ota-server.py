# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Serves Tools/share-ios.sh's install page on localhost, for `tailscale serve` to put on the tailnet.
#
#   python3 Tools/ota-server.py <folder> <port>
import functools
import http.server
import sys


class Handler(http.server.SimpleHTTPRequestHandler):
    # iOS reads the manifest only as XML, and the standard map knows neither extension.
    extensions_map = {
        **http.server.SimpleHTTPRequestHandler.extensions_map,
        ".plist": "application/xml",
        ".ipa": "application/octet-stream",
    }

    def end_headers(self):
        # Each share replaces the files under the same names.
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


folder, port = sys.argv[1], int(sys.argv[2])
server = http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(Handler, directory=folder))
server.serve_forever()
