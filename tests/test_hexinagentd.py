#!/usr/bin/env python3
"""Regression tests for HexinAgent's web search tool."""

import importlib.util
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
DAEMON = ROOT / "dotfiles/config/hexin/scripts/hexinagentd.py"

spec = importlib.util.spec_from_file_location("hexinagentd", DAEMON)
daemon = importlib.util.module_from_spec(spec)
spec.loader.exec_module(daemon)


DDG_CHALLENGE = b"""<!DOCTYPE html><html><head><title>DuckDuckGo</title></head>
<body>Unfortunately, bots use DuckDuckGo too. Please complete the following
challenge. Select all squares containing a duck. captcha</body></html>"""

DDG_RESULTS = b"""<html><body>
<a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fpage">Example <b>Page</b></a>
<a class="result__snippet">An example snippet &amp; details</a>
</body></html>"""

SEZNAM_RESULTS = """<html><body>
<div><h3 class="x"><a data-e-a="heading" href="https://ryoku.dev/">
<span><b>Ryoku</b> 1.0 desktop</span></a></h3>
<div><div class="e69e8d"><span>Ryoku <b>snippet</b> &amp; description</span></div></div></div>
<div><h3 class="x"><a href="https://example.org/guide" data-e-a="heading">
Second result</a></h3><div class="e69e8d">Second snippet</div></div>
</body></html>""".encode()

SEZNAM_EMPTY = b"""<html><body><p>No results found.</p></body></html>"""


class FakeResponse:
    def __init__(self, pages, calls):
        self.pages = pages
        self.calls = calls

    def __call__(self, url, timeout=30):
        self.calls.append(url)
        if "duckduckgo" in url:
            return self.pages["ddg"], "text/html; charset=UTF-8"
        if "seznam" in url:
            return self.pages["seznam"], "text/html; charset=UTF-8"
        raise AssertionError("unexpected URL: " + url)


class WebSearchTests(unittest.TestCase):
    def setUp(self):
        self.original_http_get = daemon._http_get

    def tearDown(self):
        daemon._http_get = self.original_http_get

    def test_duckduckgo_results_parse(self):
        daemon._http_get = FakeResponse({"ddg": DDG_RESULTS, "seznam": SEZNAM_EMPTY}, [])
        ok, output = daemon.tool_web_search({"query": "example"})
        self.assertTrue(ok)
        self.assertIn("Search: example", output)
        self.assertIn("Example Page", output)
        self.assertIn("https://example.com/page", output)
        self.assertIn("An example snippet & details", output)

    def test_falls_back_to_seznam_when_duckduckgo_is_blocked(self):
        calls = []
        daemon._http_get = FakeResponse(
            {"ddg": DDG_CHALLENGE, "seznam": SEZNAM_RESULTS}, calls
        )
        ok, output = daemon.tool_web_search({"query": "ryoku hyperion"})
        self.assertTrue(ok)
        self.assertEqual(len(calls), 2)
        self.assertIn("Search: ryoku hyperion", output)
        self.assertIn("Ryoku 1.0 desktop", output)
        self.assertIn("https://ryoku.dev/", output)
        self.assertIn("Ryoku snippet & description", output)
        self.assertIn("Second result", output)
        self.assertNotIn("No results", output)

    def test_reports_all_provider_failures(self):
        daemon._http_get = FakeResponse(
            {"ddg": DDG_CHALLENGE, "seznam": SEZNAM_EMPTY}, []
        )
        ok, output = daemon.tool_web_search({"query": "nothing here"})
        self.assertTrue(ok)
        self.assertIn("No results for 'nothing here'", output)
        self.assertIn("DuckDuckGo: blocked by a bot challenge", output)
        self.assertIn("Seznam: no results", output)

    def test_missing_query_is_rejected(self):
        ok, output = daemon.tool_web_search({"query": "  "})
        self.assertFalse(ok)
        self.assertEqual(output, "query is required")


if __name__ == "__main__":
    unittest.main()
