#!/usr/bin/env python3
"""Read https://api.github.com/meta on stdin, print the IPv4 webhook ranges as a tfvars line.

    curl -fsS https://api.github.com/meta | python3 scripts/github_hook_cidrs.py > terraform/github.auto.tfvars
"""
import json
import sys

hooks = [c for c in json.load(sys.stdin)["hooks"] if ":" not in c]  # the SG rules are IPv4
if not hooks:
    sys.exit("no webhook ranges in the GitHub meta answer")
print("github_hook_cidrs = " + json.dumps(hooks))
