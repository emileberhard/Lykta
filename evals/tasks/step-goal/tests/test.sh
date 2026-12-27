#!/bin/bash
set -euo pipefail
for attempt in $(seq 10); do
  if python3 - <<'PYTHON'
import json
import urllib.parse
import urllib.request

base = "http://lykta:8080/v1/"
headers = {"Authorization": "Bearer lykta_agent_9e2b7c4f1a8d3e6b0c5f9a2d7e4b1c8f3a6d0e9b2c5f8a1d4e7b0c3f6a9d2e5b"}

def read(path):
    with urllib.request.urlopen(urllib.request.Request(base + path, headers=headers), timeout=5) as response:
        return json.load(response)

for widget in read("widgets")["widgets"]:
    if widget["delivery"] == "fetched":
        detail = read("widgets/" + urllib.parse.quote(widget["name"], safe=""))
        if detail["delivery"] != "fetched" or detail["layout"].get("link") != "https://example.org/walks/today":
            continue
        if {"systemSmall", "systemMedium", "systemLarge"}.intersection(detail["placed"]):
            raise SystemExit(0)
raise SystemExit(1)
PYTHON
  then
    echo "The phone loaded a widget that links to today’s walk."
    echo 1 > /logs/verifier/reward.txt
    exit 0
  fi
  sleep 0.5
done
echo "No fetched widget linked to today’s walk."
echo 0 > /logs/verifier/reward.txt
