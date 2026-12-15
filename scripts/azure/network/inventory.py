"""Count private development objects without exposing keys or credentials."""

import datetime
import hashlib
import hmac
import http.client
import ipaddress
from pathlib import Path
import re
import sys
from urllib.parse import quote, urlencode
from xml.etree import ElementTree

PREFIX = "fairbooru-dev/"
HOST = "store:8080"


def signed_list(ip, token):
    identity = Path("/identity").read_text().strip()
    secret = Path("/credential").read_text().strip()
    if not re.fullmatch("[0-9a-f]{20}", identity) or not re.fullmatch("[0-9a-f]{64}", secret):
        raise ValueError
    params = {"list-type": "2", "prefix": PREFIX}
    if token:
        params["continuation-token"] = token
    query = urlencode(sorted(params.items()), quote_via=quote)
    timestamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    date = timestamp[:8]
    payload = hashlib.sha256(b"").hexdigest()
    headers = {"host": HOST, "x-amz-content-sha256": payload, "x-amz-date": timestamp}
    names = ";".join(headers)
    canonical = "".join(f"{k}:{v}\n" for k, v in headers.items())
    request = f"GET\n/fairbooru\n{query}\n{canonical}\n{names}\n{payload}"
    scope = f"{date}/us-east-1/s3/aws4_request"
    digest = hashlib.sha256(request.encode()).hexdigest()
    text = f"AWS4-HMAC-SHA256\n{timestamp}\n{scope}\n{digest}"
    key = ("AWS4" + secret).encode()
    for part in scope.split("/"):
        key = hmac.digest(key, part.encode(), "sha256")
    signature = hmac.digest(key, text.encode(), "sha256").hex()
    headers["authorization"] = (
        f"AWS4-HMAC-SHA256 Credential={identity}/{scope}, SignedHeaders={names}, Signature={signature}"
    )
    conn = http.client.HTTPConnection(str(ipaddress.IPv4Address(ip)), 8080, timeout=10)
    try:
        conn.request("GET", "/fairbooru?" + query, headers=headers)
        response = conn.getresponse()
        if response.status != 200:
            raise ValueError
        return ElementTree.fromstring(response.read(4 * 1024**2))
    finally:
        conn.close()


def inventory(ip):
    total, token, seen = 0, None, set()
    while True:
        result = signed_list(ip, token)
        entries = result.findall("{*}Contents")
        truncated = result.findtext("{*}IsTruncated")
        if (result.tag.split("}")[-1] != "ListBucketResult"
                or result.findtext("{*}Name") != "fairbooru"
                or result.findtext("{*}Prefix") != PREFIX
                or truncated not in ("true", "false")
                or result.findall("{*}CommonPrefixes")
                or result.findtext("{*}KeyCount") != str(len(entries))
                or any(not row.findtext("{*}Key", "").startswith(PREFIX) for row in entries)):
            raise ValueError
        total += len(entries)
        if truncated == "false":
            return total
        token = result.findtext("{*}NextContinuationToken")
        if not token or token in seen:
            raise ValueError
        seen.add(token)


if __name__ == "__main__":
    try:
        print(inventory(sys.argv[1]))
    except Exception:
        sys.exit("Private object inventory failed")
