#!/usr/bin/env python3
"""CI check: every password stored in SSM satisfies my variant's policy.

Reads the policy from infra/terraform.tfvars, fetches each SecureString with the AWS CLI and
runs it through the app's own checker (app/security.py). Values are never printed.
"""

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from app.security import check_password  # noqa: E402

PREFIX = "ci-renata-akhmetshina-8475"
NAMES = [
    "db/admin_password",
    "db/app_rw_password",
    "db/app_ro_password",
    "db/replication_password",
    "grafana/admin_password",
]

tfvars = (ROOT / "infra" / "terraform.tfvars").read_text()
min_len = int(re.search(r"^password_min_length\s*=\s*(\d+)", tfvars, re.M).group(1))
symbol = re.search(r"^password_require_symbol\s*=\s*(\w+)", tfvars, re.M).group(1) == "true"

AWS = ["aws", "ssm", "get-parameter", "--with-decryption", "--query", "Parameter.Value", "--output", "text"]

failed = False
for name in NAMES:
    cmd = [*AWS, "--name", f"/{PREFIX}/{name}"]
    value = subprocess.run(cmd, check=True, capture_output=True, text=True).stdout.strip()  # noqa: S603
    result = check_password(value, min_len, symbol)
    bad = [rule for rule, ok in result["rules"].items() if not ok]
    print(f"{name:28} {'OK' if result['ok'] else 'FAIL ' + ','.join(bad)}")
    failed |= not result["ok"]

print(f"policy: min_length={min_len} require_symbol={symbol}")
sys.exit(1 if failed else 0)
